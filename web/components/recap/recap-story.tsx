"use client";

import Link from "next/link";
import { useCallback, useEffect, useMemo, useRef, useState, type CSSProperties, type ReactNode } from "react";
import { ChevronLeft, ChevronRight } from "lucide-react";
import { format, parseISO } from "date-fns";
import { formatMoney } from "@/lib/utils";
import type { RecapData } from "@/lib/recap";

/**
 * The recap story: a deck of phone-shaped cards, one headline number each.
 *
 * Cards are drawn at a fixed 390×844 and scaled to fit the viewport, so the
 * type always sits exactly as designed. Their grounds are fixed poster colours
 * rather than theme tokens — a jade card stays jade in light mode — which is
 * why the palette below is literal hex instead of var(--…).
 *
 * buildCards() decides the deck from the data: a card whose section came back
 * null (no brokerage, no prior period, no snapshots) simply isn't in it.
 */

const W = 390;
const H = 844;
const INNER = W - 56;

export type Ground = {
  bg: string;
  fg: string;
  sub: string;
  accent: string;
  line: string;
  track: string;
  cta: { bg: string; fg: string };
};

export const GROUNDS = {
  ink: { bg: "#080b0a", fg: "#ece7da", sub: "#9aa39b", accent: "#cbb07c", line: "#2b3531", track: "#2b3531", cta: { bg: "#6fe3a6", fg: "#06120c" } },
  panel: { bg: "#131a18", fg: "#ece7da", sub: "#9aa39b", accent: "#cbb07c", line: "#2b3531", track: "#3a4742", cta: { bg: "#cbb07c", fg: "#1a1505" } },
  jade: { bg: "#6fe3a6", fg: "#06120c", sub: "#0d3a26", accent: "#0d3a26", line: "#06120c", track: "#4bb884", cta: { bg: "#06120c", fg: "#ece7da" } },
  paper: { bg: "#ece7da", fg: "#1b2320", sub: "#4f5850", accent: "#16794f", line: "#c8c0ac", track: "#c8c0ac", cta: { bg: "#1b2320", fg: "#ece7da" } },
  brass: { bg: "#cbb07c", fg: "#1a1505", sub: "#3a2f0f", accent: "#3a2f0f", line: "#1a1505", track: "#a48d5c", cta: { bg: "#1a1505", fg: "#ece7da" } },
} satisfies Record<string, Ground>;

export const JADE = "#6fe3a6";
export const CORAL = "#f0897b";
export const SEGMENTS = ["#1b2320", "#16794f", "#977c39", "#cf5747", "#3f7fbf", "#7d8479", "#bdb6a3"];

export const DISPLAY: CSSProperties = { fontFamily: "var(--font-display)", fontOpticalSizing: "auto" };
export const MONO: CSSProperties = { fontFamily: "var(--font-mono)", fontVariantNumeric: "tabular-nums" };

export const usd = (v: number) => formatMoney(v, "USD", { maximumFractionDigits: 0 });
export const signedUsd = (v: number) => `${v >= 0 ? "+" : "−"}${usd(Math.abs(v))}`;
export const signedPct = (v: number, digits = 1) => `${v >= 0 ? "+" : "−"}${Math.abs(v).toFixed(digits)}%`;
export const day = (d: string) => format(parseISO(d), "MMM d");
export const monthName = (m: string, pattern = "MMMM") => format(parseISO(`${m}-01`), pattern);
export const plural = (n: number, one: string, many = `${one}s`) => `${n.toLocaleString()} ${n === 1 ? one : many}`;

/** Largest font size ≤ `base` at which `text` fits one line of the card. */
function fit(text: string, base: number, ratio = 0.58, width = INNER): number {
  return Math.min(base, Math.floor(width / (Math.max(text.length, 1) * ratio)));
}

type Card = {
  id: string;
  ground: keyof typeof GROUNDS;
  /** What the previous card's button says to lead into this one. */
  teaser: string;
  body: (g: Ground) => ReactNode;
  /** Replaces the default "next" button — used by the last card. */
  footer?: (g: Ground) => ReactNode;
};

function Eyebrow({ g, children, color }: { g: Ground; children: ReactNode; color?: string }) {
  return (
    <div style={{ ...MONO, fontSize: 12, letterSpacing: "0.14em", textTransform: "uppercase", color: color ?? g.accent }}>
      {children}
    </div>
  );
}

function Tile({ label, value, sub, bg, fg, labelColor, subColor, border }: {
  label: string;
  value: string;
  sub?: string;
  bg: string;
  fg: string;
  labelColor: string;
  subColor: string;
  border?: string;
}) {
  return (
    <div style={{ padding: "14px 16px", borderRadius: 16, background: bg, color: fg, border: border ? `1px solid ${border}` : undefined, minWidth: 0 }}>
      <div style={{ fontSize: 12, color: labelColor }}>{label}</div>
      <div style={{ ...DISPLAY, fontWeight: 600, fontSize: fit(value, 26, 0.6, 130), marginTop: 4, whiteSpace: "nowrap" }}>{value}</div>
      {sub && <div style={{ ...MONO, fontSize: 12, color: subColor, marginTop: 2 }}>{sub}</div>}
    </div>
  );
}

function coverageNote(d: RecapData): string | null {
  const w = d.window;
  if (!w || (!w.startsLate && !w.inProgress)) return null;
  return w.inProgress ? `Covers ${day(w.from)} to ${day(w.to)}, so far.` : `Covers ${day(w.from)} to ${day(w.to)}.`;
}

function buildCards(d: RecapData): Card[] {
  const cards: Card[] = [];
  const isYear = d.period.kind === "year";
  const w = d.window!;
  const note = coverageNote(d);
  const span = isYear ? "this year" : "this quarter";

  if (isYear) {
    cards.push({
      id: "cover",
      ground: "ink",
      teaser: "",
      body: (g) => (
        <>
          {[460, 320, 180].map((size, i) => (
            <div
              key={size}
              aria-hidden
              style={{ position: "absolute", left: 330 - size / 2, top: 190 - size / 2, width: size, height: size, borderRadius: "50%", border: `1px solid ${i === 2 ? "#cbb07c" : "#8a7748"}` }}
            />
          ))}
          <div aria-hidden style={{ position: "absolute", left: 298, top: 158, width: 64, height: 64, borderRadius: "50%", background: JADE }} />
          <div style={{ marginTop: 250, position: "relative", display: "flex", flexDirection: "column", gap: 10 }}>
            <Eyebrow g={g}>Year in review</Eyebrow>
            <h2 style={{ ...DISPLAY, margin: 0, fontWeight: 900, fontSize: 132, lineHeight: 0.84, letterSpacing: -4 }}>{d.period.year}</h2>
            <div style={{ ...DISPLAY, fontStyle: "italic", fontSize: 34, lineHeight: 1.1, color: JADE }}>
              the year, by
              <br />
              the ledger.
            </div>
            {note && <div style={{ fontSize: 13, color: g.sub }}>{note}</div>}
          </div>
          <div style={{ display: "grid", gridTemplateColumns: "repeat(3, minmax(0, 1fr))", gap: 12, marginTop: 28, paddingTop: 20, borderTop: `1px solid ${g.line}`, position: "relative" }}>
            {[
              [d.totals.txCount.toLocaleString(), "purchases"],
              [String(d.accountsCount), d.accountsCount === 1 ? "account" : "accounts"],
              [String(w.days), "days"],
            ].map(([n, label]) => (
              <div key={label}>
                <div style={{ ...DISPLAY, fontWeight: 600, fontSize: 28 }}>{n}</div>
                <div style={{ fontSize: 13, color: g.sub }}>{label}</div>
              </div>
            ))}
          </div>
        </>
      ),
    });
  } else {
    const maxMonth = Math.max(...d.months.map((m) => m.spent), 1);
    const cmp = d.comparison;
    const pf = d.portfolio;
    const nw = d.netWorth;
    cards.push({
      id: "summary",
      ground: "paper",
      teaser: "",
      body: (g) => (
        <>
          <div style={{ marginTop: 32 }}>
            <Eyebrow g={g}>Quarter in review</Eyebrow>
          </div>
          <div style={{ display: "flex", alignItems: "flex-end", gap: 14, marginTop: 4 }}>
            <h2 style={{ ...DISPLAY, margin: 0, fontWeight: 900, fontSize: 150, lineHeight: 0.85, letterSpacing: -6 }}>Q{d.period.quarter}</h2>
            <div style={{ ...DISPLAY, paddingBottom: 8, fontStyle: "italic", fontSize: 22, lineHeight: 1.15, color: g.sub }}>
              {d.period.year}
              <br />
              {monthName(w.from.slice(0, 7), "MMM")} to {monthName(w.to.slice(0, 7), "MMM")}
            </div>
          </div>
          <div style={{ display: "grid", gridTemplateColumns: "repeat(2, minmax(0, 1fr))", gap: 10, marginTop: 24 }}>
            <Tile
              label="Spent"
              value={usd(d.totals.expenses)}
              sub={
                cmp && cmp.prevExpenses > 0
                  ? `${Math.abs((cmp.delta / cmp.prevExpenses) * 100).toFixed(1)}% ${cmp.delta <= 0 ? "less" : "more"} than ${cmp.prevLabel}`
                  : plural(d.totals.txCount, "purchase")
              }
              bg="#1b2320" fg="#ece7da" labelColor="#b9b3a2" subColor={cmp && cmp.delta > 0 ? CORAL : JADE}
            />
            <Tile
              label="Income kept"
              value={d.totals.savingsRate != null ? `${Math.round(d.totals.savingsRate * 100)}%` : "—"}
              sub={d.totals.savingsRate != null ? `${signedUsd(d.totals.net)} net` : "no income recorded"}
              bg={JADE} fg="#06120c" labelColor="#0d3a26" subColor="#0d3a26"
            />
            <Tile
              label="Net worth"
              value={nw ? signedUsd(nw.delta) : "—"}
              sub={nw ? `now ${usd(nw.end)}` : "not tracked yet"}
              bg="#fbf9f3" fg="#1b2320" labelColor="#4f5850" subColor="#4f5850" border="#c8c0ac"
            />
            <Tile
              label="Portfolio"
              value={pf ? signedPct(pf.pct) : "—"}
              sub={pf ? (pf.spyPct != null ? `S&P 500 ${signedPct(pf.spyPct)}` : "time-weighted") : "no holdings priced"}
              bg="#cbb07c" fg="#1a1505" labelColor="#3a2f0f" subColor="#3a2f0f"
            />
          </div>
          <div style={{ marginTop: 22, fontSize: 13, color: g.sub }}>Month by month</div>
          <div style={{ ...MONO, display: "flex", flexDirection: "column", gap: 8, marginTop: 10, fontSize: 13 }}>
            {d.months.map((m) => (
              <div key={m.month} style={{ display: "flex", alignItems: "center", gap: 10 }}>
                <span style={{ width: 32 }}>{monthName(m.month, "MMM")}</span>
                <div style={{ flex: 1 }}>
                  <div aria-hidden style={{ width: `${Math.max((m.spent / maxMonth) * 100, 2)}%`, height: 14, borderRadius: 4, background: m.spent === maxMonth ? "#1b2320" : "#16794f" }} />
                </div>
                <span>{usd(m.spent)}</span>
              </div>
            ))}
          </div>
          {note && <div style={{ marginTop: 12, fontSize: 12, color: g.sub }}>{note}</div>}
        </>
      ),
    });
  }

  if (isYear) {
    const months = Array.from({ length: 12 }, (_, i) => {
      const key = `${d.period.year}-${String(i + 1).padStart(2, "0")}`;
      return d.months.find((m) => m.month === key) ?? { month: key, spent: 0 };
    });
    const max = Math.max(...months.map((m) => m.spent), 1);
    const total = usd(d.totals.expenses);
    cards.push({
      id: "spending",
      ground: "jade",
      teaser: "Start the recap",
      body: (g) => (
        <>
          <div style={{ marginTop: 40 }}>
            <Eyebrow g={g}>{`You spent ${span}`}</Eyebrow>
          </div>
          <h2 style={{ ...DISPLAY, margin: "6px 0 0", fontWeight: 900, fontSize: fit(total, 88), lineHeight: 0.95, letterSpacing: -3, whiteSpace: "nowrap" }}>{total}</h2>
          <p style={{ margin: "14px 0 0", fontSize: 18, lineHeight: 1.35, color: g.sub }}>
            Across {plural(d.totals.txCount, "purchase")}. That works out to about{" "}
            <strong style={{ color: g.fg }}>{usd(d.totals.perDay)} a day</strong>.
          </p>
          <div
            role="img"
            aria-label={`Spending by month. ${d.biggestMonth ? `${monthName(d.biggestMonth.month)} was highest at ${usd(d.biggestMonth.spent)}.` : ""}`}
            style={{ marginTop: 36, display: "grid", gridTemplateColumns: "repeat(12, minmax(0, 1fr))", gap: 6, alignItems: "end", height: 226 }}
          >
            {months.map((m) => {
              const top = d.biggestMonth?.month === m.month;
              return (
                <div key={m.month} style={{ height: Math.max((m.spent / max) * 200, 2), borderRadius: "4px 4px 0 0", background: top ? "#06120c" : "#17694a", position: "relative" }}>
                  {top && (
                    <span style={{ ...MONO, position: "absolute", left: "50%", top: -24, transform: "translateX(-50%)", fontSize: 12, fontWeight: 500, whiteSpace: "nowrap" }}>
                      {usd(m.spent)}
                    </span>
                  )}
                </div>
              );
            })}
          </div>
          <div aria-hidden style={{ ...MONO, display: "grid", gridTemplateColumns: "repeat(12, minmax(0, 1fr))", gap: 6, marginTop: 8, paddingTop: 8, borderTop: `1px solid ${g.line}`, fontSize: 11, textAlign: "center", color: g.sub }}>
            {months.map((m) => (
              <span key={m.month}>{monthName(m.month, "MMMMM")}</span>
            ))}
          </div>
          <div style={{ display: "grid", gridTemplateColumns: "repeat(2, minmax(0, 1fr))", gap: 16, marginTop: 24 }}>
            {d.biggestMonth && (
              <div>
                <div style={{ fontSize: 13, color: g.sub }}>Biggest month</div>
                <div style={{ ...DISPLAY, fontWeight: 600, fontSize: 24, marginTop: 2 }}>{monthName(d.biggestMonth.month)}</div>
                <div style={{ ...MONO, fontSize: 13, color: g.sub, marginTop: 2 }}>{usd(d.biggestMonth.spent)}</div>
              </div>
            )}
            {d.lightestMonth && (
              <div>
                <div style={{ fontSize: 13, color: g.sub }}>Lightest month</div>
                <div style={{ ...DISPLAY, fontWeight: 600, fontSize: 24, marginTop: 2 }}>{monthName(d.lightestMonth.month)}</div>
                <div style={{ ...MONO, fontSize: 13, color: g.sub, marginTop: 2 }}>{usd(d.lightestMonth.spent)}</div>
              </div>
            )}
          </div>
        </>
      ),
    });
  }

  if (d.comparison && d.comparison.movers.length > 0) {
    const cmp = { ...d.comparison, movers: d.comparison.movers.slice(0, 5) };
    const max = Math.max(...cmp.movers.map((m) => Math.abs(m.delta)), 1);
    const lead = cmp.movers[0];
    const amount = usd(Math.abs(cmp.delta));
    cards.push({
      id: "movers",
      ground: "ink",
      teaser: "What changed",
      body: (g) => (
        <>
          <div style={{ marginTop: 36 }}>
            <Eyebrow g={g}>{`${d.period.label} against ${cmp.prevLabel}`}</Eyebrow>
          </div>
          <h2 style={{ ...DISPLAY, margin: "8px 0 0", fontWeight: 900, fontSize: 46, lineHeight: 1, letterSpacing: -1.5 }}>
            You spent <span style={{ color: cmp.delta <= 0 ? JADE : CORAL }}>{amount}</span> {cmp.delta <= 0 ? "less." : "more."}
          </h2>
          {w.inProgress && (
            <p style={{ margin: "10px 0 0", fontSize: 13, color: g.sub }}>
              Compared with the first {w.days} days of {cmp.prevLabel}.
            </p>
          )}
          <div style={{ ...MONO, display: "flex", justifyContent: "space-between", marginTop: 24, fontSize: 11, letterSpacing: "0.08em", textTransform: "uppercase", color: g.sub }}>
            <span>Spent less</span>
            <span>Spent more</span>
          </div>
          <div style={{ display: "flex", flexDirection: "column", gap: 16, marginTop: 14 }}>
            {cmp.movers.map((m) => {
              const down = m.delta < 0;
              const width = Math.max((Math.abs(m.delta) / max) * 160, 3);
              return (
                <div key={m.name}>
                  <div style={{ display: "flex", justifyContent: "space-between", gap: 12, fontSize: 15 }}>
                    <span style={{ fontWeight: 600, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{m.name}</span>
                    <span style={{ ...MONO, color: down ? JADE : CORAL }}>{signedUsd(m.delta)}</span>
                  </div>
                  <div aria-hidden style={{ position: "relative", height: 16, marginTop: 8 }}>
                    <div style={{ position: "absolute", left: "50%", top: -3, width: 1, height: 22, background: "#3a4742" }} />
                    <div
                      style={{
                        position: "absolute",
                        width,
                        height: 16,
                        ...(down
                          ? { right: "50%", borderRadius: "4px 0 0 4px", background: JADE }
                          : { left: "50%", borderRadius: "0 4px 4px 0", background: "#c2574a" }),
                      }}
                    />
                  </div>
                </div>
              );
            })}
          </div>
          <div style={{ marginTop: 22, padding: "14px 18px", borderRadius: 18, background: "#131a18", border: `1px solid ${g.line}` }}>
            <div style={{ ...MONO, fontSize: 11, letterSpacing: "0.1em", textTransform: "uppercase", color: g.accent }}>Biggest swing</div>
            <div style={{ fontSize: 15, lineHeight: 1.4, marginTop: 6 }}>
              {lead.name}: {usd(lead.prev)} in {cmp.prevLabel}, {usd(lead.current)} now.
            </div>
          </div>
        </>
      ),
    });
  }

  if (d.categories.length > 0) {
    const top = d.categories[0];
    const headline = `${top.name} took the biggest bite.`;
    cards.push({
      id: "categories",
      ground: "paper",
      teaser: "Where it went",
      body: (g) => (
        <>
          <div style={{ marginTop: 40 }}>
            <Eyebrow g={g}>Where it went</Eyebrow>
          </div>
          <h2 style={{ ...DISPLAY, margin: "8px 0 0", fontWeight: 900, fontSize: headline.length > 34 ? 36 : 46, lineHeight: 1, letterSpacing: -1.5 }}>{headline}</h2>
          <div
            role="img"
            aria-label={`Share of spending: ${d.categories.map((c) => `${c.name} ${Math.round(c.pct)}%`).join(", ")}.`}
            style={{ display: "flex", gap: 2, height: 56, marginTop: 28, borderRadius: 10, overflow: "hidden" }}
          >
            {d.categories.map((c, i) => (
              <div key={c.name} style={{ width: `${c.pct}%`, background: SEGMENTS[i % SEGMENTS.length] }} />
            ))}
          </div>
          <div style={{ display: "flex", flexDirection: "column", marginTop: 20 }}>
            {d.categories.map((c, i) => (
              <div key={c.name} style={{ display: "flex", alignItems: "center", gap: 12, height: 42, borderBottom: i < d.categories.length - 1 ? `1px solid ${g.line}` : undefined }}>
                <span aria-hidden style={{ width: 12, height: 12, borderRadius: 3, background: SEGMENTS[i % SEGMENTS.length], flexShrink: 0 }} />
                <span style={{ flex: 1, minWidth: 0, fontWeight: 600, fontSize: 16, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{c.name}</span>
                <span style={{ ...MONO, fontSize: 14 }}>{usd(c.total)}</span>
                <span style={{ ...MONO, width: 40, textAlign: "right", fontSize: 13, color: g.sub }}>{Math.round(c.pct)}%</span>
              </div>
            ))}
          </div>
          {d.recurring && (
            <p style={{ margin: "14px 0 0", fontSize: 14, lineHeight: 1.4, color: g.sub }}>
              {plural(d.recurring.count, "recurring bill")} {d.recurring.count === 1 ? "runs" : "run"} about {usd(d.recurring.monthly)} a month.
            </p>
          )}
        </>
      ),
    });
  }

  if (d.merchants.length > 0) {
    const words = ["", "one", "two", "three", "four", "five"];
    const loyal = d.mostVisited;
    cards.push({
      id: "merchants",
      ground: "panel",
      teaser: "Who you paid",
      body: (g) => (
        <>
          <div style={{ marginTop: 40 }}>
            <Eyebrow g={g}>Who you paid most</Eyebrow>
          </div>
          <h2 style={{ ...DISPLAY, margin: "8px 0 0", fontWeight: 900, fontSize: 50, lineHeight: 1, letterSpacing: -1.5 }}>
            {d.merchants.length === 1 ? "Your number one." : `Your top ${words[d.merchants.length]}.`}
          </h2>
          <ol style={{ listStyle: "none", margin: "20px 0 0", padding: 0, display: "flex", flexDirection: "column" }}>
            {d.merchants.map((m, i) => (
              <li key={m.vendor} style={{ display: "flex", alignItems: "center", gap: 16, height: 74, borderBottom: i < d.merchants.length - 1 ? `1px solid ${g.line}` : undefined }}>
                <span style={{ ...DISPLAY, width: 44, fontWeight: 900, fontSize: i === 0 ? 60 : 48, lineHeight: 1, color: g.accent }}>{i + 1}</span>
                <span style={{ flex: 1, minWidth: 0 }}>
                  <span style={{ display: "block", fontWeight: 700, fontSize: i === 0 ? 20 : 18, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{m.vendor}</span>
                  <span style={{ display: "block", fontSize: 13, color: g.sub, marginTop: 2 }}>{plural(m.count, "purchase")}</span>
                </span>
                <span style={{ ...MONO, fontSize: 16 }}>{usd(m.total)}</span>
              </li>
            ))}
          </ol>
          {loyal && (
            <div style={{ marginTop: 16, padding: "14px 18px", borderRadius: 18, background: "#1c2421", border: `1px solid ${g.line}` }}>
              <div style={{ ...MONO, fontSize: 11, letterSpacing: "0.1em", textTransform: "uppercase", color: JADE }}>Most loyal</div>
              <div style={{ fontSize: 15, lineHeight: 1.4, marginTop: 6 }}>
                {loyal.vendor} saw you {loyal.count} times.{" "}
                {loyal.everyDays < 1.5
                  ? "That is nearly every day."
                  : `That is once every ${loyal.everyDays < 10 ? loyal.everyDays.toFixed(1) : Math.round(loyal.everyDays)} days.`}
              </div>
            </div>
          )}
        </>
      ),
    });
  }

  if (d.portfolio) {
    const pf = d.portfolio;
    const headline = signedPct(pf.pct);
    const edge = pf.spyPct != null ? pf.pct - pf.spyPct : null;
    const scale = Math.max(Math.abs(pf.pct), Math.abs(pf.spyPct ?? 0), 0.01);
    const bar = (v: number) => `${Math.max((Math.abs(v) / scale) * 100, 48)}%`;
    const dark = { bg: "#1a1505", fg: "#ece7da", labelColor: "#cbb07c" };
    cards.push({
      id: "portfolio",
      ground: "brass",
      teaser: "Now the portfolio",
      body: (g) => (
        <>
          <div style={{ marginTop: 40 }}>
            <Eyebrow g={g}>Your portfolio returned</Eyebrow>
          </div>
          <h2 style={{ ...DISPLAY, margin: "4px 0 0", fontWeight: 900, fontSize: fit(headline, 104, 0.56), lineHeight: 0.95, letterSpacing: -4, whiteSpace: "nowrap" }}>{headline}</h2>
          <p style={{ margin: "12px 0 0", fontSize: 17, lineHeight: 1.35, color: g.sub }}>
            {pf.spyPct != null && edge != null ? (
              <>
                The S&amp;P 500 did {signedPct(pf.spyPct)}. You {edge >= 0 ? "beat" : "trailed"} the index by{" "}
                <strong style={{ color: g.fg }}>{Math.abs(edge).toFixed(1)} points</strong>.
              </>
            ) : (
              "Time-weighted, so money you added doesn't count as a gain."
            )}
          </p>
          {pf.spyPct != null && (
            <div role="img" aria-label={`Your return ${signedPct(pf.pct)} against the S&P 500 at ${signedPct(pf.spyPct)}.`} style={{ display: "flex", flexDirection: "column", gap: 10, marginTop: 22 }}>
              {[
                ["You", pf.pct, "#1a1505"],
                ["S&P 500", pf.spyPct, "#5c4c22"],
              ].map(([label, v, bg]) => (
                <div key={label as string} style={{ ...MONO, display: "flex", alignItems: "center", justifyContent: "space-between", height: 34, width: bar(v as number), boxSizing: "border-box", padding: "0 12px", borderRadius: 8, background: bg as string, color: "#ece7da", fontSize: 13 }}>
                  <span>{label}</span>
                  <span>{signedPct(v as number)}</span>
                </div>
              ))}
            </div>
          )}
          <div style={{ display: "grid", gridTemplateColumns: "repeat(2, minmax(0, 1fr))", gap: 10, marginTop: 22 }}>
            {pf.best && <Tile label="Best holding" value={pf.best.ticker} sub={signedPct(pf.best.pct, 0)} {...dark} subColor={pf.best.pct >= 0 ? JADE : CORAL} />}
            {pf.options ? (
              <Tile label="Options desk" value={`${pf.options.closed} closed`} sub={`${Math.round((pf.options.wins / pf.options.closed) * 100)}% closed green`} {...dark} subColor={JADE} />
            ) : (
              pf.worst && <Tile label="Toughest holding" value={pf.worst.ticker} sub={signedPct(pf.worst.pct, 0)} {...dark} subColor={pf.worst.pct >= 0 ? JADE : CORAL} />
            )}
            <Tile label="Dividends paid" value={usd(pf.dividends.total)} sub={plural(pf.dividends.count, "payout")} {...dark} subColor="#b9b3a2" />
            <Tile label="Trades" value={plural(pf.trades.buys, "buy")} sub={plural(pf.trades.sells, "sell")} {...dark} subColor="#b9b3a2" />
          </div>
          {pf.from > w.from && (
            <p style={{ margin: "14px 0 0", fontSize: 13, lineHeight: 1.4, color: g.sub }}>Measured from {day(pf.from)}, where price history begins.</p>
          )}
        </>
      ),
    });
  }

  if (d.netWorth) {
    const nw = d.netWorth;
    const up = nw.delta >= 0;
    const headline = signedUsd(nw.delta);
    const CW = INNER;
    const CH = 200;
    const values = nw.series.map((p) => p.value);
    const lo = Math.min(...values);
    const hi = Math.max(...values);
    const range = hi - lo || 1;
    const t0 = Date.parse(nw.series[0].date);
    const t1 = Date.parse(nw.series[nw.series.length - 1].date);
    const x = (date: string) => (t1 === t0 ? 0 : ((Date.parse(date) - t0) / (t1 - t0)) * CW);
    const y = (v: number) => 10 + (1 - (v - lo) / range) * (CH - 20);
    const pts = nw.series.map((p) => `${x(p.date).toFixed(1)},${y(p.value).toFixed(1)}`).join(" ");
    const stroke = up ? JADE : CORAL;
    const ms = nw.milestone;
    const stats: [string, string][] = [];
    if (d.totals.savingsRate != null) stats.push([`${Math.round(d.totals.savingsRate * 100)}%`, "of income kept"]);
    if (d.budgets) stats.push([`${d.budgets.under} of ${d.budgets.total}`, "full months under budget"]);
    if (d.splits) stats.push([usd(d.splits.owedBack), `owed back on ${plural(d.splits.count, "split bill")}`]);
    cards.push({
      id: "networth",
      ground: "ink",
      teaser: "The big picture",
      body: (g) => (
        <>
          <div style={{ marginTop: 40 }}>
            <Eyebrow g={g}>{up ? "Your net worth grew" : "Your net worth fell"}</Eyebrow>
          </div>
          <h2 style={{ ...DISPLAY, margin: "4px 0 0", fontWeight: 900, fontSize: fit(headline, 84), lineHeight: 0.95, letterSpacing: -3, color: stroke, whiteSpace: "nowrap" }}>{headline}</h2>
          <p style={{ margin: "12px 0 0", fontSize: 17, lineHeight: 1.35, color: "#b9b3a2" }}>
            From {usd(nw.start)} to <strong style={{ color: g.fg }}>{usd(nw.end)}</strong>.
            {nw.pct != null && ` ${up ? "Up" : "Down"} ${Math.abs(nw.pct).toFixed(1)}%.`}
            {nw.from > w.from && ` Tracked since ${day(nw.from)}.`}
          </p>
          <div style={{ position: "relative", marginTop: 26, height: CH }}>
            <svg role="img" aria-label={`Net worth from ${usd(nw.start)} on ${day(nw.from)} to ${usd(nw.end)} on ${day(nw.to)}.`} viewBox={`0 0 ${CW} ${CH}`} width={CW} height={CH} style={{ display: "block", overflow: "visible" }}>
              <polygon points={`${pts} ${CW},${CH} 0,${CH}`} fill={up ? "#12251c" : "#2a1614"} />
              <polyline points={pts} fill="none" stroke={stroke} strokeWidth={3} strokeLinejoin="round" strokeLinecap="round" />
              {ms && <circle cx={x(ms.date)} cy={y(ms.amount)} r={6} fill="#080b0a" stroke="#cbb07c" strokeWidth={3} />}
              <circle cx={CW} cy={y(nw.end)} r={5} fill={stroke} />
            </svg>
            {ms && (
              <div style={{ position: "absolute", left: Math.min(Math.max(x(ms.date) - 122, 0), CW - 110), top: Math.max(y(ms.amount) - 50, 0), width: 110, textAlign: "right" }}>
                <div style={{ ...MONO, fontSize: 12, color: g.accent }}>{day(ms.date)}</div>
                <div style={{ fontSize: 13, fontWeight: 600 }}>Crossed {usd(ms.amount)}</div>
              </div>
            )}
          </div>
          <div aria-hidden style={{ ...MONO, display: "flex", justifyContent: "space-between", marginTop: 8, fontSize: 11, color: g.sub }}>
            <span>{day(nw.from)}</span>
            <span>{day(nw.to)}</span>
          </div>
          {stats.length > 0 && (
            <div style={{ display: "grid", gridTemplateColumns: `repeat(${stats.length}, minmax(0, 1fr))`, gap: 12, marginTop: 24, paddingTop: 20, borderTop: `1px solid ${g.line}` }}>
              {stats.map(([value, label]) => (
                <div key={label}>
                  <div style={{ ...DISPLAY, fontWeight: 600, fontSize: fit(value, 30, 0.6, (INNER - 24) / stats.length), whiteSpace: "nowrap" }}>{value}</div>
                  <div style={{ fontSize: 13, lineHeight: 1.35, color: g.sub, marginTop: 2 }}>{label}</div>
                </div>
              ))}
            </div>
          )}
        </>
      ),
    });
  }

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
  }
  if (d.categories[0]) rows.push(["TOP CATEGORY", d.categories[0].name.toUpperCase()]);
  if (d.merchants[0]) rows.push(["TOP MERCHANT", d.merchants[0].vendor.toUpperCase()]);
  if (d.splits) rows.push(["BILLS SPLIT", String(d.splits.count)]);
  const totalRow: [string, string] = d.netWorth ? ["NET WORTH", signedUsd(d.netWorth.delta)] : ["NET", signedUsd(d.totals.net)];

  cards.push({
    id: "receipt",
    ground: "ink",
    teaser: "Print the receipt",
    body: (g) => (
      <>
        <div style={{ marginTop: 26 }}>
          <Eyebrow g={g}>{`Your ${d.period.label} money type`}</Eyebrow>
        </div>
        <h2 style={{ ...DISPLAY, margin: "6px 0 0", fontWeight: 900, fontSize: 40, lineHeight: 1.02, letterSpacing: -1 }}>
          The <span style={{ fontStyle: "italic", color: JADE }}>{d.persona.title}.</span>
        </h2>
        <p style={{ margin: "8px 0 0", fontSize: 14, lineHeight: 1.4, color: g.sub }}>{d.persona.reason}</p>
        <div style={{ ...MONO, marginTop: 18, padding: "20px 20px 18px", borderRadius: 6, background: "#ece7da", color: "#1b2320", fontSize: 13 }}>
          <div style={{ display: "flex", justifyContent: "space-between", alignItems: "baseline" }}>
            <span style={{ ...DISPLAY, fontWeight: 900, fontSize: 24, letterSpacing: -0.5 }}>budgetr</span>
            <span style={{ fontSize: 11, color: "#4f5850" }}>{`${day(w.from)} – ${format(parseISO(w.to), "MMM d, yyyy")}`.toUpperCase()}</span>
          </div>
          <div style={{ marginTop: 12, borderTop: "1px dashed #1b2320" }} />
          <div style={{ display: "flex", flexDirection: "column", gap: 9, marginTop: 14 }}>
            {rows.map(([label, value, good]) => (
              <div key={label} style={{ display: "flex", justifyContent: "space-between", gap: 12 }}>
                <span style={{ flexShrink: 0 }}>{label}</span>
                <span style={{ minWidth: 0, overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap", ...(good == null ? null : { color: good ? "#16794f" : "#a8402f", fontWeight: 500 }) }}>{value}</span>
              </div>
            ))}
          </div>
          <div style={{ marginTop: 14, borderTop: "1px dashed #1b2320" }} />
          <div style={{ display: "flex", justifyContent: "space-between", alignItems: "baseline", marginTop: 12 }}>
            <span style={{ fontWeight: 500 }}>{totalRow[0]}</span>
            <span style={{ ...DISPLAY, fontWeight: 900, fontSize: fit(totalRow[1], 30, 0.6, 180), letterSpacing: -1 }}>{totalRow[1]}</span>
          </div>
          <div aria-hidden style={{ height: 36, marginTop: 14, background: "repeating-linear-gradient(90deg, #1b2320 0 2px, #ece7da 2px 5px, #1b2320 5px 9px, #ece7da 9px 11px, #1b2320 11px 12px, #ece7da 12px 16px)" }} />
          <div style={{ marginTop: 10, textAlign: "center", fontSize: 11, color: "#4f5850" }}>THANK YOU FOR A WELL-KEPT LEDGER</div>
        </div>
      </>
    ),
    footer: (g) => <ReceiptActions data={d} rows={[...rows.map(([a, b]) => [a, b] as [string, string]), totalRow]} g={g} />,
  });

  return cards;
}

const BUTTON: CSSProperties = {
  display: "flex",
  alignItems: "center",
  justifyContent: "center",
  height: 52,
  borderRadius: 26,
  border: 0,
  fontFamily: "inherit",
  fontWeight: 700,
  fontSize: 16,
  cursor: "pointer",
  textDecoration: "none",
};

function ReceiptActions({ data, rows, g }: { data: RecapData; rows: [string, string][]; g: Ground }) {
  const [copied, setCopied] = useState(false);
  const share = useCallback(async () => {
    const text = [`budgetr · ${data.period.label} in review`, `The ${data.persona.title}`, "", ...rows.map(([k, v]) => `${k}: ${v}`)].join("\n");
    try {
      if (navigator.share) await navigator.share({ title: `${data.period.label} in review`, text });
      else {
        await navigator.clipboard.writeText(text);
        setCopied(true);
        setTimeout(() => setCopied(false), 2000);
      }
    } catch {
      // Share sheet dismissed or clipboard refused — nothing to report.
    }
  }, [data, rows]);
  return (
    <div style={{ display: "grid", gridTemplateColumns: "repeat(2, minmax(0, 1fr))", gap: 10, marginTop: "auto" }}>
      <button type="button" onClick={share} style={{ ...BUTTON, background: g.cta.bg, color: g.cta.fg }}>
        {copied ? "Copied" : "Share summary"}
      </button>
      <Link href="/report" style={{ ...BUTTON, border: "1px solid #3a4742", color: g.fg }}>
        Full report
      </Link>
    </div>
  );
}

export function RecapStory({ data }: { data: RecapData }) {
  const cards = useMemo(() => (data.window && !data.empty ? buildCards(data) : []), [data]);
  const [index, setIndex] = useState(0);
  const [scale, setScale] = useState(1);
  const stageRef = useRef<HTMLDivElement>(null);

  // Fit the fixed-size card to whatever room the viewport leaves under the header.
  useEffect(() => {
    const measure = () => {
      const el = stageRef.current;
      if (!el) return;
      const top = el.getBoundingClientRect().top + window.scrollY;
      const room = window.innerHeight - Math.min(top, 220) - 96;
      const width = el.parentElement?.clientWidth ?? W;
      // On a phone the card is the page: fill the width and let it scroll,
      // rather than shrinking it to a thumbnail to fit under the header.
      const narrow = window.innerWidth < 640;
      setScale(narrow ? Math.min(1, width / W) : Math.max(0.5, Math.min(1, room / H, width / W)));
    };
    measure();
    window.addEventListener("resize", measure);
    return () => window.removeEventListener("resize", measure);
  }, []);

  const go = useCallback((to: number) => setIndex(Math.max(0, Math.min(cards.length - 1, to))), [cards.length]);

  if (cards.length === 0) {
    return (
      <div className="rounded-[var(--radius)] border border-line bg-panel px-6 py-16 text-center">
        <p className="font-display text-2xl">Nothing recorded for {data.period.label} yet.</p>
        <p className="mt-2 text-sm text-[var(--muted)]">Pick another period above, or check back once transactions land.</p>
      </div>
    );
  }

  const i = Math.min(index, cards.length - 1);
  const card = cards[i];
  const g: Ground = GROUNDS[card.ground];
  const next = cards[i + 1];

  return (
    <div className="flex flex-col items-center gap-4">
      <div
        ref={stageRef}
        tabIndex={0}
        role="group"
        aria-roledescription="slide"
        aria-label={`${data.period.label} recap, card ${i + 1} of ${cards.length}`}
        onKeyDown={(e) => {
          if (e.key === "ArrowRight") go(i + 1);
          if (e.key === "ArrowLeft") go(i - 1);
        }}
        className="outline-none focus-visible:ring-2 focus-visible:ring-[var(--brass)]"
        style={{ width: W * scale, height: H * scale, borderRadius: 28 * scale, overflow: "hidden", boxShadow: "var(--elev-3)" }}
      >
        <div
          style={{
            width: W,
            height: H,
            transform: `scale(${scale})`,
            transformOrigin: "top left",
            boxSizing: "border-box",
            padding: 28,
            position: "relative",
            overflow: "hidden",
            display: "flex",
            flexDirection: "column",
            background: g.bg,
            color: g.fg,
            fontFamily: "var(--font-sans)",
          }}
        >
          <div aria-hidden style={{ display: "flex", gap: 4, position: "relative" }}>
            {cards.map((c, n) => (
              <div key={c.id} style={{ flex: 1, height: 3, borderRadius: 2, background: n <= i ? g.fg : g.track }} />
            ))}
          </div>
          <div style={{ ...MONO, display: "flex", justifyContent: "space-between", marginTop: 12, position: "relative", fontSize: 11, letterSpacing: "0.08em", textTransform: "uppercase", color: g.sub }}>
            <span>budgetr · {data.period.kind === "year" ? "recap" : "quarterly"}</span>
            <span>
              {String(i + 1).padStart(2, "0")} / {String(cards.length).padStart(2, "0")}
            </span>
          </div>
          {card.body(g)}
          {card.footer
            ? card.footer(g)
            : next && (
                <button type="button" onClick={() => go(i + 1)} style={{ ...BUTTON, marginTop: "auto", position: "relative", flexShrink: 0, background: g.cta.bg, color: g.cta.fg }}>
                  {next.teaser}
                </button>
              )}
        </div>
      </div>
      <div className="flex items-center gap-3">
        <button
          type="button"
          onClick={() => go(i - 1)}
          disabled={i === 0}
          aria-label="Previous card"
          className="grid h-11 w-11 place-items-center rounded-full border border-line text-[var(--paper)] transition-colors hover:border-[var(--brass-dim)] disabled:opacity-35"
        >
          <ChevronLeft size={18} />
        </button>
        <span className="mono w-14 text-center text-xs text-[var(--muted)]">
          {i + 1} / {cards.length}
        </span>
        <button
          type="button"
          onClick={() => go(i + 1)}
          disabled={i === cards.length - 1}
          aria-label="Next card"
          className="grid h-11 w-11 place-items-center rounded-full border border-line text-[var(--paper)] transition-colors hover:border-[var(--brass-dim)] disabled:opacity-35"
        >
          <ChevronRight size={18} />
        </button>
      </div>
    </div>
  );
}
