// The phone's share of the recap: each period's story, reduced to the finished
// display figures in @budgetr/core's RecapSummary. The phone lays these out and
// computes nothing — every total, share and return here was worked out on the
// desktop from the whole ledger, which the phone never holds.

import { MAX_RECAPS, type RecapSummary } from "@budgetr/core";
import { buildRecapData, type RecapData } from "@/lib/recap";

const cents = (dollars: number): number => Math.round(dollars * 100);
/** Percent → basis points. */
const bp = (pct: number): number => Math.round(pct * 100);
const dayToUnix = (yyyyMmDd: string): number => Math.floor(Date.parse(`${yyyyMmDd}T00:00:00Z`) / 1000);

/** One period's RecapData in wire shape, or null when it has nothing to tell. */
export function toRecapSummary(d: RecapData): RecapSummary | null {
  const w = d.window;
  if (!w || d.empty) return null;

  const p = d.portfolio;
  const n = d.netWorth;
  return {
    key: d.period.key,
    label: d.period.label,
    kind: d.period.kind,
    from: dayToUnix(w.from),
    to: dayToUnix(w.to),
    days: w.days,
    inProgress: w.inProgress,
    spentCents: cents(d.totals.expenses),
    earnedCents: cents(d.totals.income),
    txCount: d.totals.txCount,
    accountsCount: d.accountsCount,
    ...(d.totals.savingsRate != null ? { savingsBp: Math.round(d.totals.savingsRate * 10_000) } : {}),
    months: d.cashflow.map((m) => ({ m: m.month, spentCents: cents(m.spent), earnedCents: cents(m.income) })),
    ...(d.biggestDay ? { biggestDay: { d: dayToUnix(d.biggestDay.date), cents: cents(d.biggestDay.spent) } } : {}),
    categories: d.categories.map((c) => ({ name: c.name, cents: cents(c.total) })),
    merchants: d.merchants.map((m) => ({ name: m.vendor, cents: cents(m.total), count: m.count })),
    ...(d.comparison
      ? {
          change: {
            prevLabel: d.comparison.prevLabel,
            prevCents: cents(d.comparison.prevExpenses),
            deltaCents: cents(d.comparison.delta),
            movers: d.comparison.movers.map((m) => ({ name: m.name, cents: cents(m.delta) })),
          },
        }
      : {}),
    ...(p
      ? {
          portfolio: {
            bp: bp(p.pct),
            ...(p.spyPct != null ? { spyBp: bp(p.spyPct) } : {}),
            ...(p.best ? { best: { symbol: p.best.ticker, bp: bp(p.best.pct) } } : {}),
            ...(p.worst ? { worst: { symbol: p.worst.ticker, bp: bp(p.worst.pct) } } : {}),
            dividendsCents: cents(p.dividends.total),
            optionsClosed: p.options?.closed ?? 0,
            optionsWins: p.options?.wins ?? 0,
            buys: p.trades.buys,
            sells: p.trades.sells,
            series: p.series.map((pt) => ({
              d: dayToUnix(pt.date),
              bp: bp(pt.you),
              ...(pt.spy != null ? { spyBp: bp(pt.spy) } : {}),
            })),
          },
        }
      : {}),
    ...(n
      ? {
          netWorth: {
            startCents: cents(n.start),
            endCents: cents(n.end),
            spark: n.series.map((pt) => ({ d: dayToUnix(pt.date), cents: cents(pt.value) })),
            ...(n.milestone ? { milestone: { d: dayToUnix(n.milestone.date), cents: cents(n.milestone.amount) } } : {}),
          },
        }
      : {}),
    persona: { title: d.persona.title, line: d.persona.reason },
  };
}

// The sync engine ticks every minute; a recap reads the whole ledger and a
// year of price history, and its figures barely move within an hour.
const TTL_MS = 30 * 60_000;
let cached: { at: number; recaps: RecapSummary[] } | null = null;

/** Every period the desktop's picker offers, newest first, cached for half an hour. */
export async function loadRecaps(now = Date.now()): Promise<RecapSummary[]> {
  if (cached && now - cached.at < TTL_MS) return cached.recaps;
  const first = await buildRecapData(undefined);
  const recaps: RecapSummary[] = [];
  for (const period of first.periods.slice(0, MAX_RECAPS)) {
    const data = period.key === first.period.key ? first : await buildRecapData(period.key);
    const summary = toRecapSummary(data);
    if (summary) recaps.push(summary);
  }
  cached = { at: now, recaps };
  return recaps;
}
