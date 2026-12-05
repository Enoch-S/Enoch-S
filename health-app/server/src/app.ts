import cors from "cors";
import express, { type ErrorRequestHandler, type Express } from "express";
import helmet from "helmet";
import { z } from "zod";
import type { AiClient } from "./ai/client.js";
import { requireAuth, verifyImageSignature } from "./auth.js";
import type { Config } from "./config.js";
import type { Db } from "./db.js";
import { HttpError } from "./errors.js";
import type { ImageStore } from "./images.js";
import { authRoutes } from "./routes/auth.js";
import { consultationRoutes } from "./routes/consultations.js";
import { meRoutes } from "./routes/me.js";

export interface AppContext {
  config: Config;
  db: Db;
  ai: AiClient;
  images: ImageStore;
}

export function createApp(ctx: AppContext): Express {
  const app = express();
  app.set("trust proxy", ctx.config.trustProxy);
  app.disable("x-powered-by");
  app.use(helmet({ crossOriginResourcePolicy: { policy: "cross-origin" } }));
  app.use(cors());
  // Up to three photos per message arrive as base64 inside the JSON body.
  app.use(express.json({ limit: "22mb" }));

  app.get("/health", (_req, res) => {
    res.json({ ok: true });
  });

  app.use("/auth", authRoutes(ctx));

  const auth = requireAuth(ctx.db, ctx.config.jwtSecret);
  app.use("/me", auth, meRoutes(ctx));
  app.use("/consultations", auth, consultationRoutes(ctx));

  // Images are fetched by <Image> components, which cannot send an auth header,
  // so the URL itself carries a short-lived signature (see signImageUrl).
  app.get("/images/:id", async (req, res) => {
    const id = z.uuid().safeParse(req.params.id);
    const exp = Number(req.query.exp);
    const sig = typeof req.query.sig === "string" ? req.query.sig : "";
    if (!id.success || !verifyImageSignature(id.data, exp, sig, ctx.config.jwtSecret)) {
      throw new HttpError(404, "not_found");
    }
    const found = await ctx.db.query<{ media_type: string; file_name: string }>(
      "SELECT media_type, file_name FROM images WHERE id = $1",
      [id.data],
    );
    const row = found.rows[0];
    if (!row) throw new HttpError(404, "not_found");
    res.set("Content-Type", row.media_type);
    res.set("Cache-Control", "private, max-age=3600");
    res.send(await ctx.images.read(row.file_name));
  });

  app.use((_req, _res) => {
    throw new HttpError(404, "not_found");
  });

  const onError: ErrorRequestHandler = (err, _req, res, _next) => {
    if (err instanceof HttpError) {
      res.status(err.status).json({ error: err.code });
      return;
    }
    if (err instanceof z.ZodError) {
      res.status(400).json({ error: "invalid_request" });
      return;
    }
    // Body-parser errors (malformed JSON, body too large) carry their own status.
    const status = typeof err?.status === "number" && err.status >= 400 && err.status < 500 ? err.status : 500;
    if (status === 500) console.error(err);
    res.status(status).json({ error: status === 413 ? "image_too_large" : status === 500 ? "server_error" : "invalid_request" });
  };
  app.use(onError);

  return app;
}
