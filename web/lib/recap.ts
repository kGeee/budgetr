/**
 * Recap assembly — the year / quarter "in review" story.
 *
 * `buildRecapData(key)` gathers one period's worth of everything the ledger
 * knows — spending, categories, merchants, the swing against the prior period,
 * portfolio return, net worth — into a plain serializable object the story
 * cards render. Figures stay in the USD storage currency; the client formats
 * them through formatMoney so display currency and privacy mode apply.
 *
 * Every section is optional. A period the ledger only partly covers, a setup
 * with no brokerage, a failed price fetch: each drops its own card rather than
 * printing a number that isn't backed by data.
 */

import { format } from "date-fns";
import { sql } from "drizzle-orm";
import { db } from "@/db";
import {
  getAccounts,
  getBiggestPurchases,
  getCategorySpendForPeriod,
  getDailySpendRange,
  getDividendTransactions,
  getHoldings,
  getImportedHoldings,
  getInvestmentTransactions,
  getManualHoldings,
  getNetWorthSeries,
  getPeriodTotals,
  getRealizedGains,
  getRecurringStreams,
  getTopMerchantsForPeriod,
  type BiggestPurchase,
  type TopMerchant,
} from "@/lib/queries";
import { toValueSeries, twrIndexSeries } from "@/lib/benchmark";
import { parseOccSymbol } from "@/lib/options";
import { cleanTransactionName } from "@/lib/utils";
import { buildReconstructedSeriesWithFlows, getTickerHistories } from "@/lib/portfolio-history";
import {
  changeBetween,
  clampWindow,
  crossedMilestone,
  daysInclusive,
  defaultRecapKey,
  listRecapPeriods,
  mergeVendors,
  monthBounds,
  monthExtremes,
  monthsBetween,
  movers,
  parseRecapKey,
  pickPersona,
  shareRows,
  thin,
  valueAt,
  type DatedValue,
  type MonthSpend,
  type Mover,
  type Persona,
  type RecapKind,
  type RecapWindow,
  type ShareRow,
} from "@/lib/recap-math";

export type RecapPortfolio = {
  /** Time-weighted return over [from, to], percent. */
  pct: number;
  from: string;
  to: string;
  /** S&P 500 (SPY) over the same dates, or null when it couldn't be priced. */
  spyPct: number | null;
  best: { ticker: string; pct: number } | null;
  worst: { ticker: string; pct: number } | null;
  dividends: { total: number; count: number };
  /** Option positions closed in the window; null when there were none. */
  options: { closed: number; wins: number } | null;
  trades: { buys: number; sells: number };
  /** Cumulative return since `from`, in percent, for the comparison chart. */
  series: { date: string; you: number; spy: number | null }[];
  /** Held tickers ranked by price change over the window, best first. */
  holdings: { ticker: string; pct: number }[];
};

export type RecapNetWorth = {
  from: string;
  to: string;
  start: number;
  end: number;
  delta: number;
  pct: number | null;
  series: DatedValue[];
  milestone: { amount: number; date: string } | null;
  high: DatedValue;
  low: DatedValue;
};

export type RecapData = {
  period: { key: string; kind: RecapKind; label: string; year: number; quarter: number | null; prevLabel: string };
  /** Every period the picker offers, newest first. */
  periods: { key: string; kind: RecapKind; label: string }[];
  window: RecapWindow | null;
  /** Nothing was spent or earned in the window. */
  empty: boolean;
  totals: { income: number; expenses: number; net: number; txCount: number; perDay: number; savingsRate: number | null };
  accountsCount: number;
  months: MonthSpend[];
  biggestMonth: MonthSpend | null;
  lightestMonth: MonthSpend | null;
  /** Money in and out per month, for the wide layout's cashflow chart. */
  cashflow: { month: string; spent: number; income: number }[];
  /** The single heaviest spending day in the window. */
  biggestDay: { date: string; spent: number } | null;
  biggestPurchases: BiggestPurchase[];
  categories: ShareRow[];
  /** Up to ten categories with the prior period's figure where one exists. */
  categoriesDetail: (ShareRow & { prev: number | null })[];
  recurring: { count: number; monthly: number; top: { name: string; monthly: number }[] } | null;
  merchants: TopMerchant[];
  /** The top ten payees; `merchants` is the first five of these. */
  merchantsDetail: TopMerchant[];
  mostVisited: { vendor: string; count: number; everyDays: number } | null;
  /** Against the prior period; null when that period has no spending on record. */
  comparison: { prevLabel: string; prevExpenses: number; delta: number; movers: Mover[] } | null;
  portfolio: RecapPortfolio | null;
  netWorth: RecapNetWorth | null;
  budgets: { under: number; total: number } | null;
  splits: { count: number; owedBack: number } | null;
  persona: Persona;
};

/** Monthly-equivalent multiplier for a Plaid recurring-stream frequency. */
const MONTHLY_FACTOR: Record<string, number> = {
  WEEKLY: 52 / 12,
  BIWEEKLY: 26 / 12,
  SEMI_MONTHLY: 2,
  MONTHLY: 1,
  ANNUALLY: 1 / 12,
};

function firstTransactionDate(): string | null {
  return db.get<{ d: string | null }>(sql`SELECT MIN(date) AS d FROM transactions`)?.d ?? null;
}

function splitsInWindow(from: string, to: string): RecapData["splits"] {
  const row = db.get<{ n: number; owed: number }>(
    sql`SELECT COUNT(DISTINCT se.id) AS n, COALESCE(SUM(es.amount), 0) AS owed
        FROM shared_expenses se
        JOIN transactions t ON t.id = se.transaction_id
        LEFT JOIN expense_shares es ON es.shared_expense_id = se.id
        WHERE t.date >= ${from} AND t.date <= ${to}`,
  );
  const count = Number(row?.n ?? 0);
  return count > 0 ? { count, owedBack: Number(row?.owed ?? 0) } : null;
}

/** Months the window covers start to finish, scored against the current budgets. */
function budgetsInWindow(w: RecapWindow): RecapData["budgets"] {
  // Budgets as they stand today; the same definition the Budgets page totals.
  const budgeted = db.all<{ categoryId: string; amount: number }>(
    sql`SELECT b.category_id AS categoryId, b.amount AS amount
        FROM budgets b
        JOIN categories cat ON cat.id = b.category_id
        WHERE cat.archived = 0 AND cat."group" = 'spending'`,
  );
  const totalBudget = budgeted.reduce((sum, b) => sum + Number(b.amount), 0);
  if (totalBudget <= 0) return null;
  const ids = new Set(budgeted.map((b) => b.categoryId));

  let under = 0;
  let total = 0;
  for (const month of monthsBetween(w.from, w.to)) {
    const b = monthBounds(month);
    if (b.start < w.from || b.end > w.to) continue; // partial month — not a fair score
    const spent = getCategorySpendForPeriod(b.start, b.end)
      .filter((c) => c.categoryId != null && ids.has(c.categoryId) && c.total > 0)
      .reduce((sum, c) => sum + c.total, 0);
    total++;
    if (spent <= totalBudget) under++;
  }
  return total > 0 ? { under, total } : null;
}

function recurringOutflows(): RecapData["recurring"] {
  let count = 0;
  let monthly = 0;
  const top: { name: string; monthly: number }[] = [];
  for (const r of getRecurringStreams()) {
    // A card payment is a settlement of spending already counted, not a bill.
    // `cardEstimate` is set by the
    // card-statement matcher where it exists; read loosely so this file doesn't
    // depend on that work having landed.
    if (r.direction !== "outflow" || (r as { cardEstimate?: unknown }).cardEstimate) continue;
    // Standing transfers to savings or a brokerage are money moved, not spent.
    if (r.category?.startsWith("TRANSFER")) continue;
    const factor = MONTHLY_FACTOR[r.frequency ?? ""];
    if (factor == null || r.averageAmount == null) continue;
    count++;
    const perMonth = Math.abs(r.averageAmount) * factor;
    monthly += perMonth;
    top.push({ name: r.userLabel?.trim() || cleanTransactionName(r.description ?? "", r.merchantName).trim() || "Recurring bill", monthly: perMonth });
  }
  top.sort((a, b) => b.monthly - a.monthly);
  return count > 0 ? { count, monthly, top: top.slice(0, 6) } : null;
}

async function portfolioInWindow(w: RecapWindow): Promise<RecapPortfolio | null> {
  const transactions = getInvestmentTransactions();
  const holdings = [
    ...getHoldings().map((h) => ({ ticker: h.ticker, quantity: h.quantity })),
    ...getManualHoldings()
      .filter((m) => m.symbol)
      .map((m) => ({ ticker: m.symbol, quantity: m.quantity })),
    ...getImportedHoldings().map((h) => ({ ticker: h.ticker, quantity: h.quantity })),
  ];
  // Option (OCC) tickers have no price history; they ride outside the curve,
  // exactly as on the Investments page this mirrors.
  const symbols = [
    ...new Set(
      holdings
        .map((h) => h.ticker?.toUpperCase())
        .filter((t): t is string => Boolean(t) && !parseOccSymbol(t)),
    ),
  ];
  if (symbols.length === 0) return null;

  const histories = await getTickerHistories([...symbols, "SPY"]);
  const trades = transactions
    .filter((t) => t.quantity != null && t.quantity !== 0)
    .map((t) => ({ ticker: t.ticker, date: t.date, quantity: t.quantity }));
  const index = twrIndexSeries(buildReconstructedSeriesWithFlows(holdings, trades, histories));
  const change = changeBetween(index, w.from, w.to);
  if (!change || change.pct == null) return null;

  const spy = changeBetween(toValueSeries(histories.SPY), change.from, change.to);

  // Price change of what's held now — a statement about the holding, not about
  // when it was bought. Skips anything whose history starts well inside the window.
  let best: RecapPortfolio["best"] = null;
  let worst: RecapPortfolio["worst"] = null;
  const ranked: RecapPortfolio["holdings"] = [];
  for (const sym of symbols) {
    const c = changeBetween(toValueSeries(histories[sym]), change.from, change.to);
    if (!c || c.pct == null || daysInclusive(change.from, c.from) > 8) continue;
    const ticker = sym.replace(/-USD$/, "");
    ranked.push({ ticker, pct: c.pct });
    if (!best || c.pct > best.pct) best = { ticker, pct: c.pct };
    if (!worst || c.pct < worst.pct) worst = { ticker, pct: c.pct };
  }
  if (best && worst && best.ticker === worst.ticker) worst = null;

  ranked.sort((a, b) => b.pct - a.pct);

  // Both lines rebased to 0% at the start date, the benchmark forward-filled
  // onto the portfolio's own dates.
  const spySeries = toValueSeries(histories.SPY);
  const spyBase = valueAt(spySeries, change.from) ?? spySeries.find((p) => p.date >= change.from)?.value ?? null;
  const series = thin(
    index.filter((p) => p.date >= change.from && p.date <= change.to),
    90,
  ).map((p) => {
    const spyAt = valueAt(spySeries, p.date);
    return {
      date: p.date,
      you: (p.value / change.start - 1) * 100,
      spy: spyBase && spyAt != null ? (spyAt / spyBase - 1) * 100 : null,
    };
  });

  const inWindow = (d: string) => d >= w.from && d <= w.to;
  const dividendRows = getDividendTransactions().filter((t) => inWindow(t.date));
  const closedOptions = getRealizedGains().lots.filter(
    (l) => inWindow(l.closeDate) && parseOccSymbol(l.ticker),
  );
  const windowTxns = transactions.filter((t) => inWindow(t.date));

  return {
    pct: change.pct,
    from: change.from,
    to: change.to,
    spyPct: spy?.pct ?? null,
    best,
    worst,
    dividends: {
      total: dividendRows.reduce((s, t) => s + Math.abs(t.amount ?? 0), 0),
      count: dividendRows.length,
    },
    options:
      closedOptions.length > 0
        ? { closed: closedOptions.length, wins: closedOptions.filter((l) => l.gain > 0).length }
        : null,
    trades: {
      buys: windowTxns.filter((t) => t.type === "buy").length,
      sells: windowTxns.filter((t) => t.type === "sell").length,
    },
    series,
    holdings: ranked,
  };
}

function netWorthInWindow(w: RecapWindow): RecapNetWorth | null {
  const series = getNetWorthSeries().map((p) => ({ date: p.date, value: p.netWorth }));
  const change = changeBetween(series, w.from, w.to);
  if (!change) return null;
  const inside = [
    { date: change.from, value: change.start },
    ...series.filter((p) => p.date > change.from && p.date <= change.to),
  ];
  const high = inside.reduce((a, b) => (b.value > a.value ? b : a));
  const low = inside.reduce((a, b) => (b.value < a.value ? b : a));
  return { ...change, series: thin(inside, 120), milestone: crossedMilestone(inside), high, low };
}

/**
 * Assemble the recap for `rawKey` ("2026", "2026-Q4"); anything unparseable
 * falls back to the current year. Async only because the portfolio section
 * reads cached price history.
 */
export async function buildRecapData(rawKey?: string | null): Promise<RecapData> {
  const today = format(new Date(), "yyyy-MM-dd");
  const period = parseRecapKey(rawKey) ?? parseRecapKey(defaultRecapKey(today))!;
  const firstDate = firstTransactionDate();
  const w = clampWindow(period, firstDate, today);

  const base = {
    period: {
      key: period.key,
      kind: period.kind,
      label: period.label,
      year: period.year,
      quarter: period.quarter,
      prevLabel: period.prevLabel,
    },
    periods: listRecapPeriods(firstDate, today).map((p) => ({ key: p.key, kind: p.kind, label: p.label })),
    accountsCount: getAccounts().filter((a) => !a.excluded).length,
  };

  if (!w) {
    return {
      ...base,
      window: null,
      empty: true,
      totals: { income: 0, expenses: 0, net: 0, txCount: 0, perDay: 0, savingsRate: null },
      months: [],
      biggestMonth: null,
      lightestMonth: null,
      cashflow: [],
      biggestDay: null,
      biggestPurchases: [],
      categories: [],
      categoriesDetail: [],
      recurring: null,
      merchants: [],
      merchantsDetail: [],
      mostVisited: null,
      comparison: null,
      portfolio: null,
      netWorth: null,
      budgets: null,
      splits: null,
      persona: pickPersona({ savingsRate: null, beatBenchmarkBy: null, optionsClosed: 0, buys: 0 }),
    };
  }

  const t = getPeriodTotals(w.from, w.to);
  const savingsRate = t.income > 0 ? t.net / t.income : null;

  // Per-month totals come from the same split-aware query as the headline, so
  // the bars always add up to the number printed above them.
  const cashflow = monthsBetween(period.start, w.to).map((month) => {
    const b = monthBounds(month);
    if (b.end < w.from) return { month, spent: 0, income: 0 };
    const m = getPeriodTotals(b.start < w.from ? w.from : b.start, b.end > w.to ? w.to : b.end);
    return { month, spent: m.expenses, income: m.income };
  });
  const months: MonthSpend[] = cashflow.map(({ month, spent }) => ({ month, spent }));
  const { biggest, lightest } = monthExtremes(months);

  const rawCategories = getCategorySpendForPeriod(w.from, w.to);
  const keyed = (rows: typeof rawCategories) =>
    rows.map((c) => ({ key: c.categoryId ?? c.category, name: c.category, total: c.total }));

  // Every payee in the window, not a top-N: rows only merge correctly when the
  // small one-off descriptors are present to be folded into their payee.
  const merchantsAll = mergeVendors(
    getTopMerchantsForPeriod(w.from, w.to, 100_000).map((m) => ({ ...m, vendor: payee(m.vendor) })),
  );
  const loyal = merchantsAll.reduce<TopMerchant | null>((a, b) => (!a || b.count > a.count ? b : a), null);

  // Compare like with like: when this period is still running (or the ledger
  // starts partway in), measure the same number of days of the prior period.
  const prevTotals = getPeriodTotals(period.prevStart, period.prevEnd);
  let comparison: RecapData["comparison"] = null;
  let prevByKey: Map<string, number> | null = null;
  if (prevTotals.expenses > 0 && !w.startsLate && firstDate != null && firstDate <= period.prevStart) {
    const prevEnd = w.inProgress ? addDays(period.prevStart, w.days - 1) : period.prevEnd;
    const cappedEnd = prevEnd > period.prevEnd ? period.prevEnd : prevEnd;
    const prevSame = getPeriodTotals(period.prevStart, cappedEnd);
    const prevCategories = keyed(getCategorySpendForPeriod(period.prevStart, cappedEnd));
    prevByKey = new Map(prevCategories.map((c) => [c.key, c.total]));
    comparison = {
      prevLabel: period.prevLabel,
      prevExpenses: prevSame.expenses,
      delta: t.expenses - prevSame.expenses,
      movers: movers(keyed(rawCategories), prevCategories, 8),
    };
  }

  const spendTotal = rawCategories.reduce((s, c) => s + Math.max(c.total, 0), 0);
  const categoriesDetail = rawCategories
    .filter((c) => c.total > 0)
    .slice(0, 10)
    .map((c) => ({
      name: c.category,
      total: c.total,
      pct: spendTotal > 0 ? (c.total / spendTotal) * 100 : 0,
      prev: prevByKey ? (prevByKey.get(c.categoryId ?? c.category) ?? 0) : null,
    }));
  const biggestDay = getDailySpendRange(w.from, w.to).reduce<{ date: string; spent: number } | null>(
    (a, b) => (!a || b.spent > a.spent ? b : a),
    null,
  );

  let portfolio: RecapPortfolio | null = null;
  try {
    portfolio = await portfolioInWindow(w);
  } catch {
    portfolio = null; // price history unavailable — drop the card, keep the recap
  }

  return {
    ...base,
    window: w,
    empty: t.txCount === 0 && t.income === 0,
    totals: { ...t, perDay: t.expenses / w.days, savingsRate },
    months,
    biggestMonth: biggest,
    lightestMonth: lightest,
    cashflow,
    biggestDay,
    biggestPurchases: getBiggestPurchases(w.from, w.to, 8),
    categoriesDetail,
    merchantsDetail: merchantsAll.slice(0, 10),
    categories: shareRows(rawCategories.map((c) => ({ name: c.category, total: c.total }))),
    recurring: recurringOutflows(),
    merchants: merchantsAll.slice(0, 5),
    mostVisited:
      loyal && loyal.count >= 6 ? { vendor: loyal.vendor, count: loyal.count, everyDays: w.days / loyal.count } : null,
    comparison,
    portfolio,
    netWorth: netWorthInWindow(w),
    budgets: budgetsInWindow(w),
    splits: splitsInWindow(w.from, w.to),
    persona: pickPersona({
      savingsRate,
      beatBenchmarkBy: portfolio && portfolio.spyPct != null ? portfolio.pct - portfolio.spyPct : null,
      optionsClosed: portfolio?.options?.closed ?? 0,
      buys: portfolio?.trades.buys ?? 0,
    }),
  };
}

/**
 * Who a row was paid to. A Zelle display name carries its memo ("Zelle → Sam ·
 * Rent"), which splits one person into a row per reason; the recap ranks people.
 */
function payee(vendor: string): string {
  return /^Zelle\b/.test(vendor) ? vendor.replace(/ · .*$/, "") : vendor;
}

function addDays(date: string, days: number): string {
  const d = new Date(`${date}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + days);
  return d.toISOString().slice(0, 10);
}
