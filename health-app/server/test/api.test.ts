/**
 * End-to-end tests of the HTTP API against a real Postgres database, with the
 * model replaced by scripted replies.
 *
 *   TEST_DATABASE_URL=postgres://health:health@localhost:5432/health_test npm test
 *
 * The database named in TEST_DATABASE_URL is wiped at the start of the run.
 */
import assert from "node:assert/strict";
import fs from "node:fs/promises";
import type { AddressInfo } from "node:net";
import os from "node:os";
import path from "node:path";
import { after, before, test } from "node:test";
import { buildMessages, MockClient, normalizeReply, AiError, type AiClient, type ConsultationInput } from "../src/ai/client.js";
import { ReplySchema } from "../src/ai/schema.js";
import { createApp } from "../src/app.js";
import { normalizeIdentifier } from "../src/auth.js";
import { loadConfig } from "../src/config.js";
import { createDb, migrate } from "../src/db.js";
import { ImageStore } from "../src/images.js";

const databaseUrl = process.env.TEST_DATABASE_URL;
if (!databaseUrl) throw new Error("Set TEST_DATABASE_URL to a throwaway Postgres database");

// Smallest valid PNG: one transparent pixel.
const PNG =
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==";

/** Records what the model would have been sent, and can be told to fail. */
class RecordingAi implements AiClient {
  private readonly mock = new MockClient();
  calls: ConsultationInput[] = [];
  failNext: AiError | null = null;

  async reply(input: ConsultationInput) {
    this.calls.push(input);
    if (this.failNext) {
      const err = this.failNext;
      this.failNext = null;
      throw err;
    }
    return this.mock.reply(input);
  }
}

const ai = new RecordingAi();
const db = createDb(databaseUrl);
let uploadDir: string;
let base: string;
let close: () => Promise<void>;

before(async () => {
  await db.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public;");
  await migrate(db);
  await migrate(db); // second run must be a no-op
  uploadDir = await fs.mkdtemp(path.join(os.tmpdir(), "health-uploads-"));
  const config = loadConfig({
    DATABASE_URL: databaseUrl,
    JWT_SECRET: "test-secret-test-secret-test-secret-test",
    UPLOAD_DIR: uploadDir,
    DAILY_MESSAGE_LIMIT: "8",
  });
  const images = new ImageStore(config.uploadDir);
  await images.init();
  const server = createApp({ config, db, ai, images }).listen(0);
  base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
  close = () => new Promise((resolve) => server.close(() => resolve()));
});

after(async () => {
  await close();
  await db.end();
  await fs.rm(uploadDir, { recursive: true, force: true });
});

async function api(method: string, url: string, body?: unknown, token?: string) {
  const res = await fetch(base + url, {
    method,
    headers: {
      ...(body !== undefined ? { "Content-Type": "application/json" } : {}),
      ...(token ? { Authorization: `Bearer ${token}` } : {}),
    },
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  const text = await res.text();
  return { status: res.status, body: text ? JSON.parse(text) : null };
}

async function register(identifier: string, language: "km" | "en" = "km") {
  const res = await api("POST", "/auth/register", {
    identifier,
    password: "correct horse",
    name: "Sokha",
    language,
    acceptedTerms: true,
  });
  assert.equal(res.status, 201);
  return res.body.token as string;
}

test("phone numbers and emails are normalised", () => {
  assert.deepEqual(normalizeIdentifier("012 345 678"), { identifier: "+85512345678", type: "phone" });
  assert.deepEqual(normalizeIdentifier("+855 12-345-678"), { identifier: "+85512345678", type: "phone" });
  assert.deepEqual(normalizeIdentifier(" Dara@Example.com "), { identifier: "dara@example.com", type: "email" });
  assert.equal(normalizeIdentifier("12345"), null);
  assert.equal(normalizeIdentifier("not an email@"), null);
});

test("register, log in, and reject bad input", async () => {
  const token = await register("012 345 678");
  assert.ok(token);

  // Same number written differently is the same account.
  const dup = await api("POST", "/auth/register", {
    identifier: "+85512345678",
    password: "another pass",
    name: "X",
    language: "en",
    acceptedTerms: true,
  });
  assert.deepEqual([dup.status, dup.body.error], [409, "identifier_taken"]);

  const noTerms = await api("POST", "/auth/register", {
    identifier: "a@b.co",
    password: "correct horse",
    name: "X",
    language: "en",
    acceptedTerms: false,
  });
  assert.equal(noTerms.status, 400);

  const shortPassword = await api("POST", "/auth/register", {
    identifier: "a@b.co",
    password: "short",
    name: "X",
    language: "en",
    acceptedTerms: true,
  });
  assert.equal(shortPassword.status, 400);

  const login = await api("POST", "/auth/login", { identifier: "012345678", password: "correct horse" });
  assert.equal(login.status, 200);
  assert.equal(login.body.user.identifier, "+85512345678");
  assert.equal(login.body.user.password_hash, undefined);

  const wrong = await api("POST", "/auth/login", { identifier: "012345678", password: "wrong" });
  assert.deepEqual([wrong.status, wrong.body.error], [401, "invalid_credentials"]);
  const unknown = await api("POST", "/auth/login", { identifier: "099999999", password: "correct horse" });
  assert.deepEqual([unknown.status, unknown.body.error], [401, "invalid_credentials"]);

  assert.equal((await api("GET", "/me")).status, 401);
  assert.equal((await api("GET", "/me", undefined, "garbage")).status, 401);
});

test("profile updates reach the model with the first message", async () => {
  const token = await register("profile@example.com", "en");
  const updated = await api(
    "PATCH",
    "/me",
    { birthYear: 1990, sex: "female", allergies: "penicillin", chronicConditions: "asthma" },
    token,
  );
  assert.equal(updated.status, 200);
  assert.equal(updated.body.user.allergies, "penicillin");
  assert.equal((await api("PATCH", "/me", { birthYear: 3000 }, token)).status, 400);
  assert.equal((await api("PATCH", "/me", { sex: "robot" }, token)).status, 400);

  const created = await api("POST", "/consultations", undefined, token);
  const id = created.body.consultation.id as string;
  ai.calls = [];
  const sent = await api("POST", `/consultations/${id}/messages`, { text: "I have a rash" }, token);
  assert.equal(sent.status, 201);

  const messages = buildMessages(ai.calls[0]!);
  const first = messages[0]!.content;
  assert.ok(Array.isArray(first));
  const profile = first[0]!;
  assert.ok(profile.type === "text" && profile.text.includes("penicillin") && profile.text.includes("asthma"));
  assert.ok(profile.type === "text" && profile.text.includes("Preferred language: English"));
});

test("a full consultation: questions, photo, assessment", async () => {
  const token = await register("flow@example.com");
  const created = await api("POST", "/consultations", undefined, token);
  assert.equal(created.status, 201);
  const id = created.body.consultation.id as string;

  // Not listed until it has a message.
  assert.equal((await api("GET", "/consultations", undefined, token)).body.consultations.length, 0);

  const first = await api("POST", `/consultations/${id}/messages`, { text: "ខ្ញុំមានកន្ទួលរមាស់" }, token);
  assert.equal(first.status, 201);
  assert.equal(first.body.assistantMessage.reply.kind, "question");
  assert.ok(first.body.assistantMessage.reply.quick_replies.length > 0);
  assert.match(first.body.assistantMessage.text, /[ក-៿]/, "Khmer in, Khmer out");

  const second = await api("POST", `/consultations/${id}/messages`, { text: "២-៣ ថ្ងៃ" }, token);
  assert.equal(second.body.assistantMessage.reply.request_photo, true);

  ai.calls = [];
  const third = await api("POST", `/consultations/${id}/messages`, { images: [PNG] }, token);
  assert.equal(third.status, 201);
  assert.equal(third.body.assistantMessage.reply.kind, "assessment");
  assert.equal(third.body.consultation.status, "assessed");
  assert.equal(third.body.consultation.urgency, "soon");
  assert.equal(third.body.userMessage.images.length, 1);

  // The model received the whole history, with the photo as an image block and
  // earlier assistant turns as the JSON it produced.
  const messages = buildMessages(ai.calls[0]!);
  assert.deepEqual(
    messages.map((m) => m.role),
    ["user", "assistant", "user", "assistant", "user"],
  );
  const last = messages[4]!.content;
  assert.ok(Array.isArray(last) && last[0]!.type === "image" && last[1]!.type === "text");
  assert.ok(typeof messages[1]!.content === "string");
  assert.ok(ReplySchema.safeParse(JSON.parse(messages[1]!.content as string)).success);

  // The stored photo is served through its signed URL, and only with a valid signature.
  const imageUrl = third.body.userMessage.images[0].url as string;
  const image = await fetch(base + imageUrl);
  assert.equal(image.status, 200);
  assert.equal(image.headers.get("content-type"), "image/png");
  assert.equal((await fetch(base + imageUrl.replace(/sig=.{4}/, "sig=AAAA"))).status, 404);
  assert.equal((await fetch(base + imageUrl.replace(/exp=\d+/, "exp=1"))).status, 404);

  const detail = await api("GET", `/consultations/${id}`, undefined, token);
  assert.equal(detail.body.messages.length, 6);
  assert.equal(detail.body.messages[4].images.length, 1);

  const list = await api("GET", "/consultations", undefined, token);
  assert.equal(list.body.consultations.length, 1);
  assert.equal(list.body.consultations[0].title, "កន្ទួលលើស្បែក");

  // Deleting removes the rows and the file on disk.
  assert.equal((await fs.readdir(uploadDir)).length, 1);
  assert.equal((await api("DELETE", `/consultations/${id}`, undefined, token)).status, 204);
  assert.equal((await fs.readdir(uploadDir)).length, 0);
  assert.equal((await api("GET", `/consultations/${id}`, undefined, token)).status, 404);
});

test("danger signs produce an emergency reply", async () => {
  const token = await register("emergency@example.com", "en");
  const id = (await api("POST", "/consultations", undefined, token)).body.consultation.id as string;
  const res = await api("POST", `/consultations/${id}/messages`, { text: "I have chest pain" }, token);
  assert.equal(res.body.assistantMessage.reply.kind, "emergency");
  assert.equal(res.body.consultation.urgency, "emergency");
});

test("people cannot read or write each other's consultations", async () => {
  const alice = await register("alice@example.com");
  const bob = await register("bob@example.com");
  const id = (await api("POST", "/consultations", undefined, alice)).body.consultation.id as string;
  await api("POST", `/consultations/${id}/messages`, { text: "private" }, alice);

  assert.equal((await api("GET", `/consultations/${id}`, undefined, bob)).status, 404);
  assert.equal((await api("POST", `/consultations/${id}/messages`, { text: "hi" }, bob)).status, 404);
  assert.equal((await api("DELETE", `/consultations/${id}`, undefined, bob)).status, 404);
  assert.equal((await api("GET", "/consultations/not-a-uuid", undefined, bob)).status, 404);
  assert.equal((await api("GET", "/consultations", undefined, bob)).body.consultations.length, 0);
});

test("bad messages are rejected", async () => {
  const token = await register("bad@example.com");
  const id = (await api("POST", "/consultations", undefined, token)).body.consultation.id as string;
  const url = `/consultations/${id}/messages`;
  assert.equal((await api("POST", url, { text: "   " }, token)).status, 400);
  assert.equal((await api("POST", url, { images: [PNG, PNG, PNG, PNG] }, token)).status, 400);

  const notImage = await api("POST", url, { images: [Buffer.from("<script>alert(1)</script>").toString("base64")] }, token);
  assert.deepEqual([notImage.status, notImage.body.error], [400, "invalid_image"]);

  const huge = await api("POST", url, { images: [Buffer.concat([Buffer.from(PNG, "base64"), Buffer.alloc(6 * 1024 * 1024)]).toString("base64")] }, token);
  assert.deepEqual([huge.status, huge.body.error], [413, "image_too_large"]);
  assert.equal((await fs.readdir(uploadDir)).length, 0);
});

test("a failed model call leaves nothing behind, so the message can be resent", async () => {
  const token = await register("retry@example.com");
  const id = (await api("POST", "/consultations", undefined, token)).body.consultation.id as string;
  const url = `/consultations/${id}/messages`;

  ai.failNext = new AiError("busy", "simulated overload");
  const failed = await api("POST", url, { text: "hello", images: [PNG] }, token);
  assert.deepEqual([failed.status, failed.body.error], [503, "ai_busy"]);
  assert.equal((await api("GET", `/consultations/${id}`, undefined, token)).body.messages.length, 0);
  assert.equal((await fs.readdir(uploadDir)).length, 0);

  ai.failNext = new AiError("declined", "simulated refusal");
  const declined = await api("POST", url, { text: "hello" }, token);
  assert.deepEqual([declined.status, declined.body.error], [422, "ai_declined"]);

  const retried = await api("POST", url, { text: "hello" }, token);
  assert.equal(retried.status, 201);
  assert.equal((await api("GET", `/consultations/${id}`, undefined, token)).body.messages.length, 2);
});

test("the daily message limit is enforced", async () => {
  const token = await register("limit@example.com");
  const id = (await api("POST", "/consultations", undefined, token)).body.consultation.id as string;
  for (let i = 0; i < 8; i++) {
    assert.equal((await api("POST", `/consultations/${id}/messages`, { text: `message ${i}` }, token)).status, 201);
  }
  const over = await api("POST", `/consultations/${id}/messages`, { text: "one more" }, token);
  assert.deepEqual([over.status, over.body.error], [429, "daily_limit"]);
});

test("deleting an account removes its data and invalidates the token", async () => {
  const token = await register("gone@example.com");
  const id = (await api("POST", "/consultations", undefined, token)).body.consultation.id as string;
  await api("POST", `/consultations/${id}/messages`, { text: "photo", images: [PNG] }, token);
  assert.equal((await fs.readdir(uploadDir)).length, 1);

  assert.equal((await api("DELETE", "/me", { password: "wrong" }, token)).status, 401);
  assert.equal((await api("DELETE", "/me", { password: "correct horse" }, token)).status, 204);
  assert.equal((await api("GET", "/me", undefined, token)).status, 401);
  assert.equal((await fs.readdir(uploadDir)).length, 0);
  const left = await db.query("SELECT 1 FROM consultations WHERE id = $1", [id]);
  assert.equal(left.rowCount, 0);
});

test("model replies are normalised before they reach the app", () => {
  const question = normalizeReply({
    kind: "question",
    message: "?",
    title: "t",
    quick_replies: ["1", "2", "3", "4", "5", "6", "7"],
    request_photo: false,
    assessment: null,
  });
  assert.equal(question.quick_replies.length, 5);

  assert.throws(
    () => normalizeReply({ kind: "assessment", message: "m", title: "t", quick_replies: [], request_photo: false, assessment: null }),
    AiError,
  );

  const emergency = normalizeReply({
    kind: "emergency",
    message: "go now",
    title: "t",
    quick_replies: ["ok"],
    request_photo: true,
    assessment: { urgency: "soon", summary: "s", possible_conditions: [], self_care: [], warning_signs: [], where_to_go: "" },
  });
  assert.equal(emergency.assessment?.urgency, "emergency");
  assert.deepEqual(emergency.quick_replies, []);
});

test("config refuses unsafe settings", () => {
  const good = { DATABASE_URL: "postgres://x", JWT_SECRET: "x".repeat(32) };
  assert.throws(() => loadConfig({ ...good, JWT_SECRET: "short" }), /JWT_SECRET/);
  assert.throws(() => loadConfig({ ...good, NODE_ENV: "production", AI_MOCK: "true" }), /AI_MOCK/);
  assert.equal(loadConfig(good).aiModel, "claude-opus-5-5");
  assert.equal(loadConfig({ ...good, AI_MOCK: "auto" }).aiMock, true);
  assert.equal(loadConfig({ ...good, AI_MOCK: "auto", ANTHROPIC_API_KEY: "key" }).aiMock, false);
});
