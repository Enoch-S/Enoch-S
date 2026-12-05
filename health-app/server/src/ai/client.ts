import Anthropic from "@anthropic-ai/sdk";
import { betaZodOutputFormat } from "@anthropic-ai/sdk/helpers/beta/zod";
import type { Config } from "../config.js";
import { SYSTEM_PROMPT } from "./prompt.js";
import { ReplySchema, type AiReply } from "./schema.js";

export interface TurnImage {
  mediaType: "image/jpeg" | "image/png" | "image/webp";
  base64: string;
}

export interface Turn {
  role: "user" | "assistant";
  /** For assistant turns this is the JSON the model produced. */
  text: string;
  images: TurnImage[];
}

export interface ConsultationInput {
  /** Patient profile block, sent ahead of the first user message. */
  intakeContext: string;
  turns: Turn[];
}

export type AiFailure = "declined" | "busy" | "unavailable";

export class AiError extends Error {
  constructor(
    public readonly reason: AiFailure,
    message: string,
    options?: ErrorOptions,
  ) {
    super(message, options);
  }
}

export interface AiClient {
  reply(input: ConsultationInput): Promise<AiReply>;
}

export function buildMessages(input: ConsultationInput): Anthropic.Beta.BetaMessageParam[] {
  return input.turns.map((turn, index) => {
    if (turn.role === "assistant") return { role: "assistant", content: turn.text };
    const content: Anthropic.Beta.BetaContentBlockParam[] = [];
    if (index === 0 && input.intakeContext) content.push({ type: "text", text: input.intakeContext });
    for (const image of turn.images) {
      content.push({ type: "image", source: { type: "base64", media_type: image.mediaType, data: image.base64 } });
    }
    // An image sent without a caption still needs a text block the model can answer.
    content.push({ type: "text", text: turn.text || "(photo attached, no text)" });
    return { role: "user", content };
  });
}

class ClaudeClient implements AiClient {
  private readonly client = new Anthropic();

  constructor(private readonly config: Config) {}

  async reply(input: ConsultationInput): Promise<AiReply> {
    let response: Anthropic.Beta.BetaMessage;
    try {
      response = await this.client.beta.messages.create({
        model: this.config.aiModel,
        max_tokens: 16000,
        // If the model's safety classifiers decline a request, let the API
        // retry it on Anthropic's recommended fallback model in the same call.
        betas: ["server-side-fallback-2026-07-01"],
        fallbacks: "default",
        thinking: { type: "adaptive" },
        output_config: { effort: this.config.aiEffort, format: betaZodOutputFormat(ReplySchema) },
        // Caches the conversation so far; the system prompt has its own
        // breakpoint so it is shared across every user.
        cache_control: { type: "ephemeral" },
        system: [{ type: "text", text: SYSTEM_PROMPT, cache_control: { type: "ephemeral" } }],
        messages: buildMessages(input),
      });
    } catch (err) {
      if (err instanceof Anthropic.RateLimitError) throw new AiError("busy", "Claude API rate limit", { cause: err });
      if (err instanceof Anthropic.APIConnectionError) {
        throw new AiError("unavailable", "Could not reach the Claude API", { cause: err });
      }
      if (err instanceof Anthropic.APIError) {
        const reason = err.status !== undefined && err.status >= 500 ? "busy" : "unavailable";
        throw new AiError(reason, `Claude API error ${err.status}: ${err.message}`, { cause: err });
      }
      // Anything else the SDK raises before a request is sent, such as missing credentials.
      if (err instanceof Anthropic.AnthropicError) throw new AiError("unavailable", err.message, { cause: err });
      throw err;
    }

    if (response.stop_reason === "refusal") {
      throw new AiError("declined", `Model declined (${response.stop_details?.category ?? "no category"})`);
    }
    if (response.stop_reason !== "end_turn") {
      throw new AiError("unavailable", `Unexpected stop_reason ${response.stop_reason}`);
    }

    const text = response.content.find((block) => block.type === "text")?.text ?? "";
    let json: unknown;
    try {
      json = JSON.parse(text);
    } catch (err) {
      throw new AiError("unavailable", "Model reply was not valid JSON", { cause: err });
    }
    const parsed = ReplySchema.safeParse(json);
    if (!parsed.success) {
      throw new AiError("unavailable", `Model reply did not match the schema: ${parsed.error.message}`);
    }
    return normalizeReply(parsed.data);
  }
}

/** Enforces the invariants the app relies on that the JSON schema cannot express. */
export function normalizeReply(reply: AiReply): AiReply {
  if (reply.kind === "question") {
    return { ...reply, assessment: null, quick_replies: reply.quick_replies.slice(0, 5) };
  }
  if (!reply.assessment) {
    throw new AiError("unavailable", `Model returned kind "${reply.kind}" without an assessment`);
  }
  const assessment =
    reply.kind === "emergency" ? { ...reply.assessment, urgency: "emergency" as const } : reply.assessment;
  return { ...reply, assessment, quick_replies: [], request_photo: false };
}

export function createAiClient(config: Config): AiClient {
  if (config.aiMock) return new MockClient();
  if (!process.env.ANTHROPIC_API_KEY && !process.env.ANTHROPIC_AUTH_TOKEN) {
    console.warn("ANTHROPIC_API_KEY is not set: consultations will fail until it is configured.");
  }
  return new ClaudeClient(config);
}

/**
 * Scripted replies for local development and tests, so the app can be run end
 * to end without an API key. Never enabled in production (see config.ts).
 */
export class MockClient implements AiClient {
  async reply(input: ConsultationInput): Promise<AiReply> {
    const userTurns = input.turns.filter((t) => t.role === "user");
    const last = userTurns.at(-1);
    const text = last?.text ?? "";
    const km = /[ក-៿]/.test(text) || (text.trim().length < 3 && input.intakeContext.includes("Khmer"));
    const hasImage = userTurns.some((t) => t.images.length > 0);

    if (/chest pain|can't breathe|ឈឺទ្រូង|ពិបាកដកដង្ហើម/i.test(text)) {
      return {
        kind: "emergency",
        message: km
          ? "[សាកល្បង] សូមទៅមន្ទីរពេទ្យដែលនៅជិតបំផុតឥឡូវនេះ ឬហៅរថយន្តសង្គ្រោះលេខ ១១៩។"
          : "[Demo] Please go to the nearest hospital now, or call 119 for an ambulance.",
        title: km ? "ឈឺទ្រូង" : "Chest pain",
        quick_replies: [],
        request_photo: false,
        assessment: {
          urgency: "emergency",
          summary: km ? "អ្នកប្រាប់ថាឈឺទ្រូង។" : "You reported chest pain.",
          possible_conditions: [
            {
              name: km ? "បញ្ហាបេះដូង" : "Heart problem",
              likelihood: "medium",
              explanation: km ? "ត្រូវពិនិត្យជាបន្ទាន់។" : "Needs to be checked urgently.",
            },
          ],
          self_care: [],
          warning_signs: [],
          where_to_go: km ? "មន្ទីរពេទ្យបង្អែក" : "Referral hospital",
        },
      };
    }

    if (userTurns.length === 1) {
      return {
        kind: "question",
        message: km ? "[សាកល្បង] តើអ្នកមានអាការៈនេះប៉ុន្មានថ្ងៃហើយ?" : "[Demo] How long have you had this?",
        title: km ? "ពិគ្រោះថ្មី" : "New consultation",
        quick_replies: km ? ["ថ្ងៃនេះ", "២-៣ ថ្ងៃ", "ជាងមួយសប្ដាហ៍"] : ["Today", "2-3 days", "Over a week"],
        request_photo: false,
        assessment: null,
      };
    }
    if (userTurns.length === 2 && !hasImage) {
      return {
        kind: "question",
        message: km
          ? "[សាកល្បង] សូមថតរូបកន្លែងដែលមានបញ្ហា នៅកន្លែងមានពន្លឺល្អ។"
          : "[Demo] Please take a photo of the affected area in good light.",
        title: km ? "ពិគ្រោះថ្មី" : "New consultation",
        quick_replies: [],
        request_photo: true,
        assessment: null,
      };
    }
    return {
      kind: "assessment",
      message: km
        ? "[សាកល្បង] នេះជាការវាយតម្លៃបឋម។ សូមមើលព័ត៌មានលម្អិតខាងក្រោម។"
        : "[Demo] Here is a preliminary assessment. See the details below.",
      title: km ? "កន្ទួលលើស្បែក" : "Skin rash",
      quick_replies: [],
      request_photo: false,
      assessment: {
        urgency: "soon",
        summary: km
          ? "អ្នកមានកន្ទួលរមាស់ប៉ុន្មានថ្ងៃមកហើយ។"
          : "You have had an itchy rash for a few days.",
        possible_conditions: [
          {
            name: km ? "រលាកស្បែកដោយប៉ះពាល់ (contact dermatitis)" : "Contact dermatitis",
            likelihood: "high",
            explanation: km ? "កន្ទួលលេចឡើងនៅកន្លែងដែលប៉ះនឹងវត្ថុថ្មី។" : "The rash appeared where the skin touched something new.",
          },
          {
            name: km ? "ជំងឺផ្សិតស្បែក (fungal infection)" : "Fungal infection",
            likelihood: "low",
            explanation: km ? "អាចជាទៅបាន បើកន្ទួលមានរាងជារង្វង់។" : "Possible if the rash forms a ring.",
          },
        ],
        self_care: km ? ["លាងនឹងទឹកស្អាត និងសាប៊ូទន់", "កុំអេះ"] : ["Wash with clean water and mild soap", "Avoid scratching"],
        warning_signs: km ? ["កន្ទួលរាលដាលលឿន", "មានគ្រុនក្ដៅ"] : ["The rash spreads quickly", "You develop a fever"],
        where_to_go: km ? "មណ្ឌលសុខភាព" : "Health centre",
      },
    };
  }
}
