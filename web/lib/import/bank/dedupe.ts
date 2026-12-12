/**
 * Duplicate protection for bank imports — pure, no DB.
 *
 * Two layers, because there are two ways to double-count:
 *
 *  1. Re-importing the same data. Each imported row gets a deterministic id: the
 *     source's own id when it has one (YNAB/Actual id, OFX FITID), else a hash of
 *     date + amount + description + an occurrence index for identical same-day
 *     rows. The commit's ON CONFLICT DO NOTHING makes a re-import a no-op.
 *
 *  2. The same purchase arriving from two places: a CSV row for a charge Plaid
 *     (or a YNAB import) already brought in. Ids can't catch that, so before
 *     commit each incoming row is matched against rows already in the destination
 *     account: same amount to the cent, dates within a few days (banks post a
 *     day or two after the purchase date budgeting apps record). Each existing row
 *     can absorb at most one incoming row.
 */
import { createHash } from "node:crypto";

export const DATE_WINDOW_DAYS = 3;

function hash(s: string): string {
  return createHash("sha256").update(s).digest("hex").slice(0, 24);
}

export function normalizeName(s: string): string {
  return s.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
}

/** Stable id for an imported bank transaction (prefix keeps it clear of Plaid ids). */
export function bankTxnId(input: {
  accountId: string;
  externalId: string | null;
  date: string;
  amount: number;
  name: string;
  seq: number;
}): string {
  if (input.externalId && input.externalId.trim()) {
    return `impb_${hash(`${input.accountId} ext ${input.externalId.trim()}`)}`;
  }
  return `impb_${hash(
    [input.accountId, input.date, input.amount.toFixed(2), normalizeName(input.name), String(input.seq)].join(" "),
  )}`;
}

export type ExistingRow = { id: string; accountId: string; date: string; amount: number; name: string };
export type IncomingRow = { key: string; id: string; accountId: string; date: string; amount: number; name: string };

function dayNum(d: string): number {
  return Math.round(Date.parse(`${d}T00:00:00Z`) / 86_400_000);
}

/** Similarity 0..1 on shared words, used only to break ties between candidates. */
function nameScore(a: string, b: string): number {
  const wa = new Set(normalizeName(a).split(" ").filter((w) => w.length > 2));
  const wb = new Set(normalizeName(b).split(" ").filter((w) => w.length > 2));
  if (wa.size === 0 || wb.size === 0) return 0;
  let shared = 0;
  for (const w of wa) if (wb.has(w)) shared++;
  return shared / Math.min(wa.size, wb.size);
}

/**
 * For each incoming row, the existing row it duplicates (if any). Rows whose id
 * already exists are reported separately as `alreadyImported`, not here.
 * Returns incoming key → existing id.
 */
export function findDuplicates(
  incoming: IncomingRow[],
  existing: ExistingRow[],
  windowDays = DATE_WINDOW_DAYS,
): { duplicates: Map<string, string>; alreadyImported: Set<string> } {
  const existingIds = new Set(existing.map((e) => e.id));
  const alreadyImported = new Set<string>();
  const byAcctAmount = new Map<string, ExistingRow[]>();
  for (const e of existing) {
    const k = `${e.accountId}|${e.amount.toFixed(2)}`;
    const list = byAcctAmount.get(k) ?? byAcctAmount.set(k, []).get(k)!;
    list.push(e);
  }
  const claimed = new Set<string>();
  const duplicates = new Map<string, string>();

  // Exact-date matches first so a near-date neighbour can't steal a row's twin.
  const sorted = [...incoming].sort((a, b) => a.date.localeCompare(b.date));
  for (const pass of [0, 1] as const) {
    for (const r of sorted) {
      if (existingIds.has(r.id)) {
        alreadyImported.add(r.key);
        continue;
      }
      if (duplicates.has(r.key)) continue;
      const cands = byAcctAmount.get(`${r.accountId}|${r.amount.toFixed(2)}`) ?? [];
      let best: ExistingRow | null = null;
      let bestScore = -Infinity;
      for (const c of cands) {
        if (claimed.has(c.id)) continue;
        const gap = Math.abs(dayNum(c.date) - dayNum(r.date));
        if (pass === 0 ? gap !== 0 : gap > windowDays) continue;
        const score = -gap + nameScore(c.name, r.name);
        if (score > bestScore) {
          bestScore = score;
          best = c;
        }
      }
      if (best) {
        claimed.add(best.id);
        duplicates.set(r.key, best.id);
      }
    }
  }
  return { duplicates, alreadyImported };
}
