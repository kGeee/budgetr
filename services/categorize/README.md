# categorize — shared payee → category lookup

A small, separately deployable service the budgetr iPhone app calls (opt-in)
to estimate categories for bank transactions that arrive without one
(SimpleFIN supplies none). It answers in the app's category vocabulary — the
Plaid primary keys the default categories are seeded with (`FOOD_AND_DRINK`,
`TRAVEL`, …), see `src/vocabulary.ts`.

The phone tries its own steps first (the user's rules, a bundled merchant
table, its own result cache — `apple/Budgetr/Bank/Categorise/`) and only sends
what is left. For each payee this service tries, cheapest first:

1. **Cache** — the shared payee → category cache (key = normalised payee).
2. **Claude Haiku** (`claude-haiku-5-5`) — one request for all cache misses in
   the batch, a cached system prompt holding the fixed vocabulary, structured
   output (JSON schema) with a category and a confidence per payee.
3. **Claude Haiku + web search** (`web_search_20260318`, `max_uses` ≤ 5) — one
   more request, only for payees step 2 answered below confidence 0.7 (or
   `UNKNOWN`). The answer comes back through a strict `record_categories` tool.

Results of steps 2 and 3 are cached: known answers 90 days, unknown 7 days.

## Wire format

`POST /v1/categorize`, `Content-Type: application/json`

```json
{ "payees": ["blue bottle", "acme widgets"] }
```

→ `200`

```json
{ "results": [
  { "payee": "blue bottle", "categoryKey": "FOOD_AND_DRINK", "confidence": 0.97, "source": "cache" },
  { "payee": "acme widgets", "categoryKey": null, "confidence": 0, "source": "search" }
] }
```

- `payees`: 1–50 strings, each 1–80 characters, no control characters, and no
  other field in the body. Anything else is a `400` (`405` for another method,
  `413` over 16 KB, `415` without a JSON content type, `429` over the per-IP
  rate limit, with `Retry-After`).
- `payee` echoes the string as sent; `categoryKey` is a vocabulary key or
  `null` (unknown); `source` is `cache`, `model` or `search`.
- A payee **missing** from `results` means the server couldn't process it this
  time (the Anthropic API was unavailable); the phone asks again later. A
  refusal or a truncated reply (`stop_reason` `refusal` / `max_tokens`) yields
  `null` for the payees involved.

`contract/wire-example.json` is the canonical example; the Swift client tests
(`apple/Tests/CategoriseEstimatorTests.swift`) and `test/handler.test.ts` both
load it. Change it only together with both sides.

## Privacy

- The phone sends only the normalised payee text — never amounts, dates,
  account names or ids — and filters out person-to-person payees (Venmo, Zelle,
  Cash App, transfers to a named person, checks) before sending. The feature is
  off by default on the phone.
- The service logs no payee text: error logs carry only a status code or an
  error class name. The cache is the only place payees are stored.
- Payees are untrusted text. They reach the model JSON-encoded inside a
  `<payees>` block (angle brackets escaped so a payee can't close it), and the
  system prompt tells the model to treat them strictly as data.

## Develop

```sh
cd services/categorize
npm install
npm test            # vitest; the Anthropic client is mocked, no network
npm run typecheck   # tsc --noEmit
```

To run it locally against the real API: `npx vercel dev`, then
`curl -X POST localhost:3000/v1/categorize -H 'content-type: application/json' -d '{"payees":["blue bottle"]}'`.
For credentials, `ant auth login` (or set `ANTHROPIC_API_KEY`) before
starting it.

## Deploy (Vercel)

1. `cd services/categorize && npx vercel link` — create a new project with
   this folder as its root (Framework preset: *Other*). It is independent of
   the `web/` deployment.
2. `npx vercel env add ANTHROPIC_API_KEY production` — the only required
   variable. Optional: `CATEGORIZE_RATE_LIMIT` (requests per window per IP,
   default 30) and `CATEGORIZE_RATE_WINDOW_MS` (default 60000).
3. `npx vercel deploy --prod`. The function is `api/v1/categorize.ts`;
   `vercel.json` rewrites `/v1/categorize` to it and allows 60 s per request.
4. Optional, recommended once there is traffic:
   - **Shared cache.** The default `InMemoryCache` is per function instance
     and lost on a cold start. Add a Redis store from the Vercel Marketplace
     (Upstash), `npm i @upstash/redis`, and in `src/app.ts` pass
     `createKvCache(Redis.fromEnv())` to `createApp` (see `src/cache.ts`).
   - **Global rate limit.** The built-in limiter is per instance too; add a
     Vercel Firewall rate-limit rule on `/v1/categorize` for a hard cap.
5. Point the phone at it — see below.

### What the phone needs

The iPhone resolves the server's base URL (`CategoryLookupConfig` in
`apple/Budgetr/Bank/Categorise/CategoryLookupClient.swift`) from, in order:

1. `UserDefaults` key `budgetr.categoryLookup.baseURL` (a settings / debug override);
2. the `BudgetrCategorizeURL` key in the app's Info.plist (add it under
   `targets.Budgetr.info.properties` in `apple/project.yml`, e.g.
   `BudgetrCategorizeURL: https://<your-project>.vercel.app`);
3. otherwise no server — the remote step is skipped.

The remote step also needs the user's opt-in: `UserDefaults` Bool
`budgetr.categoryLookup.remoteEnabled` (default false).

## Cost

Claude Haiku 5.5: $0.10 per million input tokens, $0.50 per million output
tokens (prompts under 100K tokens). The Batch API's discount is not used: the
phone waits for the answer.

- **Model step, per request of 50 cache misses:** ~1,000 tokens of system
  prompt (cached after the first request, so mostly billed at the cache-read
  rate) + ~700 tokens of payees in, ~1,500 tokens of JSON out
  → roughly $0.0002 in + $0.00075 out ≈ **$0.001 per 50 payees**.
- **Search step:** only for the unsure ones. Each request may run up to 5
  searches; search results add input tokens (a few thousand per search, so
  ≈ $0.001–0.002 per request at $0.10/M) and each search is billed per use
  at the web search tool's own rate (check current pricing — historically
  $10 per 1,000 searches, i.e. up to ~$0.05 per request at 5 searches). This
  is the dominant cost; lower `max_uses` in `src/classify.ts` or raise the
  threshold to trade coverage for cost.
- **A new user's first sync:** after the bundled table, typically a few
  hundred unknown payees → ~5 model requests (< $0.01) plus a few search
  requests (cents). Afterwards nearly everything is a cache hit on the phone
  or the server.
