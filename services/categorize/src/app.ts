import Anthropic from "@anthropic-ai/sdk";
import { InMemoryCache, type Cache } from "./cache.js";
import { createCategorizeHandler } from "./handler.js";
import { RateLimiter } from "./rate-limit.js";

/**
 * The production wiring, built once per function instance. The Anthropic
 * client reads ANTHROPIC_API_KEY from the environment. Swap the cache for
 * `createKvCache(...)` (see cache.ts) to share it across instances.
 */
export function createApp(cache: Cache = new InMemoryCache()) {
  return createCategorizeHandler({
    cache,
    client: new Anthropic({ timeout: 45_000, maxRetries: 2 }),
    rateLimiter: new RateLimiter(
      Number(process.env.CATEGORIZE_RATE_LIMIT ?? 30),
      Number(process.env.CATEGORIZE_RATE_WINDOW_MS ?? 60_000),
    ),
  });
}
