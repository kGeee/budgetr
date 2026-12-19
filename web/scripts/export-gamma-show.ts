/**
 * Export one gamma snapshot into the social slideshow generator.
 *
 *   npm run gamma:export                      # SPX, today, 1:15 PM local
 *   npm run gamma:export -- --ticker SPY --at 13:15 --window 15 --date 2026-12-11
 *
 * `--at` is this machine's local clock. The default, 1:15 PM, is fifteen
 * minutes after the 1:00 PM Pacific close, which is when the 15-minute-delayed
 * chain has caught up to the closing print. `--window` is how far back the
 * "what changed" slide compares.
 *
 * When run within ten minutes of `--at` it fetches the chain and records a
 * snapshot first, so it works on a schedule without the desk open. Otherwise
 * it uses what the desk recorded. It never invents a snapshot: with nothing
 * recorded near `--at` it exits non-zero and says why.
 *
 * Writes marketing/social/gamma-show.js, which index.html loads; render the
 * PNGs with `node marketing/social/render.mjs` from the repo root.
 */
import fs from "node:fs";
import path from "node:path";
import {
  BUCKET_MS,
  bucketOf,
  captureGammaSnapshot,
  latestGammaSnapshot,
  loadGammaChain,
  loadGammaSession,
  snapshotNear,
  GAMMA_SCOPES,
  type GammaScope,
} from "@/lib/gamma-desk";
import { buildGammaShow, showScript } from "@/lib/gamma-show";

function arg(name: string, fallback: string): string {
  const i = process.argv.indexOf(`--${name}`);
  return i > -1 && process.argv[i + 1] ? process.argv[i + 1] : fallback;
}

function fail(message: string): never {
  console.error(`✗ ${message}`);
  process.exit(1);
}

const pad = (n: number) => String(n).padStart(2, "0");
const today = new Date();
const ticker = arg("ticker", "SPX").toUpperCase();
const scope = arg("scope", "0dte") as GammaScope;
const at = arg("at", "13:15");
const windowMinutes = Number(arg("window", "15"));
const date = arg("date", `${today.getFullYear()}-${pad(today.getMonth() + 1)}-${pad(today.getDate())}`);
const out = path.resolve(arg("out", path.join("..", "marketing", "social", "gamma-show.js")));

if (!GAMMA_SCOPES.includes(scope)) fail(`--scope must be one of ${GAMMA_SCOPES.join(", ")}`);
if (!/^\d{1,2}:\d{2}$/.test(at)) fail("--at must be HH:MM on a 24-hour clock, e.g. 13:15");
if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) fail("--date must be YYYY-MM-DD");
if (!(windowMinutes > 0)) fail("--window must be a positive number of minutes");

const [y, m, d] = date.split("-").map(Number);
const [hh, mm] = at.split(":").map(Number);
const target = new Date(y, m - 1, d, hh, mm).getTime();
const timeLabel = (t: number) =>
  new Date(t).toLocaleTimeString("en-US", { hour: "numeric", minute: "2-digit", timeZoneName: "short" });

async function main() {
  // On schedule: record the moment ourselves rather than rely on an open desk.
  if (Math.abs(Date.now() - target) <= 10 * 60_000) {
    const { chain, issue } = await loadGammaChain(ticker);
    if (chain) captureGammaSnapshot(ticker, chain);
    else console.warn(`! No live chain (${issue}); falling back to recorded snapshots.`);
  }

  const snap = latestGammaSnapshot(ticker, scope, bucketOf(target));
  if (!snap || snap.bucket < target - 30 * 60_000) {
    fail(
      `No ${ticker} snapshot was recorded within 30 minutes before ${at} on ${date}. ` +
        `Either the chain feed refused the request or the Gamma desk was not recording then.`,
    );
  }

  const session = loadGammaSession(ticker, scope, snap.date);
  const before = snapshotNear(session, snap.bucket - windowMinutes * 60_000, BUCKET_MS);

  const show = buildGammaShow({
    ticker,
    date: snap.date,
    timeLabel: timeLabel(snap.bucket),
    at: snap,
    before: before && before.bucket !== snap.bucket ? { state: before, timeLabel: timeLabel(before.bucket) } : null,
    windowMinutes,
  });

  fs.mkdirSync(path.dirname(out), { recursive: true });
  fs.writeFileSync(out, showScript([show]));
  console.log(`✓ ${show.slides.length} slides for ${ticker} at ${timeLabel(snap.bucket)} → ${out}`);
  if (!before) console.log(`  No snapshot ${windowMinutes} minutes earlier, so the "what changed" slide was left out.`);
  console.log("  Render the PNGs from the repo root with: node marketing/social/render.mjs");
}

main().then(
  () => process.exit(0),
  (e) => fail(String(e?.message ?? e)),
);
