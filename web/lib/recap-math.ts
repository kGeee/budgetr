/**
 * Recap arithmetic — the pure half of the year / quarter "in review" story.
 *
 * Everything here is free of I/O so it can be unit-tested: resolving a period
 * key to date bounds, clamping that to the data the ledger actually holds,
 * measuring a return off an index series, and picking the handful of
 * superlatives the cards print. lib/recap.ts feeds it from the query layer.
 */

export type RecapKind = "year" | "quarter";

export type RecapPeriod = {
  /** URL key: "2026" for a year, "2026-Q4" for a quarter. */
  key: string;
  kind: RecapKind;
  year: number;
  /** 1–4 for a quarter, null for a year. */
  quarter: number | null;
  /** "2026" or "Q4 2026". */
  label: string;
  /** Inclusive calendar bounds, YYYY-MM-DD. */
  start: string;
  end: string;
  /** The equal-length period immediately before, for comparisons. */
  prevKey: string;
  prevLabel: string;
  prevStart: string;
  prevEnd: string;
};

const pad = (n: number) => String(n).padStart(2, "0");

/** Last day of a 1-based month. */
function monthEnd(year: number, month: number): string {
  const d = new Date(Date.UTC(year, month, 0));
  return `${year}-${pad(month)}-${pad(d.getUTCDate())}`;
}

function quarterBounds(year: number, quarter: number) {
  const first = (quarter - 1) * 3 + 1;
  return { start: `${year}-${pad(first)}-01`, end: monthEnd(year, first + 2) };
}

/** Parse "2026" or "2026-Q4" (case-insensitive). Null for anything else. */
export function parseRecapKey(raw: string | null | undefined): RecapPeriod | null {
  if (!raw) return null;
  const m = /^(\d{4})(?:-[Qq]([1-4]))?$/.exec(raw.trim());
  if (!m) return null;
  const year = Number(m[1]);
  if (year < 1970 || year > 2200) return null;

  if (!m[2]) {
    return {
      key: String(year),
      kind: "year",
      year,
      quarter: null,
      label: String(year),
      start: `${year}-01-01`,
      end: `${year}-12-31`,
      prevKey: String(year - 1),
      prevLabel: String(year - 1),
      prevStart: `${year - 1}-01-01`,
      prevEnd: `${year - 1}-12-31`,
    };
  }

  const quarter = Number(m[2]);
  const prevYear = quarter === 1 ? year - 1 : year;
  const prevQuarter = quarter === 1 ? 4 : quarter - 1;
  const cur = quarterBounds(year, quarter);
  const prev = quarterBounds(prevYear, prevQuarter);
  return {
    key: `${year}-Q${quarter}`,
    kind: "quarter",
    year,
    quarter,
    label: `Q${quarter} ${year}`,
    start: cur.start,
    end: cur.end,
    prevKey: `${prevYear}-Q${prevQuarter}`,
    // Same-year comparisons read better without repeating the year.
    prevLabel: prevYear === year ? `Q${prevQuarter}` : `Q${prevQuarter} ${prevYear}`,
    prevStart: prev.start,
    prevEnd: prev.end,
  };
}

/** The recap a bare /recap opens on: the calendar year `today` falls in. */
export function defaultRecapKey(today: string): string {
  return today.slice(0, 4);
}

/**
 * Every year and quarter that overlaps the ledger, newest first, with each
 * year listed ahead of its own quarters. `firstDate` is the earliest recorded
 * transaction; with none there is nothing to recap.
 */
export function listRecapPeriods(firstDate: string | null, today: string): RecapPeriod[] {
  if (!firstDate || firstDate > today) return [];
  const out: RecapPeriod[] = [];
  const firstYear = Number(firstDate.slice(0, 4));
  const lastYear = Number(today.slice(0, 4));
  for (let year = lastYear; year >= firstYear; year--) {
    out.push(parseRecapKey(String(year))!);
    for (let q = 4; q >= 1; q--) {
      const p = parseRecapKey(`${year}-Q${q}`)!;
      if (p.end >= firstDate && p.start <= today) out.push(p);
    }
  }
  return out;
}

export type RecapWindow = {
  /** The part of the period the ledger covers, inclusive. */
  from: string;
  to: string;
  days: number;
  /** The period started before the ledger did. */
  startsLate: boolean;
  /** The period has not finished yet. */
  inProgress: boolean;
};

const DAY_MS = 86_400_000;
const toUtc = (d: string) => Date.parse(`${d}T00:00:00Z`);

/** Whole days from `a` to `b`, inclusive of both. */
export function daysInclusive(a: string, b: string): number {
  return Math.round((toUtc(b) - toUtc(a)) / DAY_MS) + 1;
}

/**
 * Clamp a period to what can honestly be reported: not before the first
 * transaction, not after today. Null when the two don't overlap.
 */
export function clampWindow(
  period: Pick<RecapPeriod, "start" | "end">,
  firstDate: string | null,
  today: string,
): RecapWindow | null {
  if (!firstDate) return null;
  const from = firstDate > period.start ? firstDate : period.start;
  const to = today < period.end ? today : period.end;
  if (from > to) return null;
  return {
    from,
    to,
    days: daysInclusive(from, to),
    startsLate: firstDate > period.start,
    inProgress: today < period.end,
  };
}

/** The 'YYYY-MM' months a window touches, oldest first. */
export function monthsBetween(from: string, to: string): string[] {
  const out: string[] = [];
  let y = Number(from.slice(0, 4));
  let m = Number(from.slice(5, 7));
  const last = to.slice(0, 7);
  for (;;) {
    const key = `${y}-${pad(m)}`;
    if (key > last) break;
    out.push(key);
    if (++m > 12) {
      m = 1;
      y++;
    }
  }
  return out;
}

/** Inclusive date bounds of a 'YYYY-MM' month. */
export function monthBounds(month: string): { start: string; end: string } {
  const y = Number(month.slice(0, 4));
  const m = Number(month.slice(5, 7));
  return { start: `${month}-01`, end: monthEnd(y, m) };
}

export type DatedValue = { date: string; value: number };

/** Last value on or before `date` in a date-sorted series, else null. */
export function valueAt(sorted: DatedValue[], date: string): number | null {
  let v: number | null = null;
  for (const p of sorted) {
    if (p.date <= date) v = p.value;
    else break;
  }
  return v;
}

export type SeriesChange = {
  /** Where the measurement actually starts — later than asked if the series is. */
  from: string;
  to: string;
  start: number;
  end: number;
  delta: number;
  /** Percent change, or null when the starting value is not positive. */
  pct: number | null;
};

/**
 * Change in a series across [from, to]. The start is the last point on or
 * before `from`; a series that begins partway through is measured from its
 * first point inside the window instead, and says so via `from`. Null without
 * two distinct points to compare.
 */
export function changeBetween(series: DatedValue[], from: string, to: string): SeriesChange | null {
  const sorted = [...series].sort((a, b) => a.date.localeCompare(b.date));
  const inRange = sorted.filter((p) => p.date <= to);
  if (inRange.length === 0) return null;
  const last = inRange[inRange.length - 1];

  let startDate = from;
  let start = valueAt(sorted, from);
  if (start == null) {
    const first = inRange.find((p) => p.date >= from);
    if (!first) return null;
    startDate = first.date;
    start = first.value;
  }
  if (last.date <= startDate) return null;

  const delta = last.value - start;
  return {
    from: startDate,
    to: last.date,
    start,
    end: last.value,
    delta,
    pct: start > 0 ? (delta / start) * 100 : null,
  };
}

/** Evenly thin a series to at most `max` points, always keeping both ends. */
export function thin<T>(series: T[], max: number): T[] {
  if (series.length <= max || max < 2) return series;
  const out: T[] = [];
  const step = (series.length - 1) / (max - 1);
  for (let i = 0; i < max; i++) out.push(series[Math.round(i * step)]);
  return out;
}

/**
 * The largest round figure a rising series crossed, and the first date it sat
 * at or above it. The step scales with the size of the number so the milestone
 * is one worth printing. Null when nothing round was crossed.
 */
export function crossedMilestone(series: DatedValue[]): { amount: number; date: string } | null {
  if (series.length < 2) return null;
  const start = series[0].value;
  const end = series[series.length - 1].value;
  if (end <= 0 || end <= start) return null;
  const step =
    end >= 1_000_000 ? 250_000 : end >= 200_000 ? 50_000 : end >= 50_000 ? 25_000 : end >= 10_000 ? 5_000 : 1_000;
  const amount = Math.floor(end / step) * step;
  if (amount <= 0 || start >= amount) return null;
  const hit = series.find((p) => p.value >= amount);
  return hit ? { amount, date: hit.date } : null;
}

export type ShareRow = { name: string; total: number; pct: number };

/**
 * Top categories by spend with their share of the total; anything past `max`
 * rows folds into one "Everything else" line so the list always sums to 100%.
 */
export function shareRows(rows: { name: string; total: number }[], max = 6): ShareRow[] {
  const positive = rows.filter((r) => r.total > 0).sort((a, b) => b.total - a.total);
  const sum = positive.reduce((s, r) => s + r.total, 0);
  if (sum <= 0) return [];
  const head = positive.slice(0, max);
  const rest = positive.slice(max).reduce((s, r) => s + r.total, 0);
  const all = rest > 0 ? [...head, { name: "Everything else", total: rest }] : head;
  return all.map((r) => ({ name: r.name, total: r.total, pct: (r.total / sum) * 100 }));
}

export type MonthSpend = { month: string; spent: number };

/** Highest and lowest month among those with any spend. Lowest is null when it would repeat highest. */
export function monthExtremes(months: MonthSpend[]): { biggest: MonthSpend | null; lightest: MonthSpend | null } {
  const active = months.filter((m) => m.spent > 0);
  if (active.length === 0) return { biggest: null, lightest: null };
  const biggest = active.reduce((a, b) => (b.spent > a.spent ? b : a));
  const lightest = active.reduce((a, b) => (b.spent < a.spent ? b : a));
  return { biggest, lightest: lightest.month === biggest.month ? null : lightest };
}

export type Mover = { name: string; current: number; prev: number; delta: number };

/** Biggest category swings against the prior period, either direction. */
export function movers(
  current: { key: string; name: string; total: number }[],
  prev: { key: string; name: string; total: number }[],
  limit = 5,
): Mover[] {
  const prevByKey = new Map(prev.map((c) => [c.key, c]));
  const seen = new Set<string>();
  const out: Mover[] = [];
  for (const c of current) {
    seen.add(c.key);
    const before = prevByKey.get(c.key)?.total ?? 0;
    out.push({ name: c.name, current: c.total, prev: before, delta: c.total - before });
  }
  for (const p of prev) {
    if (!seen.has(p.key)) out.push({ name: p.name, current: 0, prev: p.total, delta: -p.total });
  }
  return out
    .filter((m) => Math.abs(m.delta) >= 0.5)
    .sort((a, b) => Math.abs(b.delta) - Math.abs(a.delta))
    .slice(0, limit);
}

export type PersonaInput = {
  /** (income − spending) / income, or null with no income recorded. */
  savingsRate: number | null;
  /** Portfolio return minus the S&P 500's, in points. */
  beatBenchmarkBy: number | null;
  /** Option positions closed in the period. */
  optionsClosed: number;
  /** Share purchases in the period. */
  buys: number;
};

export type Persona = { title: string; reason: string };

/** One label for the period, picked from what stood out most. First match wins. */
export function pickPersona(p: PersonaInput): Persona {
  if (p.optionsClosed >= 20) {
    return { title: "Desk Trader", reason: `${p.optionsClosed} option positions opened and closed.` };
  }
  if (p.beatBenchmarkBy != null && p.beatBenchmarkBy >= 3) {
    return {
      title: "Index Beater",
      reason: `Your portfolio finished ${p.beatBenchmarkBy.toFixed(1)} points ahead of the S&P 500.`,
    };
  }
  if (p.savingsRate != null && p.savingsRate >= 0.3 && p.buys > 0) {
    return {
      title: "Steady Compounder",
      reason: `You kept ${Math.round(p.savingsRate * 100)}% of what came in and kept buying.`,
    };
  }
  if (p.savingsRate != null && p.savingsRate >= 0.15) {
    return { title: "Quiet Saver", reason: `You kept ${Math.round(p.savingsRate * 100)}% of what came in.` };
  }
  if (p.savingsRate != null && p.savingsRate < 0) {
    return { title: "Experience Collector", reason: "More went out than came in. Hopefully it was worth it." };
  }
  return { title: "Even Keel", reason: "Money in and money out stayed close to level." };
}

export type VendorTotal = { vendor: string; total: number; count: number };

/**
 * Fold rows that share a display name into one. The ledger groups on the raw
 * descriptor, so a payee whose descriptor carries a per-payment reference
 * ("Zelle … Conf# 123") arrives as many one-off rows that all clean to the same
 * name; merged, it ranks as the single payee it is. Sorted by total, highest first.
 */
export function mergeVendors(rows: VendorTotal[]): VendorTotal[] {
  const byName = new Map<string, VendorTotal>();
  for (const r of rows) {
    const key = r.vendor.trim().toLowerCase();
    const seen = byName.get(key);
    if (seen) {
      seen.total += r.total;
      seen.count += r.count;
    } else {
      byName.set(key, { ...r });
    }
  }
  return [...byName.values()].sort((a, b) => b.total - a.total);
}
