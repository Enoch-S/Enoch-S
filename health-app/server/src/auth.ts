import crypto from "node:crypto";
import { promisify } from "node:util";
import type { NextFunction, Request, Response } from "express";
import jwt from "jsonwebtoken";
import type { Db } from "./db.js";
import { HttpError } from "./errors.js";

const scrypt = promisify(crypto.scrypt) as (
  password: string,
  salt: Buffer,
  keylen: number,
) => Promise<Buffer>;

export async function hashPassword(password: string): Promise<string> {
  const salt = crypto.randomBytes(16);
  const hash = await scrypt(password, salt, 64);
  return `scrypt$${salt.toString("base64")}$${hash.toString("base64")}`;
}

export async function verifyPassword(password: string, stored: string): Promise<boolean> {
  const [scheme, saltB64, hashB64] = stored.split("$");
  if (scheme !== "scrypt" || !saltB64 || !hashB64) return false;
  const expected = Buffer.from(hashB64, "base64");
  const actual = await scrypt(password, Buffer.from(saltB64, "base64"), expected.length);
  return crypto.timingSafeEqual(expected, actual);
}

export type IdentifierType = "phone" | "email";

/**
 * Accepts an email address or a phone number. Phone numbers written the local
 * Cambodian way (leading 0, e.g. 012 345 678) are stored as +855...
 */
export function normalizeIdentifier(raw: string): { identifier: string; type: IdentifierType } | null {
  const value = raw.trim();
  if (value.includes("@")) {
    return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value) && value.length <= 254
      ? { identifier: value.toLowerCase(), type: "email" }
      : null;
  }
  const compact = value.replace(/[\s\-().]/g, "");
  let digits: string;
  if (compact.startsWith("+")) digits = compact.slice(1);
  else if (compact.startsWith("00")) digits = compact.slice(2);
  else if (compact.startsWith("0")) digits = `855${compact.slice(1)}`;
  else return null;
  if (!/^[1-9]\d{7,14}$/.test(digits)) return null;
  return { identifier: `+${digits}`, type: "phone" };
}

const TOKEN_TTL = "30d";

export function signToken(userId: string, secret: string): string {
  return jwt.sign({ sub: userId }, secret, { algorithm: "HS256", expiresIn: TOKEN_TTL });
}

const USER_ID = Symbol("userId");

/** The signed-in user's id, set by requireAuth. */
export function userIdOf(req: Request<any>): string {
  const id = (req as unknown as Record<symbol, string | undefined>)[USER_ID];
  if (!id) throw new HttpError(401, "unauthorized");
  return id;
}

export function requireAuth(db: Db, secret: string) {
  return async (req: Request, _res: Response, next: NextFunction) => {
    const header = req.headers.authorization ?? "";
    const token = header.startsWith("Bearer ") ? header.slice(7) : "";
    let userId: string;
    try {
      const payload = jwt.verify(token, secret, { algorithms: ["HS256"] });
      if (typeof payload === "string" || typeof payload.sub !== "string") throw new Error("bad token");
      userId = payload.sub;
    } catch {
      throw new HttpError(401, "unauthorized");
    }
    // The account may have been deleted since the token was issued.
    const found = await db.query("SELECT 1 FROM users WHERE id = $1", [userId]);
    if (found.rowCount === 0) throw new HttpError(401, "unauthorized");
    (req as unknown as Record<symbol, string>)[USER_ID] = userId;
    next();
  };
}

/** Short-lived signature so the app can load an image by URL without a header. */
export function signImageUrl(imageId: string, secret: string, ttlSeconds = 3600): string {
  const exp = Math.floor(Date.now() / 1000) + ttlSeconds;
  return `/images/${imageId}?exp=${exp}&sig=${imageSignature(imageId, exp, secret)}`;
}

export function verifyImageSignature(imageId: string, exp: number, sig: string, secret: string): boolean {
  if (!Number.isFinite(exp) || exp < Date.now() / 1000) return false;
  const expected = Buffer.from(imageSignature(imageId, exp, secret));
  const actual = Buffer.from(sig);
  return expected.length === actual.length && crypto.timingSafeEqual(expected, actual);
}

function imageSignature(imageId: string, exp: number, secret: string): string {
  return crypto.createHmac("sha256", secret).update(`image:${imageId}:${exp}`).digest("base64url");
}
