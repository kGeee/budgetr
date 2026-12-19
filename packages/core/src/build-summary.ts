// buildSummary — the only way a Summary comes into existence (spec T1).
//
// Deterministic and pure: the same DesktopReadModel produces byte-identical
// JSON, so an unchanged desktop state never churns the relay blob. All §4
// invariants are enforced here at generation time: integer cents, bounded
// arrays, precomputed budget state, and positions stripped to symbol + value.

import {
  MAX_APPLIED_OP_IDS,
  MAX_CATEGORIES,
  MAX_PEOPLE,
  MAX_GAMMA,
  MAX_GAMMA_EXPIRIES,
  MAX_GAMMA_POINTS,
  MAX_GAMMA_ROWS,
  MAX_RECAPS,
  MAX_RECAP_MONTHS,
  MAX_RECAP_POINTS,
  MAX_RECAP_ROWS,
  MAX_SCAN_RESULTS,
  MAX_SETTLE_SUGGESTIONS,
  MAX_SHARED,
  MAX_CURVE_POINTS,
  MAX_RECENT_TXNS,
  MAX_LEDGER_TXNS,
  MAX_SECTOR_SLICES,
  MAX_SPARK_POINTS,
  MAX_STRATEGIES,
  OUTBOX_VERSION,
  SUMMARY_VERSION,
  type AccountKind,
  type AlertKind,
  type BudgetState,
  type InvestmentsSummary,
  type GammaSummary,
  type RecapRow,
  type RecapSummary,
  type SparkPoint,
  type Summary,
} from './contracts.js';
import { assertValidSummary } from './validate.js';

// The desktop reads its DB into this plain snapshot, then hands it over.
// Nothing here holds a DB handle; arrays may be unbounded and unsorted.
// Position inputs may carry extra fields (basis, greeks, …) — buildSummary
// strips them; they never reach the contract.
export interface DesktopReadModel {
  now: number; // unix seconds — caller supplies the clock (purity)
  appliedOpIds: string[]; // full applied-op history, newest last
  netWorthCents: number;
  netWorthSpark: Array<{ d: number; cents: number }>;
  accounts: Array<{ id: string; name: string; kind: AccountKind; cents: number }>;
  budgets: Array<{ category: string; spentCents: number; limitCents: number; fixed?: boolean }>;
  transactions: Array<{
    id: string;
    ts: number;
    merchant: string;
    cents: number;
    category: string;
    pending: boolean;
  }>;
  positions: Array<{
    symbol: string;
    cents: number;
    name?: string;
    dayBp?: number;
    pnlCents?: number;
    qtyLabel?: string;
    sector?: string;
    [extra: string]: unknown;
  }>;
  alerts: Array<{ id: string; kind: AlertKind; text: string; ts: number }>;
  // Daily spending totals, positive cents. Optional.
  spendByDay?: Array<{ d: number; cents: number }>;
  // Budgeted categories only, budget month only. Optional.
  budgetSpendByDay?: Array<{ d: number; cents: number }>;
  flexibleSpendByDay?: Array<{ d: number; cents: number }>;
  positionPx?: Array<{ symbol: string; micros: number }>;
  /** Every transaction from the first day of last month on; unsorted is fine. */
  ledger?: DesktopReadModel['transactions'];
  // Active categories in display order. Optional.
  categories?: Array<{ id: string; name: string; icon?: string | null; group: 'income' | 'spending' | 'transfer' }>;
  // Optional shared-expense detail (contract v2). Absent on installs that have
  // never split a bill, which is why every field below is optional.
  people?: Array<{
    id: string;
    name: string;
    color?: string | null;
    cents: number;
    openCount: number;
    lastSettledAt?: number | null;
    handle?: string | null;
  }>;
  shared?: Array<{
    id: string;
    txnId: string;
    ts: number;
    merchant: string;
    cents: number;
    myCents: number;
    shares: Array<{ personId: string; cents: number }>;
    itemized?: boolean;
    note?: string | null;
    [extra: string]: unknown;
  }>;
  settleSuggestions?: Array<{
    txnId: string;
    personId: string;
    ts: number;
    cents: number;
    detail: string;
  }>;
  // Year / quarter recaps, already in contract shape apart from bounds and
  // rounding (figures may be float cents on input).
  recaps?: RecapSummary[];
  // Nearest-expiry dealer gamma per symbol, in contract shape apart from
  // bounds and rounding.
  gamma?: GammaSummary[];
  scans?: Array<{
    opId: string;
    txnId: string;
    ts: number;
    receiptJson?: string | null;
    error?: string | null;
  }>;
  // Optional investments detail. Strategy inputs may carry extra fields
  // (maxProfit, payoffLegs, …) — buildSummary strips to the contract shape.
  investments?: {
    valueCents: number;
    spark: Array<{ d: number; cents: number }>;
    sectors: Array<{ sector: string; cents: number }>;
    strategies: Array<{
      id: string;
      underlying: string;
      label: string;
      detail: string;
      expiry: number;
      cents: number;
      // Pre-rendered payoff outputs (see contracts.ts). Optional; may be float
      // cents on input — buildSummary rounds and bounds them.
      curve?: Array<{ p: number; pnl: number }>;
      breakevens?: number[];
      maxProfitCents?: number | null;
      maxLossCents?: number | null;
      [extra: string]: unknown;
    }>;
  };
}

// warn at ≥85% of limit, over when spent exceeds limit. Integer-only math.
// TODO(T4): replace with the pacing logic extracted from web/ if it proves
// smarter than a flat threshold (e.g. day-of-month aware).
export function computeBudgetState(spentCents: number, limitCents: number): BudgetState {
  if (limitCents <= 0) return spentCents > 0 ? 'over' : 'ok';
  if (spentCents > limitCents) return 'over';
  if (spentCents * 100 >= limitCents * 85) return 'warn';
  return 'ok';
}

/** Round to integer cents; reject anything that isn't a finite number. */
function cents(x: number, what: string): number {
  if (typeof x !== 'number' || !Number.isFinite(x)) {
    throw new TypeError(`${what}: expected a finite number, got ${x}`);
  }
  return Math.round(x);
}

function seconds(x: number, what: string): number {
  return cents(x, what); // same rule: finite → integer
}

// Sort ascending, round, then dedupe by day (last write wins) so the spark is
// strictly ascending — the validator rejects duplicate day keys.
function buildSpark(raw: Array<{ d: number; cents: number }>, what: string): SparkPoint[] {
  const byDay = new Map<number, number>();
  for (const [i, p] of [...raw].sort((a, b) => a.d - b.d).entries()) {
    byDay.set(seconds(p.d, `${what}[${i}].d`), cents(p.cents, `${what}[${i}].cents`));
  }
  return [...byDay.entries()]
    .sort((a, b) => a[0] - b[0])
    .slice(-MAX_SPARK_POINTS)
    .map(([d, c]) => ({ d, cents: c }));
}

function buildInvestments(inv: NonNullable<DesktopReadModel['investments']>): InvestmentsSummary {
  // Descending by value; everything past the cap collapses into "Other" so
  // the donut stays legible and the blob stays bounded.
  const sorted = [...inv.sectors]
    .map((s) => ({ sector: s.sector, cents: cents(s.cents, `sector ${s.sector}`) }))
    .sort((a, b) => b.cents - a.cents || (a.sector < b.sector ? -1 : a.sector > b.sector ? 1 : 0));
  const kept = sorted.slice(0, MAX_SECTOR_SLICES - 1);
  const rest = sorted.slice(MAX_SECTOR_SLICES - 1);
  const sectors =
    rest.length > 1
      ? [...kept, { sector: 'Other', cents: rest.reduce((acc, s) => acc + s.cents, 0) }]
      : sorted.slice(0, MAX_SECTOR_SLICES);

  // "Topical" = soonest expiry first. Strip to exactly the contract keys:
  // anything basis-derived (maxProfit, payoffLegs, …) dies here.
  const strategies = [...inv.strategies]
    .sort((a, b) => a.expiry - b.expiry || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))
    .slice(0, MAX_STRATEGIES)
    .map((st) => {
      const curve = st.curve
        ?.slice(0, MAX_CURVE_POINTS)
        .map((v, j) => ({ p: cents(v.p, `strategy ${st.id} curve[${j}].p`), pnl: cents(v.pnl, `strategy ${st.id} curve[${j}].pnl`) }))
        .sort((a, b) => a.p - b.p);
      return {
        id: st.id,
        underlying: st.underlying,
        label: st.label,
        detail: st.detail,
        expiry: seconds(st.expiry, `strategy ${st.id} expiry`),
        cents: cents(st.cents, `strategy ${st.id}`),
        ...(curve && curve.length >= 2 ? { curve } : {}),
        ...(st.breakevens ? { breakevens: st.breakevens.map((b, j) => cents(b, `strategy ${st.id} breakevens[${j}]`)).sort((a, b) => a - b) } : {}),
        ...(st.maxProfitCents !== undefined
          ? { maxProfitCents: st.maxProfitCents === null ? null : cents(st.maxProfitCents, `strategy ${st.id} maxProfit`) }
          : {}),
        ...(st.maxLossCents !== undefined
          ? { maxLossCents: st.maxLossCents === null ? null : cents(st.maxLossCents, `strategy ${st.id} maxLoss`) }
          : {}),
      };
    });

  return {
    valueCents: cents(inv.valueCents, 'investments value'),
    spark: buildSpark(inv.spark, 'investments.spark'),
    sectors,
    strategies,
  };
}

export function buildSummary(model: DesktopReadModel): Summary {
  const spark = buildSpark(model.netWorthSpark, 'spark');

  const accounts = [...model.accounts]
    .sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))
    .map((a) => ({ id: a.id, name: a.name, kind: a.kind, cents: cents(a.cents, `account ${a.id}`) }));

  const budgets = [...model.budgets]
    .sort((a, b) => (a.category < b.category ? -1 : a.category > b.category ? 1 : 0))
    .map((b) => {
      const spentCents = cents(b.spentCents, `budget ${b.category} spent`);
      const limitCents = cents(b.limitCents, `budget ${b.category} limit`);
      return {
        category: b.category,
        spentCents,
        limitCents,
        state: computeBudgetState(spentCents, limitCents),
        ...(b.fixed ? { fixed: true } : {}),
      };
    });

  const recent = [...model.transactions]
    .sort((a, b) => b.ts - a.ts || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))
    .slice(0, MAX_RECENT_TXNS)
    .map((t) => ({
      id: t.id,
      ts: seconds(t.ts, `txn ${t.id} ts`),
      merchant: t.merchant,
      cents: cents(t.cents, `txn ${t.id}`),
      category: t.category,
      pending: t.pending,
    }));

  const ledger = model.ledger
    ? [...model.ledger]
        .sort((a, b) => b.ts - a.ts || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))
        .slice(0, MAX_LEDGER_TXNS)
        .map((t) => ({
          id: t.id,
          ts: seconds(t.ts, `ledger ${t.id} ts`),
          merchant: t.merchant,
          cents: cents(t.cents, `ledger ${t.id}`),
          category: t.category,
          pending: t.pending,
        }))
    : undefined;

  // Strip to the pre-rendered display keys only: raw basis, greeks, and lots
  // must be unreconstructable from the wire (spec invariant 2).
  const positions = [...model.positions]
    .sort((a, b) => b.cents - a.cents || (a.symbol < b.symbol ? -1 : a.symbol > b.symbol ? 1 : 0))
    .map((p) => ({
      symbol: p.symbol,
      cents: cents(p.cents, `position ${p.symbol}`),
      ...(p.name !== undefined ? { name: p.name } : {}),
      ...(p.dayBp !== undefined ? { dayBp: cents(p.dayBp, `position ${p.symbol} dayBp`) } : {}),
      ...(p.pnlCents !== undefined ? { pnlCents: cents(p.pnlCents, `position ${p.symbol} pnl`) } : {}),
      ...(p.qtyLabel !== undefined ? { qtyLabel: p.qtyLabel } : {}),
      ...(p.sector !== undefined ? { sector: p.sector } : {}),
    }));

  // Unit prices at publish time, for positions that still exist after the
  // strip above. Non-positive or non-finite prices are dropped, not rounded.
  const known = new Set(positions.map((p) => p.symbol));
  const positionPx = [...(model.positionPx ?? [])]
    .filter((p) => known.has(p.symbol) && Number.isFinite(p.micros) && p.micros >= 1)
    .sort((a, b) => (a.symbol < b.symbol ? -1 : a.symbol > b.symbol ? 1 : 0))
    .map((p) => ({ symbol: p.symbol, micros: Math.round(p.micros) }));

  const alerts = [...model.alerts]
    .sort((a, b) => b.ts - a.ts || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0))
    .map((a) => ({ id: a.id, kind: a.kind, text: a.text, ts: seconds(a.ts, `alert ${a.id} ts`) }));

  const summary: Summary = {
    v: SUMMARY_VERSION,
    asOf: seconds(model.now, 'now'),
    appliedOpIds: model.appliedOpIds.slice(-MAX_APPLIED_OP_IDS),
    outboxVersion: OUTBOX_VERSION,
    netWorth: { cents: cents(model.netWorthCents, 'netWorth'), spark },
    accounts,
    budgets,
    recent,
    positions,
    alerts,
    ...(model.investments ? { investments: buildInvestments(model.investments) } : {}),
    ...(model.spendByDay ? { spendByDay: buildSpark(model.spendByDay, 'spendByDay') } : {}),
    ...(model.budgetSpendByDay ? { budgetSpendByDay: buildSpark(model.budgetSpendByDay, 'budgetSpendByDay') } : {}),
    ...(positionPx.length > 0 ? { positionPx } : {}),
    ...(ledger ? { ledger } : {}),
    // Only meaningful beside a fixed budget; dropped otherwise so a ledger with
    // nothing flagged publishes byte-for-byte what it did before.
    ...(model.flexibleSpendByDay && model.budgets.some((b) => b.fixed)
      ? { flexibleSpendByDay: buildSpark(model.flexibleSpendByDay, 'flexibleSpendByDay') }
      : {}),
    // Sorted and bounded like everything else, so an unchanged desktop state
    // still produces byte-identical JSON and never churns the relay blob.
    ...(model.people
      ? {
          people: [...model.people]
            .sort((a, b) => Math.abs(b.cents) - Math.abs(a.cents) || (a.id < b.id ? -1 : 1))
            .slice(0, MAX_PEOPLE)
            .map((p) => ({
              id: p.id,
              name: p.name,
              ...(p.color ? { color: p.color } : {}),
              cents: cents(p.cents, `person ${p.id}`),
              openCount: Math.max(0, Math.trunc(p.openCount)),
              ...(p.lastSettledAt ? { lastSettledAt: seconds(p.lastSettledAt, `person ${p.id} settled`) } : {}),
              ...(p.handle?.trim() ? { handle: p.handle.trim() } : {}),
            })),
        }
      : {}),
    ...(model.shared
      ? {
          shared: [...model.shared]
            .sort((a, b) => b.ts - a.ts || (a.id < b.id ? -1 : 1))
            .slice(0, MAX_SHARED)
            .map((e) => ({
              id: e.id,
              txnId: e.txnId,
              ts: seconds(e.ts, `shared ${e.id} ts`),
              merchant: e.merchant,
              cents: cents(e.cents, `shared ${e.id}`),
              myCents: cents(e.myCents, `shared ${e.id} mine`),
              shares: e.shares.map((sh) => ({
                personId: sh.personId,
                cents: cents(sh.cents, `shared ${e.id} share ${sh.personId}`),
              })),
              itemized: Boolean(e.itemized),
              ...(e.note ? { note: e.note } : {}),
            })),
        }
      : {}),
    ...(model.settleSuggestions
      ? {
          settleSuggestions: [...model.settleSuggestions]
            .sort((a, b) => b.ts - a.ts || (a.txnId < b.txnId ? -1 : 1))
            .slice(0, MAX_SETTLE_SUGGESTIONS)
            .map((sg) => ({
              txnId: sg.txnId,
              personId: sg.personId,
              ts: seconds(sg.ts, `suggestion ${sg.txnId} ts`),
              cents: cents(sg.cents, `suggestion ${sg.txnId}`),
              detail: sg.detail,
            })),
        }
      : {}),
    ...(model.scans
      ? {
          scans: [...model.scans]
            .sort((a, b) => b.ts - a.ts || (a.opId < b.opId ? -1 : 1))
            .slice(0, MAX_SCAN_RESULTS)
            .map((sc) => ({
              opId: sc.opId,
              txnId: sc.txnId,
              ts: seconds(sc.ts, `scan ${sc.opId} ts`),
              ...(sc.receiptJson ? { receiptJson: sc.receiptJson } : {}),
              ...(sc.error ? { error: sc.error } : {}),
            })),
        }
      : {}),
    ...(model.recaps?.length ? { recaps: model.recaps.slice(0, MAX_RECAPS).map(buildRecap) } : {}),
    ...(model.gamma?.length ? { gamma: model.gamma.slice(0, MAX_GAMMA).map(buildGamma) } : {}),
    ...(model.categories
      ? {
          categories: model.categories.slice(0, MAX_CATEGORIES).map((c) => ({
            id: c.id,
            name: c.name,
            ...(c.icon ? { icon: c.icon } : {}),
            group: c.group,
          })),
        }
      : {}),
  };

  assertValidSummary(summary); // generation is also the trust edge
  return summary;
}

/** Evenly thin to at most `max` points, always keeping both ends. */
function thinTo<T>(xs: T[], max: number): T[] {
  if (xs.length <= max) return xs;
  return Array.from({ length: max }, (_, i) => xs[Math.round((i * (xs.length - 1)) / (max - 1))]!);
}

/**
 * Rebuilt key by key, like the recap. The ladder keeps the strikes nearest to
 * spot when it is longer than the cap, and the session line is thinned.
 */
function buildGamma(g: GammaSummary): GammaSummary {
  const at = `gamma ${g.ticker}`;
  const int = (x: number) => cents(x, at);
  const spot = int(g.spot);
  const nearest = [...g.rows]
    .sort((a, b) => Math.abs(a.strike - spot) - Math.abs(b.strike - spot))
    .slice(0, MAX_GAMMA_ROWS)
    .sort((a, b) => a.strike - b.strike);
  return {
    ticker: g.ticker,
    asOf: seconds(g.asOf, at),
    expiries: g.expiries.slice(0, MAX_GAMMA_EXPIRIES),
    spot,
    call: int(g.call),
    put: int(g.put),
    net: int(g.net),
    ...(g.callWall != null ? { callWall: int(g.callWall) } : {}),
    ...(g.putWall != null ? { putWall: int(g.putWall) } : {}),
    ...(g.flip != null ? { flip: int(g.flip) } : {}),
    rows: nearest.map((r) => ({ strike: int(r.strike), call: int(r.call), put: int(r.put), net: int(r.net) })),
    session: thinTo(
      [...g.session].sort((a, b) => a.t - b.t),
      MAX_GAMMA_POINTS,
    ).map((p) => ({ t: seconds(p.t, at), net: int(p.net), spot: int(p.spot) })),
  };
}

/** Rebuilt key by key so nothing beyond the contract shape rides along. */
function buildRecap(r: RecapSummary): RecapSummary {
  const at = `recap ${r.key}`;
  const int = (n: number) => Math.round(n);
  const rows = (xs: RecapRow[]): RecapRow[] =>
    xs.slice(0, MAX_RECAP_ROWS).map((x) => ({
      name: x.name,
      cents: int(x.cents),
      ...(x.count !== undefined ? { count: Math.max(0, Math.trunc(x.count)) } : {}),
    }));
  const pt = (p: { d: number; cents: number }) => ({ d: seconds(p.d, at), cents: int(p.cents) });
  const leader = (x: { symbol: string; bp: number }) => ({ symbol: x.symbol, bp: int(x.bp) });
  return {
    key: r.key,
    label: r.label,
    kind: r.kind,
    from: seconds(r.from, at),
    to: seconds(r.to, at),
    days: Math.max(1, Math.trunc(r.days)),
    inProgress: Boolean(r.inProgress),
    spentCents: int(r.spentCents),
    earnedCents: int(r.earnedCents),
    txCount: Math.max(0, Math.trunc(r.txCount)),
    accountsCount: Math.max(0, Math.trunc(r.accountsCount)),
    ...(r.savingsBp !== undefined ? { savingsBp: int(r.savingsBp) } : {}),
    months: r.months
      .slice(-MAX_RECAP_MONTHS)
      .map((m) => ({ m: m.m, spentCents: int(m.spentCents), earnedCents: int(m.earnedCents) })),
    ...(r.biggestDay ? { biggestDay: pt(r.biggestDay) } : {}),
    categories: rows(r.categories),
    merchants: rows(r.merchants),
    ...(r.change
      ? {
          change: {
            prevLabel: r.change.prevLabel,
            prevCents: int(r.change.prevCents),
            deltaCents: int(r.change.deltaCents),
            movers: rows(r.change.movers),
          },
        }
      : {}),
    ...(r.portfolio
      ? {
          portfolio: {
            bp: int(r.portfolio.bp),
            ...(r.portfolio.spyBp !== undefined ? { spyBp: int(r.portfolio.spyBp) } : {}),
            ...(r.portfolio.best ? { best: leader(r.portfolio.best) } : {}),
            ...(r.portfolio.worst ? { worst: leader(r.portfolio.worst) } : {}),
            dividendsCents: int(r.portfolio.dividendsCents),
            optionsClosed: Math.max(0, Math.trunc(r.portfolio.optionsClosed)),
            optionsWins: Math.max(0, Math.trunc(r.portfolio.optionsWins)),
            buys: Math.max(0, Math.trunc(r.portfolio.buys)),
            sells: Math.max(0, Math.trunc(r.portfolio.sells)),
            series: thinTo(r.portfolio.series, MAX_RECAP_POINTS).map((p) => ({
              d: seconds(p.d, at),
              bp: int(p.bp),
              ...(p.spyBp !== undefined ? { spyBp: int(p.spyBp) } : {}),
            })),
          },
        }
      : {}),
    ...(r.netWorth
      ? {
          netWorth: {
            startCents: int(r.netWorth.startCents),
            endCents: int(r.netWorth.endCents),
            spark: thinTo(r.netWorth.spark, MAX_RECAP_POINTS).map(pt),
            ...(r.netWorth.milestone ? { milestone: pt(r.netWorth.milestone) } : {}),
          },
        }
      : {}),
    persona: { title: r.persona.title, line: r.persona.line },
  };
}
