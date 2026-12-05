import { Router } from "express";
import { z } from "zod";
import { AiError, type Turn } from "../ai/client.js";
import type { AiReply } from "../ai/schema.js";
import { signImageUrl, userIdOf } from "../auth.js";
import type { AppContext } from "../app.js";
import { HttpError } from "../errors.js";
import { decodeImage, MAX_IMAGES_PER_MESSAGE, type ImageMediaType } from "../images.js";
import { buildIntakeContext, USER_COLUMNS, type UserRow } from "./me.js";

const MAX_USER_MESSAGES_PER_CONSULTATION = 40;

const SendBody = z
  .object({
    text: z.string().trim().max(4000).default(""),
    images: z.array(z.string().min(1)).max(MAX_IMAGES_PER_MESSAGE).default([]),
  })
  .refine((b) => b.text.length > 0 || b.images.length > 0, { message: "empty message" });

const IdParam = z.uuid();

interface ConsultationRow {
  id: string;
  title: string;
  status: "active" | "assessed";
  urgency: string | null;
  intake_context: string;
  created_at: Date;
  updated_at: Date;
}

interface MessageRow {
  id: string;
  role: "user" | "assistant";
  text: string;
  payload: AiReply | null;
  created_at: Date;
}

interface ImageRow {
  id: string;
  message_id: string;
  media_type: ImageMediaType;
  file_name: string;
}

function toConsultation(row: ConsultationRow) {
  return {
    id: row.id,
    title: row.title,
    status: row.status,
    urgency: row.urgency,
    createdAt: row.created_at.toISOString(),
    updatedAt: row.updated_at.toISOString(),
  };
}

export function consultationRoutes(ctx: AppContext): Router {
  const router = Router();
  const { db, config } = ctx;
  // One model call at a time per consultation, so replies cannot interleave.
  // In-memory: correct for a single server process, which is how this is deployed.
  const inFlight = new Set<string>();

  async function loadConsultation(userId: string, rawId: unknown): Promise<ConsultationRow> {
    const id = IdParam.safeParse(rawId);
    if (!id.success) throw new HttpError(404, "not_found");
    const found = await db.query<ConsultationRow>(
      "SELECT id, title, status, urgency, intake_context, created_at, updated_at FROM consultations WHERE id = $1 AND user_id = $2",
      [id.data, userId],
    );
    const row = found.rows[0];
    if (!row) throw new HttpError(404, "not_found");
    return row;
  }

  function toMessage(row: MessageRow, images: ImageRow[]) {
    return {
      id: row.id,
      role: row.role,
      text: row.text,
      reply: row.payload,
      images: images.map((img) => ({ id: img.id, url: signImageUrl(img.id, config.jwtSecret) })),
      createdAt: row.created_at.toISOString(),
    };
  }

  async function loadMessages(consultationId: string) {
    const messages = await db.query<MessageRow>(
      "SELECT id, role, text, payload, created_at FROM messages WHERE consultation_id = $1 ORDER BY seq",
      [consultationId],
    );
    const images = await db.query<ImageRow>(
      `SELECT i.id, i.message_id, i.media_type, i.file_name
         FROM images i JOIN messages m ON m.id = i.message_id
        WHERE m.consultation_id = $1 ORDER BY i.position`,
      [consultationId],
    );
    const byMessage = new Map<string, ImageRow[]>();
    for (const img of images.rows) {
      const list = byMessage.get(img.message_id) ?? [];
      list.push(img);
      byMessage.set(img.message_id, list);
    }
    return { messages: messages.rows, byMessage };
  }

  router.get("/", async (req, res) => {
    const userId = userIdOf(req);
    const found = await db.query<ConsultationRow>(
      `SELECT id, title, status, urgency, intake_context, created_at, updated_at
         FROM consultations c
        WHERE user_id = $1 AND EXISTS (SELECT 1 FROM messages m WHERE m.consultation_id = c.id)
        ORDER BY updated_at DESC LIMIT 100`,
      [userId],
    );
    res.json({ consultations: found.rows.map(toConsultation) });
  });

  router.post("/", async (req, res) => {
    const userId = userIdOf(req);
    const user = await db.query<UserRow>(`SELECT ${USER_COLUMNS} FROM users WHERE id = $1`, [userId]);
    const created = await db.query<ConsultationRow>(
      `INSERT INTO consultations (user_id, intake_context) VALUES ($1, $2)
       RETURNING id, title, status, urgency, intake_context, created_at, updated_at`,
      [userId, buildIntakeContext(user.rows[0]!)],
    );
    res.status(201).json({ consultation: toConsultation(created.rows[0]!) });
  });

  router.get("/:id", async (req, res) => {
    const userId = userIdOf(req);
    const consultation = await loadConsultation(userId, req.params.id);
    const { messages, byMessage } = await loadMessages(consultation.id);
    res.json({
      consultation: toConsultation(consultation),
      messages: messages.map((m) => toMessage(m, byMessage.get(m.id) ?? [])),
    });
  });

  router.delete("/:id", async (req, res) => {
    const userId = userIdOf(req);
    const consultation = await loadConsultation(userId, req.params.id);
    const files = await db.query<{ file_name: string }>(
      "SELECT i.file_name FROM images i JOIN messages m ON m.id = i.message_id WHERE m.consultation_id = $1",
      [consultation.id],
    );
    await db.query("DELETE FROM consultations WHERE id = $1", [consultation.id]);
    await ctx.images.remove(files.rows.map((r) => r.file_name));
    res.status(204).end();
  });

  router.post("/:id/messages", async (req, res) => {
    const userId = userIdOf(req);
    const body = SendBody.parse(req.body);
    const consultation = await loadConsultation(userId, req.params.id);
    const decoded = body.images.map(decodeImage);

    const usage = await db.query<{ today: string; here: string }>(
      `SELECT
         count(*) FILTER (WHERE m.created_at > now() - interval '24 hours') AS today,
         count(*) FILTER (WHERE c.id = $2) AS here
       FROM messages m JOIN consultations c ON c.id = m.consultation_id
       WHERE c.user_id = $1 AND m.role = 'user'`,
      [userId, consultation.id],
    );
    if (Number(usage.rows[0]!.today) >= config.dailyMessageLimit) throw new HttpError(429, "daily_limit");
    if (Number(usage.rows[0]!.here) >= MAX_USER_MESSAGES_PER_CONSULTATION) {
      throw new HttpError(409, "consultation_full");
    }

    if (inFlight.has(consultation.id)) throw new HttpError(409, "reply_in_progress");
    inFlight.add(consultation.id);
    try {
      // Save the person's message first, so the model sees it as part of the history.
      const fileNames = await Promise.all(decoded.map((img) => ctx.images.save(img)));
      let userMessage: MessageRow;
      const savedImages: ImageRow[] = [];
      const client = await db.connect();
      try {
        await client.query("BEGIN");
        const inserted = await client.query<MessageRow>(
          `INSERT INTO messages (consultation_id, role, text) VALUES ($1, 'user', $2)
           RETURNING id, role, text, payload, created_at`,
          [consultation.id, body.text],
        );
        userMessage = inserted.rows[0]!;
        for (const [position, img] of decoded.entries()) {
          const row = await client.query<ImageRow>(
            `INSERT INTO images (message_id, user_id, media_type, file_name, bytes, position)
             VALUES ($1, $2, $3, $4, $5, $6) RETURNING id, message_id, media_type, file_name`,
            [userMessage.id, userId, img.mediaType, fileNames[position], img.bytes.length, position],
          );
          savedImages.push(row.rows[0]!);
        }
        await client.query("COMMIT");
      } catch (err) {
        await client.query("ROLLBACK");
        await ctx.images.remove(fileNames);
        throw err;
      } finally {
        client.release();
      }

      let reply: AiReply;
      try {
        const { messages, byMessage } = await loadMessages(consultation.id);
        const turns: Turn[] = await Promise.all(
          messages.map(async (m) => ({
            role: m.role,
            // Assistant turns are replayed as the JSON the model originally produced.
            text: m.role === "assistant" ? JSON.stringify(m.payload) : m.text,
            images: await Promise.all(
              (byMessage.get(m.id) ?? []).map(async (img) => ({
                mediaType: img.media_type,
                base64: (await ctx.images.read(img.file_name)).toString("base64"),
              })),
            ),
          })),
        );
        reply = await ctx.ai.reply({ intakeContext: consultation.intake_context, turns });
      } catch (err) {
        // Undo the saved message so the person can simply send it again.
        await db.query("DELETE FROM messages WHERE id = $1", [userMessage.id]);
        await ctx.images.remove(fileNames);
        if (err instanceof AiError) {
          console.error(`[ai] ${err.reason}: ${err.message}`);
          throw new HttpError(err.reason === "declined" ? 422 : 503, `ai_${err.reason}`);
        }
        throw err;
      }

      const assistant = await db.query<MessageRow>(
        `INSERT INTO messages (consultation_id, role, text, payload) VALUES ($1, 'assistant', $2, $3)
         RETURNING id, role, text, payload, created_at`,
        [consultation.id, reply.message, JSON.stringify(reply)],
      );
      const updated = await db.query<ConsultationRow>(
        `UPDATE consultations
            SET title = CASE WHEN $2 <> '' THEN $2 ELSE title END,
                status = CASE WHEN $3::text IS NULL THEN status ELSE 'assessed' END,
                urgency = COALESCE($3, urgency),
                updated_at = now()
          WHERE id = $1
          RETURNING id, title, status, urgency, intake_context, created_at, updated_at`,
        [consultation.id, reply.title.trim().slice(0, 80), reply.assessment?.urgency ?? null],
      );

      res.status(201).json({
        consultation: toConsultation(updated.rows[0]!),
        userMessage: toMessage(userMessage, savedImages),
        assistantMessage: toMessage(assistant.rows[0]!, []),
      });
    } finally {
      inFlight.delete(consultation.id);
    }
  });

  return router;
}
