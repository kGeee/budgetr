import type { CategoryKey } from "./vocabulary.js";

/** One remembered answer. `categoryKey: null` = nobody knew. */
export interface CacheEntry {
  categoryKey: CategoryKey | null;
  confidence: number;
  /** Which step produced it. */
  source: "model" | "search";
}

/**
 * The shared payee -> category cache. Keys are `normalizePayee` output. The
 * cache is the only place payee text is kept by this service.
 */
export interface Cache {
  getMany(keys: readonly string[]): Promise<Map<string, CacheEntry>>;
  set(key: string, entry: CacheEntry, ttlSeconds: number): Promise<void>;
}

/** Known answers live 90 days, unknown ones 7. */
export const KNOWN_TTL_SECONDS = 90 * 86_400;
export const UNKNOWN_TTL_SECONDS = 7 * 86_400;

export function ttlFor(entry: CacheEntry): number {
  return entry.categoryKey === null ? UNKNOWN_TTL_SECONDS : KNOWN_TTL_SECONDS;
}

/**
 * Per-instance LRU-ish map with TTLs. On Vercel each function instance has its
 * own, and it is lost on a cold start — fine for development and a small
 * deployment; use `createKvCache` for a cache shared across instances.
 */
export class InMemoryCache implements Cache {
  private readonly map = new Map<string, { entry: CacheEntry; expiresAt: number }>();

  constructor(
    private readonly maxEntries = 50_000,
    private readonly now: () => number = Date.now,
  ) {}

  async getMany(keys: readonly string[]): Promise<Map<string, CacheEntry>> {
    const out = new Map<string, CacheEntry>();
    const t = this.now();
    for (const key of keys) {
      const hit = this.map.get(key);
      if (!hit) continue;
      if (hit.expiresAt <= t) {
        this.map.delete(key);
        continue;
      }
      out.set(key, hit.entry);
    }
    return out;
  }

  async set(key: string, entry: CacheEntry, ttlSeconds: number): Promise<void> {
    this.map.delete(key);
    this.map.set(key, { entry, expiresAt: this.now() + ttlSeconds * 1000 });
    while (this.map.size > this.maxEntries) {
      const oldest = this.map.keys().next().value;
      if (oldest === undefined) break;
      this.map.delete(oldest);
    }
  }

  get size(): number {
    return this.map.size;
  }
}

/**
 * The few calls a key-value store must offer — the shape of Upstash Redis
 * (`@upstash/redis`), which is what Vercel's Marketplace "Redis" provides:
 *
 * ```ts
 * import { Redis } from "@upstash/redis";
 * const cache = createKvCache(Redis.fromEnv());   // KV_REST_API_URL / KV_REST_API_TOKEN
 * ```
 *
 * Any store with `mget` and `set(key, value, { ex })` works the same way.
 * Not exercised against a live store — the adapter is covered with a fake.
 */
export interface KvLike {
  mget<T>(...keys: string[]): Promise<(T | null)[]>;
  set(key: string, value: unknown, opts: { ex: number }): Promise<unknown>;
}

export function createKvCache(kv: KvLike, prefix = "cat:v1:"): Cache {
  return {
    async getMany(keys) {
      const out = new Map<string, CacheEntry>();
      if (keys.length === 0) return out;
      const values = await kv.mget<CacheEntry | string>(...keys.map((k) => prefix + k));
      keys.forEach((key, i) => {
        const raw = values[i];
        const entry = typeof raw === "string" ? safeParse(raw) : raw;
        if (entry && typeof entry === "object" && "confidence" in entry) out.set(key, entry);
      });
      return out;
    },
    async set(key, entry, ttlSeconds) {
      await kv.set(prefix + key, entry, { ex: ttlSeconds });
    },
  };
}

function safeParse(raw: string): CacheEntry | null {
  try {
    return JSON.parse(raw) as CacheEntry;
  } catch {
    return null;
  }
}
