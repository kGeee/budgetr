import { ttlFor, type Cache, type CacheEntry } from "./cache.js";
import { classifyWithModel, classifyWithSearch, type MessagesClient } from "./classify.js";
import { normalizePayee } from "./normalize.js";
import { clientIp, RateLimiter } from "./rate-limit.js";
import type { CategoryKey } from "./vocabulary.js";

export const MAX_PAYEES = 50;
export const MAX_PAYEE_LENGTH = 80;
export const MAX_BODY_BYTES = 16 * 1024;
/** Model answers below this go on to the web-search step. */
export const SEARCH_THRESHOLD = 0.7;

export interface CategorizeResult {
  payee: string;
  categoryKey: CategoryKey | null;
  confidence: number;
  source: "cache" | "model" | "search";
}

export interface HandlerDeps {
  cache: Cache;
  client: MessagesClient;
  rateLimiter?: RateLimiter;
  searchThreshold?: number;
}

type Validated = { ok: true; payees: string[] } | { ok: false; error: string };

// C0/C1 control characters and Unicode line/paragraph separators.
const CONTROL = /[\u0000-\u001f\u007f-\u009f\u2028\u2029]/;

/**
 * Strict request validation: a JSON object with exactly one key, `payees`, an
 * array of 1–50 strings, each 1–80 characters after trimming, no control
 * characters. Anything else is rejected.
 */
export function validateBody(body: unknown): Validated {
  if (!body || typeof body !== "object" || Array.isArray(body)) return { ok: false, error: "body must be a JSON object" };
  const keys = Object.keys(body);
  if (keys.length !== 1 || keys[0] !== "payees") return { ok: false, error: "body must have exactly one field, payees" };
  const payees = (body as { payees: unknown }).payees;
  if (!Array.isArray(payees)) return { ok: false, error: "payees must be an array" };
  if (payees.length === 0 || payees.length > MAX_PAYEES) return { ok: false, error: `payees must hold 1 to ${MAX_PAYEES} items` };
  for (const p of payees) {
    if (typeof p !== "string") return { ok: false, error: "every payee must be a string" };
    const t = p.trim();
    if (t.length === 0 || [...p].length > MAX_PAYEE_LENGTH) return { ok: false, error: `every payee must be 1 to ${MAX_PAYEE_LENGTH} characters` };
    if (CONTROL.test(p)) return { ok: false, error: "payees must not contain control characters" };
  }
  return { ok: true, payees: payees as string[] };
}

/** The lookup itself: cache → model (one batch) → search (the unsure ones) → cache writes. */
export async function categorize(payees: readonly string[], deps: HandlerDeps): Promise<CategorizeResult[]> {
  const threshold = deps.searchThreshold ?? SEARCH_THRESHOLD;
  const keyOf = new Map(payees.map((p) => [p, normalizePayee(p)] as const));
  const uniqueKeys = [...new Set(keyOf.values())];

  const answers = new Map<string, { entry: CacheEntry; source: CategorizeResult["source"] }>();
  const cached = await safeGet(deps.cache, uniqueKeys);
  for (const [key, entry] of cached) answers.set(key, { entry, source: "cache" });

  const misses = uniqueKeys.filter((k) => !answers.has(k));
  const writes = new Map<string, CacheEntry>();

  if (misses.length > 0) {
    const model = await classifyWithModel(deps.client, misses);
    const answered = model.answered;
    const unsure: string[] = [];
    for (const key of misses) {
      const c = model.results.get(key);
      if (!c) continue; // API failure: leave out, the client retries later
      if (c.categoryKey !== null && c.confidence >= threshold) {
        const entry: CacheEntry = { categoryKey: c.categoryKey, confidence: c.confidence, source: "model" };
        answers.set(key, { entry, source: "model" });
        writes.set(key, entry);
      } else if (answered) {
        unsure.push(key);
        // Fallback answer if search fails outright: the model's own guess.
        answers.set(key, { entry: { categoryKey: c.categoryKey, confidence: c.confidence, source: "model" }, source: "model" });
      } else {
        // Refusal / max_tokens / unparseable output: null for this payee, not
        // searched (one bad batch shouldn't fan out into a search) and not cached.
        answers.set(key, { entry: { categoryKey: null, confidence: 0, source: "model" }, source: "model" });
      }
    }

    if (unsure.length > 0) {
      const search = await classifyWithSearch(deps.client, unsure);
      for (const key of unsure) {
        const s = search.results.get(key);
        if (!s) continue; // search API failure: keep the model's guess, don't cache it
        const entry: CacheEntry = { categoryKey: s.categoryKey, confidence: s.categoryKey ? s.confidence : 0, source: "search" };
        answers.set(key, { entry, source: "search" });
        writes.set(key, entry);
      }
    }
  }

  await Promise.all([...writes].map(([key, entry]) => deps.cache.set(key, entry, ttlFor(entry)).catch(() => {})));

  const out: CategorizeResult[] = [];
  for (const payee of payees) {
    const a = answers.get(keyOf.get(payee)!);
    if (!a) continue;
    out.push({ payee, categoryKey: a.entry.categoryKey, confidence: round(a.entry.confidence), source: a.source });
  }
  return out;
}

function round(n: number): number {
  return Math.round(n * 1000) / 1000;
}

async function safeGet(cache: Cache, keys: string[]): Promise<Map<string, CacheEntry>> {
  try {
    return await cache.getMany(keys);
  } catch {
    return new Map();
  }
}

function json(status: number, body: unknown, headers: Record<string, string> = {}): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store", ...headers },
  });
}

/** A web-standard `Request → Response` handler for `POST /v1/categorize`. */
export function createCategorizeHandler(deps: HandlerDeps): (request: Request) => Promise<Response> {
  return async (request) => {
    if (request.method !== "POST") return json(405, { error: "method not allowed" }, { allow: "POST" });

    const wait = deps.rateLimiter?.hit(clientIp(request.headers)) ?? 0;
    if (wait > 0) return json(429, { error: "rate limited" }, { "retry-after": String(wait) });

    const type = request.headers.get("content-type") ?? "";
    if (!/^application\/json\b/i.test(type)) return json(415, { error: "content-type must be application/json" });
    const declared = Number(request.headers.get("content-length") ?? "0");
    if (declared > MAX_BODY_BYTES) return json(413, { error: "body too large" });

    let raw: string;
    try {
      raw = await request.text();
    } catch {
      return json(400, { error: "unreadable body" });
    }
    if (Buffer.byteLength(raw, "utf8") > MAX_BODY_BYTES) return json(413, { error: "body too large" });

    let body: unknown;
    try {
      body = JSON.parse(raw);
    } catch {
      return json(400, { error: "body must be JSON" });
    }
    const v = validateBody(body);
    if (!v.ok) return json(400, { error: v.error });

    try {
      const results = await categorize(v.payees, deps);
      return json(200, { results });
    } catch (err) {
      // Never log the request: it carries payee text.
      console.error(`categorize: internal error (${err instanceof Error ? err.name : "unknown"})`);
      return json(500, { error: "internal error" });
    }
  };
}
