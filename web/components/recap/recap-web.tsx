"use client";

import Link from "next/link";
import { useCallback, useState, type CSSProperties, type ReactNode } from "react";
import { format, parseISO } from "date-fns";
import type { RecapData } from "@/lib/recap";
import {
  CORAL,
  DISPLAY,
  GROUNDS,
  JADE,
  MONO,
  SEGMENTS,
  day,
  monthName,
  plural,
  signedPct,
  signedUsd,
  usd,
  type Ground,
} from "./recap-story";

/**
 * The recap as a page rather than a deck: the same poster-coloured sections as
 * the story cards, laid out wide, each carrying the detail a phone card has no
 * room for — money in against money out by month, the full category and payee
 * tables, the return curve against the index, the net-worth range.
 *
 * Shown from the `md` breakpoint up; phones get <RecapStory>. Like the cards,
 * a section whose data came back null is simply left out.
 */

const HEADLINE: CSSProperties = { ...DISPLAY, fontWeight: 900, lineHeight: 0.92, margin: 0 };
const GOOD = "#16794f";
const BAD = "#a8402f";

function Band({ ground, children, className = "" }: { ground: keyof typeof GROUNDS; children: ReactNode; className?: string }) {
  const g: Ground = GROUNDS[ground];
  return (
    <section className={`relative overflow-hidden rounded-[28px] p-7 md:p-10 ${className}`} style={{ background: g.bg, color: g.fg }}>
      {children}
    </section>
  );
}

function Eyebrow({ color, children }: { color: string; children: ReactNode }) {
  return <div style={{ ...MONO, fontSize: 12, letterSpacing: "0.14em", textTransform: "uppercase", color }}>{children}</div>;
}

function Fact({ label, value, sub, sublabel, valueColor }: { label: string; value: string; sub: string; sublabel?: string; valueColor?: string }) {
  return (
    <div className="min-w-0">
      <div style={{ fontSize: 13, color: sub }}>{label}</div>
      <div className="truncate" style={{ ...DISPLAY, fontWeight: 600, fontSize: 26, marginTop: 2, color: valueColor }}>{value}</div>
      {sublabel && <div style={{ ...MONO, fontSize: 12, color: sub, marginTop: 2 }}>{sublabel}</div>}
    </div>
  );
}

/** Polyline(s) on a stretch-to-fit canvas. Values share one y-scale; strokes don't distort. */
function Lines({ lines, height, fill, zero }: {
  lines: { values: (number | null)[]; color: string; width: number; dash?: string }[];
  height: number;
  fill?: string;
  zero?: string;
}) {
  const all = lines.flatMap((l) => l.values.filter((v): v is number => v != null));
  const lo = Math.min(...all, zero ? 0 : Infinity);
  const hi = Math.max(...all, zero ? 0 : -Infinity);
  const range = hi - lo || 1;
  const y = (v: number) => 8 + (1 - (v - lo) / range) * (height - 16);
  const path = (values: (number | null)[]) =>
    values
      .map((v, i) => (v == null ? null : `${((i / Math.max(values.length - 1, 1)) * 100).toFixed(2)},${y(v).toFixed(1)}`))
      .filter(Boolean)
      .join(" ");
  return (
    <svg aria-hidden viewBox={`0 0 100 ${height}`} preserveAspectRatio="none" width="100%" height={height} style={{ display: "block", overflow: "visible" }}>
      {fill && <polygon points={`${path(lines[0].values)} 100,${height} 0,${height}`} fill={fill} />}
      {zero && <line x1={0} x2={100} y1={y(0)} y2={y(0)} stroke={zero} strokeWidth={1} strokeDasharray="3 5" vectorEffect="non-scaling-stroke" />}
      {lines.map((l, i) => (
        <polyline key={i} points={path(l.values)} fill="none" stroke={l.color} strokeWidth={l.width} strokeDasharray={l.dash} strokeLinejoin="round" strokeLinecap="round" vectorEffect="non-scaling-stroke" />
      ))}
    </svg>
  );
}

function coverage(d: RecapData): string {
  const w = d.window!;
  const range = `${day(w.from)} to ${format(parseISO(w.to), "MMM d, yyyy")}`;
  return w.inProgress ? `Covers ${range}, so far.` : `Covers ${range}.`;
}

function receiptRows(d: RecapData): { rows: [string, string, boolean?][]; total: [string, string] } {
  const rows: [string, string, boolean?][] = [
    ["SPENT", usd(d.totals.expenses)],
    ["EARNED", usd(d.totals.income)],
  ];
  if (d.totals.savingsRate != null) rows.push(["INCOME KEPT", `${Math.round(d.totals.savingsRate * 100)}%`]);
  if (d.portfolio) {
    rows.push(["PORTFOLIO", signedPct(d.portfolio.pct), d.portfolio.pct >= 0]);
    if (d.portfolio.spyPct != null) {
      const edge = d.portfolio.pct - d.portfolio.spyPct;
      rows.push(["VS S&P 500", `${edge >= 0 ? "+" : "−"}${Math.abs(edge).toFixed(1)} PTS`, edge >= 0]);
    }
    rows.push(["DIVIDENDS", usd(d.portfolio.dividends.total)]);
  }
  if (d.categories[0]) rows.push(["TOP CATEGORY", d.categories[0].name.toUpperCase()]);
  if (d.merchants[0]) rows.push(["TOP PAYEE", d.merchants[0].vendor.toUpperCase()]);
  if (d.biggestPurchases[0]) rows.push(["BIGGEST PURCHASE", usd(d.biggestPurchases[0].amount)]);
  if (d.recurring) rows.push(["RECURRING / MO", usd(d.recurring.monthly)]);
  if (d.budgets) rows.push(["MONTHS UNDER BUDGET", `${d.budgets.under} OF ${d.budgets.total}`]);
  if (d.splits) rows.push(["BILLS SPLIT", String(d.splits.count)]);
  return { rows, total: d.netWorth ? ["NET WORTH", signedUsd(d.netWorth.delta)] : ["NET", signedUsd(d.totals.net)] };
}

export function RecapWeb({ data: d }: { data: RecapData }) {
  const [copied, setCopied] = useState(false);
  const receipt = d.window && !d.empty ? receiptRows(d) : null;

  const share = useCallback(async () => {
    if (!receipt) return;
    const text = [
      `budgetr · ${d.period.label} in review`,
      `The ${d.persona.title}`,
      "",
      ...[...receipt.rows, receipt.total].map(([k, v]) => `${k}: ${v}`),
    ].join("\n");
    try {
      await navigator.clipboard.writeText(text);
      setCopied(true);
      setTimeout(() => setCopied(false), 2000);
    } catch {
      // Clipboard refused — nothing to report.
    }
  }, [d, receipt]);

  if (!d.window || d.empty || !receipt) {
    return (
      <div className="rounded-[var(--radius)] border border-line bg-panel px-6 py-16 text-center">
        <p className="font-display text-2xl">Nothing recorded for {d.period.label} yet.</p>
        <p className="mt-2 text-sm text-[var(--muted)]">Pick another period above, or check back once transactions land.</p>
      </div>
    );
  }

  const w = d.window;
  const isYear = d.period.kind === "year";
  const ink = GROUNDS.ink;
  const pf = d.portfolio;
  const nw = d.netWorth;
  const cmp = d.comparison;

  // ── Spending ───────────────────────────────────────────────────────────────
  const flowMonths = isYear
    ? Array.from({ length: 12 }, (_, i) => {
        const key = `${d.period.year}-${String(i + 1).padStart(2, "0")}`;
        return d.cashflow.find((m) => m.month === key) ?? { month: key, spent: 0, income: 0 };
      })
    : d.cashflow;
  const flowMax = Math.max(...flowMonths.flatMap((m) => [m.spent, m.income]), 1);
  const topCategory = d.categoriesDetail[0]?.total ?? 1;

  // ── Second-row blocks: whichever of these the data supports ───────────────
  const blocks: ReactNode[] = [];

  if (cmp && cmp.movers.length > 0) {
    const max = Math.max(...cmp.movers.map((m) => Math.abs(m.delta)), 1);
    blocks.push(
      <Band key="movers" ground="ink" className="border border-[#2b3531]">
        <Eyebrow color={ink.accent}>{`${d.period.label} against ${cmp.prevLabel}`}</Eyebrow>
        <h2 style={{ ...HEADLINE, fontSize: "clamp(36px, 4vw, 52px)", marginTop: 10, letterSpacing: -1.5 }}>
          You spent <span style={{ color: cmp.delta <= 0 ? JADE : CORAL }}>{usd(Math.abs(cmp.delta))}</span> {cmp.delta <= 0 ? "less." : "more."}
        </h2>
        <p style={{ margin: "10px 0 0", fontSize: 14, color: ink.sub }}>
          {usd(cmp.prevExpenses)} then, {usd(d.totals.expenses)} now.
          {w.inProgress && ` Compared with the first ${w.days} days of ${cmp.prevLabel}.`}
        </p>
        <div style={{ ...MONO, display: "grid", gridTemplateColumns: "minmax(0,1.1fr) minmax(0,2fr) 84px", gap: 14, marginTop: 24, fontSize: 11, letterSpacing: "0.08em", textTransform: "uppercase", color: ink.sub }}>
          <span>Category</span>
          <span style={{ display: "flex", justifyContent: "space-between" }}>
            <span>Less</span>
            <span>More</span>
          </span>
          <span style={{ textAlign: "right" }}>Change</span>
        </div>
        <div className="mt-2 flex flex-col">
          {cmp.movers.map((m) => {
            const down = m.delta < 0;
            return (
              <div key={m.name} style={{ display: "grid", gridTemplateColumns: "minmax(0,1.1fr) minmax(0,2fr) 84px", gap: 14, alignItems: "center", height: 44, borderTop: `1px solid ${ink.line}` }}>
                <div className="min-w-0">
                  <div className="truncate" style={{ fontWeight: 600, fontSize: 15 }}>{m.name}</div>
                </div>
                <div aria-hidden style={{ position: "relative", height: 14 }}>
                  <div style={{ position: "absolute", left: "50%", top: -4, width: 1, height: 22, background: "#3a4742" }} />
                  <div
                    style={{
                      position: "absolute",
                      height: 14,
                      width: `${Math.max((Math.abs(m.delta) / max) * 50, 1)}%`,
                      ...(down ? { right: "50%", borderRadius: "4px 0 0 4px", background: JADE } : { left: "50%", borderRadius: "0 4px 4px 0", background: "#c2574a" }),
                    }}
                  />
                </div>
                <div style={{ ...MONO, textAlign: "right", fontSize: 14, color: down ? JADE : CORAL }}>{signedUsd(m.delta)}</div>
              </div>
            );
          })}
        </div>
      </Band>,
    );
  }

  if (d.biggestPurchases.length > 0) {
    const g = GROUNDS.paper;
    blocks.push(
      <Band key="purchases" ground="paper">
        <Eyebrow color={g.accent}>Biggest purchases</Eyebrow>
        <h2 style={{ ...HEADLINE, fontSize: "clamp(36px, 4vw, 52px)", marginTop: 10, letterSpacing: -1.5 }}>The big tickets.</h2>
        <div className="mt-5 flex flex-col">
          {d.biggestPurchases.map((b, i) => (
            <div key={b.id} style={{ display: "flex", alignItems: "center", gap: 14, height: 52, borderTop: i ? `1px solid ${g.line}` : undefined }}>
              <span style={{ ...MONO, width: 52, fontSize: 12, color: g.sub, flexShrink: 0 }}>{day(b.date)}</span>
              <span className="min-w-0 flex-1">
                <span className="block truncate" style={{ fontWeight: 600, fontSize: 15 }}>{b.vendor}</span>
                <span className="block truncate" style={{ fontSize: 12, color: g.sub }}>{b.categoryName}</span>
              </span>
              <span style={{ ...MONO, fontSize: 15 }}>{usd(b.amount)}</span>
            </div>
          ))}
        </div>
      </Band>,
    );
  }

  if (d.recurring || d.budgets || d.splits) {
    const g = GROUNDS.panel;
    blocks.push(
      <Band key="habits" ground="panel" className="border border-[#2b3531]">
        <Eyebrow color={g.accent}>Standing habits</Eyebrow>
        <h2 style={{ ...HEADLINE, fontSize: "clamp(36px, 4vw, 52px)", marginTop: 10, letterSpacing: -1.5 }}>
          {d.recurring ? `${usd(d.recurring.monthly)} a month, on repeat.` : "How you ran it."}
        </h2>
        <div className="mt-6 grid grid-cols-2 gap-x-6 gap-y-5 sm:grid-cols-3">
          {d.recurring && <Fact label="Recurring bills" value={String(d.recurring.count)} sublabel={`${usd(d.recurring.monthly * 12)} a year`} sub={g.sub} />}
          {d.budgets && <Fact label="Full months under budget" value={`${d.budgets.under} of ${d.budgets.total}`} sub={g.sub} />}
          {d.splits && <Fact label="Bills split" value={String(d.splits.count)} sublabel={`${usd(d.splits.owedBack)} owed back`} sub={g.sub} />}
        </div>
        {d.recurring && (
          <div className="mt-6 flex flex-col">
            {d.recurring.top.map((r, i) => (
              <div key={i} style={{ display: "flex", alignItems: "center", gap: 14, height: 40, borderTop: `1px solid ${g.line}` }}>
                <span className="min-w-0 flex-1 truncate" style={{ fontSize: 15 }}>{r.name}</span>
                <span style={{ ...MONO, fontSize: 14 }}>{usd(r.monthly)}</span>
                <span style={{ fontSize: 12, color: g.sub }}>/ mo</span>
              </div>
            ))}
          </div>
        )}
      </Band>,
    );
  }

  return (
    <div className="flex flex-col gap-6">
      {/* ── Hero ─────────────────────────────────────────────────────────── */}
      <Band ground="ink" className="border border-[#2b3531]">
        {[620, 430, 240].map((size, i) => (
          <div key={size} aria-hidden style={{ position: "absolute", left: `calc(46% - ${size / 2}px)`, top: 150 - size / 2, width: size, height: size, borderRadius: "50%", border: `1px solid ${i === 2 ? "#cbb07c" : "#5f5230"}` }} />
        ))}
        <div className="relative grid gap-10 xl:grid-cols-[1.05fr_1fr] xl:items-end">
          <div>
            <Eyebrow color={ink.accent}>{isYear ? "Year in review" : "Quarter in review"}</Eyebrow>
            <h2 style={{ ...HEADLINE, fontSize: "clamp(110px, 15vw, 220px)", lineHeight: 0.84, letterSpacing: "-0.03em", marginTop: 10 }}>
              {isYear ? d.period.year : `Q${d.period.quarter}`}
            </h2>
            <div style={{ ...DISPLAY, fontStyle: "italic", fontSize: "clamp(28px, 3vw, 42px)", lineHeight: 1.1, color: JADE, marginTop: 12 }}>
              {isYear ? "the year, by the ledger." : `${d.period.year}, ${monthName(w.from.slice(0, 7))} to ${monthName(w.to.slice(0, 7))}.`}
            </div>
            <p style={{ margin: "14px 0 0", fontSize: 14, color: ink.sub }}>
              {coverage(d)} {plural(d.totals.txCount, "purchase")} across {plural(d.accountsCount, "account")} in {plural(w.days, "day")}.
            </p>
          </div>
          <div className="grid grid-cols-2 gap-3">
            {(
              [
                ["Spent", usd(d.totals.expenses), `${usd(d.totals.perDay)} a day`, undefined],
                ["Earned", usd(d.totals.income), `${signedUsd(d.totals.net)} net`, undefined],
                ["Income kept", d.totals.savingsRate != null ? `${Math.round(d.totals.savingsRate * 100)}%` : "—", d.totals.savingsRate != null ? "of what came in" : "no income recorded", undefined],
                ["Net worth", nw ? signedUsd(nw.delta) : "—", nw ? `now ${usd(nw.end)}` : "not tracked yet", nw ? (nw.delta >= 0 ? JADE : CORAL) : undefined],
                ["Portfolio", pf ? signedPct(pf.pct) : "—", pf ? (pf.spyPct != null ? `S&P 500 ${signedPct(pf.spyPct)}` : "time-weighted") : "no holdings priced", pf ? (pf.pct >= 0 ? JADE : CORAL) : undefined],
                ["Money type", d.persona.title, "see the receipt below", undefined],
              ] as [string, string, string, string | undefined][]
            ).map(([label, value, sub, color]) => (
              <div key={label} className="min-w-0" style={{ padding: "16px 18px", borderRadius: 18, background: "#131a18", border: `1px solid ${ink.line}` }}>
                <div style={{ fontSize: 13, color: ink.sub }}>{label}</div>
                <div className="truncate" style={{ ...DISPLAY, fontWeight: 600, fontSize: value.length > 9 ? 22 : 30, lineHeight: "36px", letterSpacing: -0.5, marginTop: 4, color }}>{value}</div>
                <div className="truncate" style={{ ...MONO, fontSize: 12, color: ink.sub, marginTop: 4 }}>{sub}</div>
              </div>
            ))}
          </div>
        </div>
      </Band>

      {/* ── Spending ─────────────────────────────────────────────────────── */}
      <Band ground="jade">
        <div className="grid gap-10 xl:grid-cols-[0.85fr_1.4fr]">
          <div>
            <Eyebrow color={GROUNDS.jade.sub}>{`You spent this ${isYear ? "year" : "quarter"}`}</Eyebrow>
            <h2 style={{ ...HEADLINE, fontSize: "clamp(64px, 8vw, 116px)", letterSpacing: "-0.03em", marginTop: 8 }}>{usd(d.totals.expenses)}</h2>
            <p style={{ margin: "16px 0 0", fontSize: 18, lineHeight: 1.4, color: GROUNDS.jade.sub }}>
              Across {plural(d.totals.txCount, "purchase")}. About <strong style={{ color: GROUNDS.jade.fg }}>{usd(d.totals.perDay)} a day</strong>, or {usd(d.totals.perDay * 7)} a week.
              {d.totals.income > 0 && ` ${usd(d.totals.income)} came in over the same stretch.`}
            </p>
            <div className="mt-7 grid grid-cols-2 gap-x-6 gap-y-5">
              {d.biggestMonth && <Fact label="Biggest month" value={monthName(d.biggestMonth.month)} sublabel={usd(d.biggestMonth.spent)} sub={GROUNDS.jade.sub} />}
              {d.lightestMonth && <Fact label="Lightest month" value={monthName(d.lightestMonth.month)} sublabel={usd(d.lightestMonth.spent)} sub={GROUNDS.jade.sub} />}
              {d.biggestDay && <Fact label="Heaviest day" value={day(d.biggestDay.date)} sublabel={usd(d.biggestDay.spent)} sub={GROUNDS.jade.sub} />}
              {d.totals.txCount > 0 && <Fact label="Average purchase" value={usd(d.totals.expenses / d.totals.txCount)} sublabel={`${(d.totals.txCount / w.days).toFixed(1)} a day`} sub={GROUNDS.jade.sub} />}
            </div>
          </div>
          <div>
            <div style={{ display: "flex", gap: 18, fontSize: 13, color: GROUNDS.jade.sub }}>
              <span style={{ display: "inline-flex", alignItems: "center", gap: 6 }}>
                <span aria-hidden style={{ width: 12, height: 12, borderRadius: 3, background: "#06120c" }} /> Spent
              </span>
              <span style={{ display: "inline-flex", alignItems: "center", gap: 6 }}>
                <span aria-hidden style={{ width: 12, height: 12, borderRadius: 3, border: "2px solid #17694a", boxSizing: "border-box" }} /> Came in
              </span>
            </div>
            <div
              role="img"
              aria-label={`Money in and out by month: ${flowMonths.filter((m) => m.spent || m.income).map((m) => `${monthName(m.month, "MMM")} spent ${usd(m.spent)}, came in ${usd(m.income)}`).join("; ")}.`}
              style={{ display: "grid", gridTemplateColumns: `repeat(${flowMonths.length}, minmax(0, 1fr))`, gap: 10, alignItems: "end", height: 280, marginTop: 18 }}
            >
              {flowMonths.map((m) => (
                <div key={m.month} style={{ display: "flex", alignItems: "flex-end", gap: 3, height: "100%" }}>
                  <div style={{ flex: 1, height: `${Math.max((m.spent / flowMax) * 100, 0.8)}%`, borderRadius: "4px 4px 0 0", background: "#06120c" }} />
                  <div style={{ flex: 1, height: `${Math.max((m.income / flowMax) * 100, 0.8)}%`, borderRadius: "4px 4px 0 0", border: "2px solid #17694a", borderBottom: 0, boxSizing: "border-box" }} />
                </div>
              ))}
            </div>
            <div style={{ display: "grid", gridTemplateColumns: `repeat(${flowMonths.length}, minmax(0, 1fr))`, gap: 10, marginTop: 8, paddingTop: 8, borderTop: "1px solid #06120c", textAlign: "center" }}>
              {flowMonths.map((m) => (
                <div key={m.month} className="min-w-0">
                  <div style={{ ...MONO, fontSize: 11, color: GROUNDS.jade.sub }}>{monthName(m.month, "MMM")}</div>
                  <div className="truncate" style={{ ...MONO, fontSize: 11, marginTop: 2 }}>{m.spent > 0 ? `${Math.round(m.spent / 100) / 10}k` : "·"}</div>
                </div>
              ))}
            </div>
          </div>
        </div>
      </Band>

      {/* ── Categories + payees ──────────────────────────────────────────── */}
      <div className="grid gap-6 xl:grid-cols-2">
        {d.categoriesDetail.length > 0 && (
          <Band ground="paper">
            <Eyebrow color={GROUNDS.paper.accent}>Where it went</Eyebrow>
            <h2 style={{ ...HEADLINE, fontSize: "clamp(36px, 4vw, 52px)", lineHeight: 1, marginTop: 10, letterSpacing: -1.5 }}>{d.categoriesDetail[0].name} took the biggest bite.</h2>
            <div aria-hidden style={{ display: "flex", gap: 2, height: 44, marginTop: 24, borderRadius: 10, overflow: "hidden" }}>
              {d.categories.map((c, i) => (
                <div key={c.name} style={{ width: `${c.pct}%`, background: SEGMENTS[i % SEGMENTS.length] }} />
              ))}
            </div>
            <div className="mt-4 flex flex-col">
              {d.categoriesDetail.map((c, i) => {
                const delta = c.prev != null ? c.total - c.prev : null;
                return (
                  <div key={c.name} style={{ display: "flex", alignItems: "center", gap: 12, height: 46, borderTop: i ? `1px solid ${GROUNDS.paper.line}` : undefined }}>
                    <span aria-hidden style={{ width: 12, height: 12, borderRadius: 3, background: i < 6 ? SEGMENTS[i] : SEGMENTS[6], flexShrink: 0 }} />
                    <span className="min-w-0 flex-1">
                      <span className="block truncate" style={{ fontWeight: 600, fontSize: 15 }}>{c.name}</span>
                      <span aria-hidden className="block" style={{ height: 3, marginTop: 4, borderRadius: 2, width: `${(c.total / topCategory) * 100}%`, background: i < 6 ? SEGMENTS[i] : SEGMENTS[5] }} />
                    </span>
                    {delta != null && Math.abs(delta) >= 1 && (
                      <span style={{ ...MONO, fontSize: 12, color: delta <= 0 ? GOOD : BAD }}>{signedUsd(delta)}</span>
                    )}
                    <span style={{ ...MONO, width: 76, textAlign: "right", fontSize: 14 }}>{usd(c.total)}</span>
                    <span style={{ ...MONO, width: 36, textAlign: "right", fontSize: 13, color: GROUNDS.paper.sub }}>{Math.round(c.pct)}%</span>
                  </div>
                );
              })}
            </div>
            {cmp && <p style={{ margin: "12px 0 0", fontSize: 12, color: GROUNDS.paper.sub }}>Change shown against {cmp.prevLabel}.</p>}
          </Band>
        )}
        {d.merchantsDetail.length > 0 && (
          <Band ground="panel" className="border border-[#2b3531]">
            <Eyebrow color={GROUNDS.panel.accent}>Who you paid most</Eyebrow>
            <h2 style={{ ...HEADLINE, fontSize: "clamp(36px, 4vw, 52px)", lineHeight: 1, marginTop: 10, letterSpacing: -1.5 }}>
              {d.merchantsDetail.length >= 10 ? "Your top ten." : "Your top payees."}
            </h2>
            <ol className="mt-5 flex flex-col" style={{ listStyle: "none", padding: 0, margin: 0 }}>
              {d.merchantsDetail.map((m, i) => (
                <li key={m.vendor} style={{ display: "flex", alignItems: "center", gap: 14, height: 48, borderTop: i ? `1px solid ${GROUNDS.panel.line}` : undefined }}>
                  <span style={{ ...DISPLAY, width: 34, fontWeight: 900, fontSize: 28, lineHeight: 1, color: GROUNDS.panel.accent }}>{i + 1}</span>
                  <span className="min-w-0 flex-1">
                    <span className="block truncate" style={{ fontWeight: 600, fontSize: 15 }}>{m.vendor}</span>
                    <span className="block truncate" style={{ fontSize: 12, color: GROUNDS.panel.sub }}>
                      {plural(m.count, "purchase")} · {usd(m.total / m.count)} each
                    </span>
                  </span>
                  <span style={{ ...MONO, fontSize: 15 }}>{usd(m.total)}</span>
                </li>
              ))}
            </ol>
            {d.mostVisited && (
              <p style={{ margin: "14px 0 0", fontSize: 14, lineHeight: 1.4, color: GROUNDS.panel.sub }}>
                <span style={{ color: JADE }}>Most loyal:</span> {d.mostVisited.vendor}, {d.mostVisited.count} times
                {d.mostVisited.everyDays < 1.5 ? ", nearly every day." : `, once every ${d.mostVisited.everyDays < 10 ? d.mostVisited.everyDays.toFixed(1) : Math.round(d.mostVisited.everyDays)} days.`}
              </p>
            )}
          </Band>
        )}
      </div>

      {/* ── Movers / purchases / habits ──────────────────────────────────── */}
      {blocks.length > 0 && (
        <div className="grid gap-6 xl:grid-cols-2">
          {blocks.map((b, i) => (
            <div key={i} className={blocks.length % 2 === 1 && i === blocks.length - 1 ? "xl:col-span-2" : undefined}>
              {b}
            </div>
          ))}
        </div>
      )}

      {/* ── Portfolio ────────────────────────────────────────────────────── */}
      {pf && (
        <Band ground="brass">
          <div className="grid gap-10 xl:grid-cols-[0.85fr_1.4fr]">
            <div>
              <Eyebrow color={GROUNDS.brass.sub}>Your portfolio returned</Eyebrow>
              <h2 style={{ ...HEADLINE, fontSize: "clamp(72px, 9vw, 132px)", letterSpacing: "-0.04em", marginTop: 6 }}>{signedPct(pf.pct)}</h2>
              <p style={{ margin: "14px 0 0", fontSize: 18, lineHeight: 1.4, color: GROUNDS.brass.sub }}>
                {pf.spyPct != null ? (
                  <>
                    The S&amp;P 500 did {signedPct(pf.spyPct)}. You {pf.pct - pf.spyPct >= 0 ? "beat" : "trailed"} the index by{" "}
                    <strong style={{ color: GROUNDS.brass.fg }}>{Math.abs(pf.pct - pf.spyPct).toFixed(1)} points</strong>.
                  </>
                ) : (
                  "Time-weighted, so money you added doesn't count as a gain."
                )}{" "}
                Measured {day(pf.from)} to {day(pf.to)}, time-weighted.
              </p>
              <div className="mt-7 grid grid-cols-2 gap-3">
                {(
                  [
                    ["Dividends paid", usd(pf.dividends.total), plural(pf.dividends.count, "payout")],
                    ["Trades", plural(pf.trades.buys, "buy"), plural(pf.trades.sells, "sell")],
                    ...(pf.options ? [["Options desk", `${pf.options.closed} closed`, `${Math.round((pf.options.wins / pf.options.closed) * 100)}% closed green`]] : []),
                    ...(pf.best ? [["Best holding", pf.best.ticker, signedPct(pf.best.pct, 0)]] : []),
                  ] as [string, string, string][]
                ).map(([label, value, sub]) => (
                  <div key={label} className="min-w-0" style={{ padding: "14px 16px", borderRadius: 16, background: "#1a1505", color: "#ece7da" }}>
                    <div style={{ fontSize: 12, color: "#cbb07c" }}>{label}</div>
                    <div className="truncate" style={{ ...DISPLAY, fontWeight: 600, fontSize: 24, marginTop: 4 }}>{value}</div>
                    <div style={{ ...MONO, fontSize: 12, color: "#b9b3a2", marginTop: 2 }}>{sub}</div>
                  </div>
                ))}
              </div>
            </div>
            <div className="min-w-0">
              {pf.series.length > 1 && (
                <>
                  <div style={{ display: "flex", gap: 18, fontSize: 13, color: GROUNDS.brass.sub }}>
                    <span style={{ display: "inline-flex", alignItems: "center", gap: 6 }}>
                      <span aria-hidden style={{ width: 16, height: 3, borderRadius: 2, background: "#1a1505" }} /> You {signedPct(pf.pct)}
                    </span>
                    {pf.spyPct != null && (
                      <span style={{ display: "inline-flex", alignItems: "center", gap: 6 }}>
                        <span aria-hidden style={{ width: 16, height: 0, borderTop: "2px dashed #5c4c22" }} /> S&amp;P 500 {signedPct(pf.spyPct)}
                      </span>
                    )}
                  </div>
                  <div role="img" aria-label={`Cumulative return from ${day(pf.from)} to ${day(pf.to)}: you ${signedPct(pf.pct)}${pf.spyPct != null ? `, S&P 500 ${signedPct(pf.spyPct)}` : ""}.`} style={{ marginTop: 14 }}>
                    <Lines
                      height={250}
                      zero="#5c4c22"
                      lines={[
                        { values: pf.series.map((p) => p.you), color: "#1a1505", width: 3 },
                        { values: pf.series.map((p) => p.spy), color: "#5c4c22", width: 2, dash: "5 5" },
                      ]}
                    />
                  </div>
                  <div style={{ ...MONO, display: "flex", justifyContent: "space-between", marginTop: 8, fontSize: 11, color: GROUNDS.brass.sub }}>
                    <span>{day(pf.from)}</span>
                    <span>{day(pf.to)}</span>
                  </div>
                </>
              )}
              {pf.holdings.length > 1 && (
                <div className="mt-6 grid grid-cols-2 gap-8">
                  {(
                    [
                      ["Leaders", pf.holdings.slice(0, 4)],
                      ["Laggards", pf.holdings.slice(-Math.min(4, Math.floor(pf.holdings.length / 2))).reverse()],
                    ] as [string, RecapData["portfolio"] extends infer P ? (P extends { holdings: infer H } ? H : never) : never][]
                  ).map(([title, list]) => (
                    <div key={title}>
                      <div style={{ fontSize: 13, color: GROUNDS.brass.sub }}>{title}, by price change</div>
                      {list.map((h) => (
                        <div key={h.ticker} style={{ display: "flex", justifyContent: "space-between", alignItems: "center", height: 36, borderTop: "1px solid #a48d5c", marginTop: h === list[0] ? 6 : 0 }}>
                          <span style={{ fontWeight: 700, fontSize: 15 }}>{h.ticker}</span>
                          <span style={{ ...MONO, fontSize: 14 }}>{signedPct(h.pct, 0)}</span>
                        </div>
                      ))}
                    </div>
                  ))}
                </div>
              )}
            </div>
          </div>
        </Band>
      )}

      {/* ── Net worth ────────────────────────────────────────────────────── */}
      {nw && (
        <Band ground="ink" className="border border-[#2b3531]">
          <div className="grid gap-10 xl:grid-cols-[0.85fr_1.4fr]">
            <div>
              <Eyebrow color={ink.accent}>{nw.delta >= 0 ? "Your net worth grew" : "Your net worth fell"}</Eyebrow>
              <h2 style={{ ...HEADLINE, fontSize: "clamp(60px, 7.5vw, 108px)", letterSpacing: "-0.03em", marginTop: 6, color: nw.delta >= 0 ? JADE : CORAL }}>{signedUsd(nw.delta)}</h2>
              <p style={{ margin: "14px 0 0", fontSize: 18, lineHeight: 1.4, color: "#b9b3a2" }}>
                From {usd(nw.start)} to <strong style={{ color: ink.fg }}>{usd(nw.end)}</strong>.
                {nw.pct != null && ` ${nw.delta >= 0 ? "Up" : "Down"} ${Math.abs(nw.pct).toFixed(1)}%.`}
                {nw.from > w.from && ` Tracked since ${day(nw.from)}.`}
              </p>
              <div className="mt-7 grid grid-cols-2 gap-x-6 gap-y-5">
                <Fact label="High" value={usd(nw.high.value)} sublabel={day(nw.high.date)} sub={ink.sub} />
                <Fact label="Low" value={usd(nw.low.value)} sublabel={day(nw.low.date)} sub={ink.sub} />
                {nw.milestone && <Fact label="Milestone crossed" value={usd(nw.milestone.amount)} sublabel={day(nw.milestone.date)} sub={ink.sub} valueColor="#cbb07c" />}
                {d.totals.savingsRate != null && <Fact label="Income kept" value={`${Math.round(d.totals.savingsRate * 100)}%`} sublabel={`${signedUsd(d.totals.net)} net`} sub={ink.sub} />}
              </div>
            </div>
            <div className="min-w-0">
              <div role="img" aria-label={`Net worth from ${usd(nw.start)} on ${day(nw.from)} to ${usd(nw.end)} on ${day(nw.to)}.`}>
                <Lines height={300} fill={nw.delta >= 0 ? "#12251c" : "#2a1614"} lines={[{ values: nw.series.map((p) => p.value), color: nw.delta >= 0 ? JADE : CORAL, width: 3 }]} />
              </div>
              <div style={{ ...MONO, display: "flex", justifyContent: "space-between", marginTop: 8, fontSize: 11, color: ink.sub }}>
                <span>{day(nw.from)} · {usd(nw.start)}</span>
                <span>{day(nw.to)} · {usd(nw.end)}</span>
              </div>
            </div>
          </div>
        </Band>
      )}

      {/* ── Money type + receipt ─────────────────────────────────────────── */}
      <Band ground="panel" className="border border-[#2b3531]">
        <div className="grid gap-10 xl:grid-cols-[1fr_minmax(0,440px)] xl:items-center">
          <div>
            <Eyebrow color={GROUNDS.panel.accent}>{`Your ${d.period.label} money type`}</Eyebrow>
            <h2 style={{ ...HEADLINE, fontSize: "clamp(48px, 6vw, 88px)", lineHeight: 0.98, letterSpacing: "-0.02em", marginTop: 10 }}>
              The <span style={{ fontStyle: "italic", color: JADE }}>{d.persona.title}.</span>
            </h2>
            <p style={{ margin: "16px 0 0", fontSize: 18, lineHeight: 1.4, color: GROUNDS.panel.sub, maxWidth: 520 }}>{d.persona.reason}</p>
            <div className="mt-7 flex flex-wrap gap-3">
              <button type="button" onClick={share} style={{ height: 52, padding: "0 28px", borderRadius: 26, border: 0, background: JADE, color: "#06120c", fontFamily: "inherit", fontWeight: 700, fontSize: 16, cursor: "pointer" }}>
                {copied ? "Copied" : "Copy summary"}
              </button>
              <Link href="/report" style={{ display: "inline-flex", alignItems: "center", height: 52, padding: "0 28px", borderRadius: 26, border: "1px solid #3a4742", color: GROUNDS.panel.fg, fontWeight: 700, fontSize: 16, textDecoration: "none" }}>
                Printable report
              </Link>
            </div>
          </div>
          <div style={{ ...MONO, padding: "24px 24px 20px", borderRadius: 6, background: "#ece7da", color: "#1b2320", fontSize: 13 }}>
            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "baseline" }}>
              <span style={{ ...DISPLAY, fontWeight: 900, fontSize: 26, letterSpacing: -0.5 }}>budgetr</span>
              <span style={{ fontSize: 11, color: "#4f5850" }}>{`${day(w.from)} – ${format(parseISO(w.to), "MMM d, yyyy")}`.toUpperCase()}</span>
            </div>
            <div style={{ marginTop: 12, borderTop: "1px dashed #1b2320" }} />
            <div style={{ display: "flex", flexDirection: "column", gap: 9, marginTop: 14 }}>
              {receipt.rows.map(([label, value, good]) => (
                <div key={label} style={{ display: "flex", justifyContent: "space-between", gap: 12 }}>
                  <span style={{ flexShrink: 0 }}>{label}</span>
                  <span className="truncate" style={good == null ? undefined : { color: good ? GOOD : BAD, fontWeight: 500 }}>{value}</span>
                </div>
              ))}
            </div>
            <div style={{ marginTop: 14, borderTop: "1px dashed #1b2320" }} />
            <div style={{ display: "flex", justifyContent: "space-between", alignItems: "baseline", marginTop: 12 }}>
              <span style={{ fontWeight: 500 }}>{receipt.total[0]}</span>
              <span style={{ ...DISPLAY, fontWeight: 900, fontSize: 32, letterSpacing: -1 }}>{receipt.total[1]}</span>
            </div>
            <div aria-hidden style={{ height: 40, marginTop: 14, background: "repeating-linear-gradient(90deg, #1b2320 0 2px, #ece7da 2px 5px, #1b2320 5px 9px, #ece7da 9px 11px, #1b2320 11px 12px, #ece7da 12px 16px)" }} />
            <div style={{ marginTop: 10, textAlign: "center", fontSize: 11, color: "#4f5850" }}>THANK YOU FOR A WELL-KEPT LEDGER</div>
          </div>
        </div>
      </Band>
    </div>
  );
}
