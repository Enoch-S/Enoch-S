import { Router } from "express";
import { rateLimit } from "express-rate-limit";
import { z } from "zod";
import { hashPassword, normalizeIdentifier, signToken, verifyPassword } from "../auth.js";
import type { AppContext } from "../app.js";
import { HttpError } from "../errors.js";
import { USER_COLUMNS, toUser, type UserRow } from "./me.js";

const RegisterBody = z.object({
  identifier: z.string().min(3).max(254),
  password: z.string().min(8).max(200),
  name: z.string().trim().min(1).max(80),
  language: z.enum(["km", "en"]),
  // The app shows the terms and the "not a doctor" notice before this is sent.
  acceptedTerms: z.literal(true),
});

const LoginBody = z.object({
  identifier: z.string().min(3).max(254),
  password: z.string().min(1).max(200),
});

export function authRoutes(ctx: AppContext): Router {
  const router = Router();

  // Slows down password guessing and mass sign-ups from one address.
  router.use(
    rateLimit({
      windowMs: 15 * 60 * 1000,
      limit: ctx.config.isProduction ? 30 : 1000,
      standardHeaders: "draft-8",
      legacyHeaders: false,
      handler: () => {
        throw new HttpError(429, "too_many_attempts");
      },
    }),
  );

  router.post("/register", async (req, res) => {
    const body = RegisterBody.parse(req.body);
    const id = normalizeIdentifier(body.identifier);
    if (!id) throw new HttpError(400, "invalid_identifier");

    const passwordHash = await hashPassword(body.password);
    const inserted = await ctx.db.query<UserRow>(
      `INSERT INTO users (identifier, identifier_type, password_hash, name, language, accepted_terms_at)
       VALUES ($1, $2, $3, $4, $5, now())
       ON CONFLICT (identifier) DO NOTHING
       RETURNING ${USER_COLUMNS}`,
      [id.identifier, id.type, passwordHash, body.name, body.language],
    );
    const row = inserted.rows[0];
    if (!row) throw new HttpError(409, "identifier_taken");
    res.status(201).json({ token: signToken(row.id, ctx.config.jwtSecret), user: toUser(row) });
  });

  router.post("/login", async (req, res) => {
    const body = LoginBody.parse(req.body);
    const id = normalizeIdentifier(body.identifier);
    const found = id
      ? await ctx.db.query<UserRow & { password_hash: string }>(
          `SELECT ${USER_COLUMNS}, password_hash FROM users WHERE identifier = $1`,
          [id.identifier],
        )
      : null;
    const row = found?.rows[0];
    // Same error whether the account is missing or the password is wrong.
    if (!row || !(await verifyPassword(body.password, row.password_hash))) {
      throw new HttpError(401, "invalid_credentials");
    }
    res.json({ token: signToken(row.id, ctx.config.jwtSecret), user: toUser(row) });
  });

  return router;
}
