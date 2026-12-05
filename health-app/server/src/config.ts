import path from "node:path";

function bool(value: string | undefined): boolean {
  return value === "1" || value === "true";
}

function int(value: string | undefined, fallback: number): number {
  const n = Number.parseInt(value ?? "", 10);
  return Number.isFinite(n) ? n : fallback;
}

const EFFORTS = ["low", "medium", "high", "xhigh", "max"] as const;
export type Effort = (typeof EFFORTS)[number];

export interface Config {
  port: number;
  databaseUrl: string;
  jwtSecret: string;
  aiModel: string;
  aiEffort: Effort;
  aiMock: boolean;
  uploadDir: string;
  dailyMessageLimit: number;
  trustProxy: number;
  isProduction: boolean;
}

export function loadConfig(env: NodeJS.ProcessEnv = process.env): Config {
  const isProduction = env.NODE_ENV === "production";
  const jwtSecret = env.JWT_SECRET ?? "";
  if (jwtSecret.length < 32) {
    throw new Error("JWT_SECRET must be set to a random string of at least 32 characters");
  }
  const databaseUrl = env.DATABASE_URL ?? "";
  if (!databaseUrl) throw new Error("DATABASE_URL must be set");

  // "auto" (used by the trial setup) means: scripted replies until an API key is provided.
  const aiMock = env.AI_MOCK === "auto" ? !env.ANTHROPIC_API_KEY : bool(env.AI_MOCK);
  if (aiMock && isProduction) {
    throw new Error("AI_MOCK returns scripted replies and must not be enabled in production");
  }

  const effort = (env.AI_EFFORT ?? "high") as Effort;
  if (!EFFORTS.includes(effort)) {
    throw new Error(`AI_EFFORT must be one of ${EFFORTS.join(", ")}`);
  }

  return {
    port: int(env.PORT, 4000),
    databaseUrl,
    jwtSecret,
    aiModel: env.AI_MODEL || "claude-opus-5-5",
    aiEffort: effort,
    aiMock,
    uploadDir: path.resolve(env.UPLOAD_DIR || "./uploads"),
    dailyMessageLimit: int(env.DAILY_MESSAGE_LIMIT, 60),
    trustProxy: int(env.TRUST_PROXY, 0),
    isProduction,
  };
}
