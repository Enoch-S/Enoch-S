import { getItem, removeItem, setItem } from "./storage";

const DEFAULT_API_URL = normalizeUrl(process.env.EXPO_PUBLIC_API_URL ?? "http://localhost:4000");
const API_URL_KEY = "apiUrl";

/**
 * Trial builds let the tester point the app at their own server from the
 * welcome screen. Release builds leave this off, so the address is fixed.
 */
export const CAN_CHANGE_SERVER = process.env.EXPO_PUBLIC_ALLOW_SERVER_CHANGE === "1";

let apiUrl = DEFAULT_API_URL;

function normalizeUrl(value: string): string {
  const trimmed = value.trim().replace(/\/+$/, "");
  return /^https?:\/\//i.test(trimmed) ? trimmed : `http://${trimmed}`;
}

export function getApiUrl(): string {
  return apiUrl;
}

/** Loads the address saved on this phone, if this build allows changing it. Call once at startup. */
export async function loadApiUrl(): Promise<void> {
  if (!CAN_CHANGE_SERVER) return;
  const stored = await getItem(API_URL_KEY);
  if (stored) apiUrl = stored;
}

/** Saves a new server address, or goes back to the built-in one when given an empty string. */
export async function saveApiUrl(value: string): Promise<string> {
  if (value.trim()) {
    apiUrl = normalizeUrl(value);
    await setItem(API_URL_KEY, apiUrl);
  } else {
    apiUrl = DEFAULT_API_URL;
    await removeItem(API_URL_KEY);
  }
  return apiUrl;
}

/** True if a server of this app answers at the address. */
export async function checkServer(value: string): Promise<boolean> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 8000);
  try {
    const res = await fetch(`${normalizeUrl(value)}/health`, { signal: controller.signal });
    return res.ok && ((await res.json()) as { ok?: boolean }).ok === true;
  } catch {
    return false;
  } finally {
    clearTimeout(timer);
  }
}

export type Language = "km" | "en";
export type Urgency = "emergency" | "urgent" | "soon" | "self_care";
export type Likelihood = "high" | "medium" | "low";

export interface User {
  id: string;
  identifier: string;
  identifierType: "phone" | "email";
  name: string;
  language: Language;
  birthYear: number | null;
  sex: "male" | "female" | null;
  chronicConditions: string;
  allergies: string;
  medications: string;
}

export interface Assessment {
  urgency: Urgency;
  summary: string;
  possible_conditions: { name: string; likelihood: Likelihood; explanation: string }[];
  self_care: string[];
  warning_signs: string[];
  where_to_go: string;
}

export interface AiReply {
  kind: "question" | "assessment" | "emergency";
  message: string;
  title: string;
  quick_replies: string[];
  request_photo: boolean;
  assessment: Assessment | null;
}

export interface ChatMessage {
  id: string;
  role: "user" | "assistant";
  text: string;
  reply: AiReply | null;
  images: { id: string; url: string }[];
  createdAt: string;
}

export interface Consultation {
  id: string;
  title: string;
  status: "active" | "assessed";
  urgency: Urgency | null;
  createdAt: string;
  updatedAt: string;
}

/** `code` is one of the server's error codes, or "network" when it could not be reached. */
export class ApiError extends Error {
  constructor(
    public readonly code: string,
    public readonly status: number,
  ) {
    super(code);
  }
}

let token: string | null = null;
let onUnauthorized: (() => void) | null = null;

export function setToken(value: string | null) {
  token = value;
}

/** Called when the server rejects the stored token, so the app can return to the login screen. */
export function setUnauthorizedHandler(handler: (() => void) | null) {
  onUnauthorized = handler;
}

// Replies involve a model call with images, so allow well beyond a normal request.
const TIMEOUT_MS = 120_000;

async function request<T>(method: string, path: string, body?: unknown): Promise<T> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), TIMEOUT_MS);
  let res: Response;
  try {
    res = await fetch(apiUrl + path, {
      method,
      headers: {
        ...(body !== undefined ? { "Content-Type": "application/json" } : {}),
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
      },
      body: body !== undefined ? JSON.stringify(body) : undefined,
      signal: controller.signal,
    });
  } catch {
    throw new ApiError("network", 0);
  } finally {
    clearTimeout(timer);
  }

  if (res.status === 204) return undefined as T;
  let data: unknown = null;
  try {
    data = await res.json();
  } catch {
    // Non-JSON body, e.g. an error page from a proxy in front of the server.
  }
  if (!res.ok) {
    const code = (data as { error?: string } | null)?.error ?? "server_error";
    if (res.status === 401 && code === "unauthorized") onUnauthorized?.();
    throw new ApiError(code, res.status);
  }
  return data as T;
}

export const api = {
  register: (body: { identifier: string; password: string; name: string; language: Language; acceptedTerms: true }) =>
    request<{ token: string; user: User }>("POST", "/auth/register", body),
  login: (body: { identifier: string; password: string }) =>
    request<{ token: string; user: User }>("POST", "/auth/login", body),
  me: () => request<{ user: User }>("GET", "/me"),
  updateMe: (body: Partial<Omit<User, "id" | "identifier" | "identifierType">>) =>
    request<{ user: User }>("PATCH", "/me", body),
  deleteMe: (password: string) => request<void>("DELETE", "/me", { password }),
  listConsultations: () => request<{ consultations: Consultation[] }>("GET", "/consultations"),
  createConsultation: () => request<{ consultation: Consultation }>("POST", "/consultations"),
  getConsultation: (id: string) =>
    request<{ consultation: Consultation; messages: ChatMessage[] }>("GET", `/consultations/${id}`),
  deleteConsultation: (id: string) => request<void>("DELETE", `/consultations/${id}`),
  sendMessage: (id: string, body: { text: string; images: string[] }) =>
    request<{ consultation: Consultation; userMessage: ChatMessage; assistantMessage: ChatMessage }>(
      "POST",
      `/consultations/${id}/messages`,
      body,
    ),
};

export function imageUrl(path: string): string {
  return apiUrl + path;
}
