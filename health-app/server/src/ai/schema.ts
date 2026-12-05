import { z } from "zod";

export const URGENCY_LEVELS = ["emergency", "urgent", "soon", "self_care"] as const;
export type Urgency = (typeof URGENCY_LEVELS)[number];

const AssessmentSchema = z.object({
  urgency: z
    .enum(URGENCY_LEVELS)
    .describe(
      "emergency: go to a hospital or call an ambulance now. urgent: see a clinician today. soon: see a clinician within a few days. self_care: can be managed at home while watching for warning signs.",
    ),
  summary: z.string().describe("Two or three sentences restating what the person reported and what you saw in any photos."),
  possible_conditions: z
    .array(
      z.object({
        name: z.string().describe("Plain-language name, with the medical term in parentheses when it helps."),
        likelihood: z.enum(["high", "medium", "low"]),
        explanation: z.string().describe("One or two sentences on why this fits, or what would rule it out."),
      }),
    )
    .describe("Most likely first. Usually one to four entries."),
  self_care: z.array(z.string()).describe("Concrete things the person can do now. Empty for emergencies."),
  warning_signs: z
    .array(z.string())
    .describe("Changes that mean they should seek care sooner than the urgency level says."),
  where_to_go: z
    .string()
    .describe("The kind of facility or clinician to see, such as a health centre, a referral hospital, a dentist or an eye clinic. Empty string if none is needed."),
});

export const ReplySchema = z.object({
  kind: z
    .enum(["question", "assessment", "emergency"])
    .describe(
      "question: you need more information. assessment: you have enough to give a preliminary assessment. emergency: the person may be in danger and must get care now.",
    ),
  message: z
    .string()
    .describe("What the person reads in the chat bubble. Plain text without markdown, short enough for a phone screen."),
  title: z.string().describe("A two-to-five word label for this consultation's main complaint, in the person's language."),
  quick_replies: z
    .array(z.string())
    .describe("For questions with a few likely answers, up to five short tap-to-answer options. Otherwise empty."),
  request_photo: z.boolean().describe("True when a photo would help your next step. Say in the message what to photograph."),
  assessment: AssessmentSchema.nullable().describe("Required when kind is assessment or emergency. Null for questions."),
});

export type AiReply = z.infer<typeof ReplySchema>;
export type Assessment = z.infer<typeof AssessmentSchema>;
