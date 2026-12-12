"use client";

import Link from "next/link";
import { useRouter } from "next/navigation";
import { useEffect, useMemo } from "react";
import { Card } from "@/components/ui/card";
import {
  formatGamma,
  formatSignedGamma,
  ladderWindow,
  type GammaRow,
  type GammaScope,
  type GammaState,
} from "@/lib/quant/gamma-desk";

/**
 * The Gamma desk: today's candles with the dealer-gamma levels drawn across
 * them, the net figure and its path through the session, and the per-strike
 * ladder with what changed over the last 15 minutes and hour.
 *
 * Everything here is presentation over values the page computed. The chart is
 * plain SVG rather than the markets desk's canvas: one session is at most 78
 * bars, there is nothing to pan, and the level lines and their labels are
 * easier to keep honest as elements than as canvas paint.
 */

export type DeskBar = { t: number; open: number; high: number; low: number; close: number };
export type NetPoint = { t: number; net: number };
export type HeldStrike = { strike: number; right: "call" | "put"; contracts: number; expiry: string };

type Props = {
  ticker: string;
  scope: GammaScope;
  state: GammaState;
  /** Epoch ms the state describes. */
  asOf: number;
  /** False when the live chain was unavailable and this is a stored snapshot. */
  live: boolean;
  bars: DeskBar[];
  session: NetPoint[];
  /** Net gamma per strike 15 minutes and an hour before `asOf`, when recorded. */
  change15: Record<string, number> | null;
  change1h: Record<string, number> | null;
  held: HeldStrike[];
};

const SCOPES: { id: GammaScope; label: string }[] = [
  { id: "0dte", label: "Nearest expiry" },
  { id: "week", label: "This week" },
  { id: "all", label: "All expiries" },
];

/** A regular session is 78 five-minute bars; a partial one leaves room to its right. */
const SESSION_BARS = 78;
const LADDER_SIDE = 10;

const clock = (t: number) =>
  new Date(t).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });
const price = (v: number) =>
  v.toLocaleString(undefined, { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const strikeLabel = (v: number) => v.toLocaleString(undefined, { maximumFractionDigits: 2 });
const tone = (v: number) => (v < 0 ? "text-[var(--coral)]" : "text-[var(--jade)]");

function ema(values: number[], n: number): number[] {
  const k = 2 / (n + 1);
  const out: number[] = [];
  let e = values[0] ?? 0;
  for (const v of values) {
    e = v * k + e * (1 - k);
    out.push(e);
  }
  return out;
}

export function GammaDeskView(props: Props) {
  const { ticker, scope, state, asOf, live, bars, session, change15, change1h, held } = props;
  const router = useRouter();

  // The feed moves once a bucket; a minute is as often as a refresh can matter.
  useEffect(() => {
    if (!live) return;
    const id = setInterval(() => {
      if (document.visibilityState === "visible") router.refresh();
    }, 60_000);
    return () => clearInterval(id);
  }, [live, router]);

  const { callWall, putWall, flip } = state.levels;
  const negative = state.net < 0;

  return (
    <div className="space-y-5">
      <div className="flex flex-wrap items-center gap-3">
        <nav aria-label="Expiry scope" className="flex gap-1 rounded-full border border-line p-1">
          {SCOPES.map((s) => (
            <Link
              key={s.id}
              href={`/investments/options/gamma?ticker=${encodeURIComponent(ticker)}&scope=${s.id}`}
              aria-current={s.id === scope ? "page" : undefined}
              className={`rounded-full px-3 py-1.5 text-sm transition-colors ${
                s.id === scope
                  ? "bg-[var(--jade)] font-semibold text-[var(--on-jade)]"
                  : "text-[var(--muted)] hover:text-[var(--paper)]"
              }`}
            >
              {s.label}
            </Link>
          ))}
        </nav>
        <p className="text-xs text-[var(--muted)]" suppressHydrationWarning>
          {state.expiries.length === 1
            ? `Expiry ${state.expiries[0]}`
            : `${state.expiries.length} expiries`}{" "}
          · as of {clock(asOf)} · feed delayed 15 min
        </p>
        {!live && (
          <p className="rounded-full border border-dashed border-[var(--brass-dim)] px-3 py-1 text-xs text-[var(--brass)]">
            Live chain unavailable. Showing the last recorded snapshot.
          </p>
        )}
      </div>

      <div className="flex flex-wrap items-start gap-5">
        <Card className="min-w-0 flex-[999_1_560px] space-y-4 p-5">
          <LevelTiles state={state} />
          <PriceChart bars={bars} state={state} />
        </Card>

        <div className="flex min-w-0 flex-[1_1_560px] flex-col gap-5">
          <Card className="flex flex-wrap items-center gap-5 p-5">
            <div className="flex-[1_1_170px]">
              <p className="eyebrow">Net dealer gamma</p>
              <p className={`mt-1 font-display text-4xl leading-none ${tone(state.net)}`}>
                {formatSignedGamma(state.net)}
              </p>
              <p className="mt-1.5 text-sm text-[var(--muted)]">
                per 1% move · {negative ? "dealers amplify moves" : "dealers dampen moves"}
              </p>
            </div>
            <div className="mono flex-[2_1_240px] space-y-2.5 text-xs">
              <SideBar label="Calls" value={state.call} max={Math.max(state.call, state.put)} color="var(--jade)" />
              <SideBar label="Puts" value={state.put} max={Math.max(state.call, state.put)} color="var(--coral)" />
            </div>
          </Card>

          <Card className="space-y-3 p-5">
            <div className="flex flex-wrap items-baseline justify-between gap-3">
              <h2 className="text-sm font-semibold">Net gamma today</h2>
              <p className="text-xs text-[var(--muted)]" suppressHydrationWarning>
                {session.length > 0
                  ? `${session.length} snapshot${session.length === 1 ? "" : "s"} since ${clock(session[0].t)}`
                  : "Nothing recorded yet"}
              </p>
            </div>
            <NetLine session={session} />
          </Card>

          <Card className="space-y-3 p-5">
            <div className="flex flex-wrap items-baseline justify-between gap-3">
              <h2 className="text-sm font-semibold">Gamma by strike</h2>
              {held.length > 0 && (
                <p className="flex items-center gap-1.5 text-xs text-[var(--muted)]">
                  <span className="h-2 w-2 rounded-full bg-[var(--brass)]" />
                  strikes where you hold contracts
                </p>
              )}
            </div>
            <Ladder
              rows={state.rows}
              spot={state.spot}
              callWall={callWall}
              putWall={putWall}
              change15={change15}
              change1h={change1h}
              held={held}
            />
            <p className="text-xs text-[var(--muted)]">
              Dollar gamma per 1% move. Dealers are assumed short calls and long puts.
              {flip == null ? " Net gamma does not change sign across this chain." : ""}
            </p>
          </Card>
        </div>
      </div>
    </div>
  );
}

function SideBar({ label, value, max, color }: { label: string; value: number; max: number; color: string }) {
  return (
    <div className="flex items-center gap-2.5">
      <span className="w-11 text-[var(--muted)]">{label}</span>
      <div className="h-2 flex-1 rounded bg-[var(--panel-2)]">
        <div className="h-full rounded" style={{ width: `${max > 0 ? (value / max) * 100 : 0}%`, background: color }} />
      </div>
      <span className="w-14 text-right">{formatGamma(value)}</span>
    </div>
  );
}

function LevelTiles({ state }: { state: GammaState }) {
  const { spot } = state;
  const { callWall, putWall, flip } = state.levels;
  const dist = (level: number | null) =>
    level == null
      ? "none in this chain"
      : `${Math.abs(level - spot).toFixed(1)} pts ${level >= spot ? "above" : "below"}`;
  const tiles = [
    { label: "Call wall", level: callWall, color: "var(--jade)" },
    { label: "Gamma flip", level: flip, color: "var(--brass)" },
    { label: "Put wall", level: putWall, color: "var(--coral)" },
  ];
  // Room to run is only meaningful while spot sits between the two walls.
  const between = callWall != null && putWall != null && putWall < spot && spot < callWall;

  return (
    <div className="flex flex-wrap items-stretch gap-3">
      {between && (
        <div className="flex flex-[1_1_210px] flex-col gap-1.5 rounded-xl bg-[var(--panel-2)] px-3.5 py-3">
          <p className="eyebrow">Room to run</p>
          <p className="flex items-baseline gap-2">
            <span className="font-display text-3xl leading-none">{(callWall - spot).toFixed(1)}</span>
            <span className="text-xs text-[var(--muted)]">pts up to the call wall</span>
          </p>
          <div className="flex h-1.5 overflow-hidden rounded bg-[var(--line)]">
            <div style={{ width: `${((spot - putWall) / (callWall - putWall)) * 100}%`, background: "var(--coral)" }} />
            <div className="w-0.5 bg-[var(--paper)]" />
            <div className="flex-1 bg-[var(--jade-deep)]" />
          </div>
          <p className="mono flex justify-between text-[11px] text-[var(--muted)]">
            <span>{strikeLabel(putWall)}</span>
            <span>{(spot - putWall).toFixed(1)} pts down</span>
            <span>{strikeLabel(callWall)}</span>
          </p>
        </div>
      )}
      {tiles.map((t) => (
        <div key={t.label} className="flex flex-[1_1_130px] flex-col gap-1 rounded-xl border border-line px-3.5 py-3">
          <p className="eyebrow flex items-center gap-1.5">
            <span className="h-0.5 w-2.5" style={{ background: t.color }} />
            {t.label}
          </p>
          <p className="mono text-xl">{t.level == null ? "n/a" : strikeLabel(Math.round(t.level * 100) / 100)}</p>
          <p className="text-xs text-[var(--muted)]">{dist(t.level)}</p>
        </div>
      ))}
    </div>
  );
}

function PriceChart({ bars, state }: { bars: DeskBar[]; state: GammaState }) {
  const model = useMemo(() => {
    if (bars.length === 0) return null;
    const { spot } = state;
    const levels = [
      { label: "Call wall", value: state.levels.callWall, color: "var(--jade)", dash: false },
      { label: "Gamma flip", value: state.levels.flip, color: "var(--brass)", dash: true },
      { label: "Put wall", value: state.levels.putWall, color: "var(--coral)", dash: false },
    ];
    let lo = Math.min(...bars.map((b) => b.low), spot);
    let hi = Math.max(...bars.map((b) => b.high), spot);
    // A level joins the scale only when it is near enough not to flatten the
    // candles; one further out is named in the tiles above instead.
    const reach = Math.max(hi - lo, spot * 0.004);
    const shown = levels.filter(
      (l): l is typeof l & { value: number } =>
        l.value != null && l.value >= lo - reach && l.value <= hi + reach,
    );
    for (const l of shown) {
      lo = Math.min(lo, l.value);
      hi = Math.max(hi, l.value);
    }
    const pad = (hi - lo) * 0.06 || 1;
    lo -= pad;
    hi += pad;
    const n = Math.max(bars.length, SESSION_BARS);
    const x = (i: number) => ((i + 0.5) / n) * 100;
    const y = (p: number) => ((hi - p) / (hi - lo)) * 100;
    const closes = bars.map((b) => b.close);
    const path = (vals: number[]) => vals.map((v, i) => `${i ? "L" : "M"}${x(i).toFixed(2)} ${y(v).toFixed(2)}`).join(" ");
    const step = [1, 2, 5, 10, 20, 25, 50, 100, 200, 500].find((s) => (hi - lo) / s <= 9) ?? 1000;
    const grid: number[] = [];
    for (let g = Math.ceil(lo / step) * step; g <= hi; g += step) grid.push(g);
    // The first bar's label would hang off the left edge, so ticks start an hour in.
    const ticks = bars.map((b, i) => ({ i, t: b.t })).filter((b) => b.i > 0 && b.i % 12 === 0);
    return { shown, x, y, n, grid, ticks, ema9: path(ema(closes, 9)), ema20: path(ema(closes, 20)) };
  }, [bars, state]);

  if (!model) {
    return (
      <p className="rounded-xl border border-dashed border-line p-6 text-sm text-[var(--muted)]">
        No 5-minute bars came back for this session, so the levels are listed above without a chart.
      </p>
    );
  }
  const { shown, x, y, n, grid, ticks, ema9, ema20 } = model;
  const last = bars[bars.length - 1];
  const bodyW = (100 / n) * 0.62;

  return (
    <div>
      <div className="mb-3 flex flex-wrap items-center gap-3.5 text-xs text-[var(--muted)]">
        <span className="font-semibold text-[var(--paper)]">5 min candles</span>
        <span className="flex items-center gap-1.5"><span className="h-0.5 w-3.5 bg-[var(--blue)]" />EMA 9</span>
        <span className="flex items-center gap-1.5"><span className="h-0.5 w-3.5 bg-[var(--brass)]" />EMA 20</span>
        <span className="mono ml-auto">
          O {price(last.open)} H {price(last.high)} L {price(last.low)} C {price(last.close)}
        </span>
      </div>
      <div className="flex">
        <div className="relative h-[460px] min-w-0 flex-1 border-y border-[var(--chart-grid)]">
          <svg
            viewBox="0 0 100 100"
            preserveAspectRatio="none"
            className="absolute inset-0 h-full w-full"
            role="img"
            aria-label={`Five-minute candles for the session with ${shown.map((l) => l.label.toLowerCase()).join(", ")} marked`}
          >
            {grid.map((g) => (
              <line key={g} x1="0" x2="100" y1={y(g)} y2={y(g)} stroke="var(--chart-grid)" strokeWidth="1" vectorEffect="non-scaling-stroke" />
            ))}
            {bars.map((b, i) => {
              const up = b.close >= b.open;
              const color = up ? "var(--jade)" : "var(--coral)";
              const top = y(Math.max(b.open, b.close));
              const h = Math.max(y(Math.min(b.open, b.close)) - top, 0.25);
              return (
                <g key={b.t}>
                  <line x1={x(i)} x2={x(i)} y1={y(b.high)} y2={y(b.low)} stroke={color} strokeWidth="1" vectorEffect="non-scaling-stroke" />
                  <rect x={x(i) - bodyW / 2} y={top} width={bodyW} height={h} fill={color} />
                </g>
              );
            })}
            <path d={ema20} fill="none" stroke="var(--brass)" strokeWidth="1.5" vectorEffect="non-scaling-stroke" />
            <path d={ema9} fill="none" stroke="var(--blue)" strokeWidth="1.5" vectorEffect="non-scaling-stroke" />
            {shown.map((l) => (
              <line key={l.label} x1="0" x2="100" y1={y(l.value)} y2={y(l.value)} stroke={l.color} strokeWidth="1.5" strokeDasharray={l.dash ? "6 5" : undefined} vectorEffect="non-scaling-stroke" />
            ))}
            <line x1="0" x2="100" y1={y(state.spot)} y2={y(state.spot)} stroke="var(--paper)" strokeWidth="1" strokeDasharray="1 3" vectorEffect="non-scaling-stroke" />
          </svg>
          {shown.map((l) => (
            <span
              key={l.label}
              className="absolute left-2.5 -translate-y-1/2 whitespace-nowrap rounded-md border bg-[var(--ink)] px-2 py-0.5 text-[11px] font-semibold"
              style={{ top: `${y(l.value)}%`, borderColor: l.color, color: l.color }}
            >
              {l.label}
            </span>
          ))}
        </div>
        <div className="mono relative h-[460px] w-[70px] flex-none text-[11px]">
          {grid.map((g) => (
            <span key={g} className="absolute left-2.5 -translate-y-1/2 text-[var(--muted)]" style={{ top: `${y(g)}%` }}>
              {strikeLabel(g)}
            </span>
          ))}
          {shown.map((l) => (
            <span key={l.label} className="absolute left-1 -translate-y-1/2 rounded px-1.5 py-0.5 text-[var(--ink)]" style={{ top: `${y(l.value)}%`, background: l.color }}>
              {l.value.toFixed(1)}
            </span>
          ))}
          <span className="absolute left-1 -translate-y-1/2 rounded bg-[var(--paper)] px-1.5 py-0.5 text-[var(--ink)]" style={{ top: `${y(state.spot)}%` }}>
            {state.spot.toFixed(1)}
          </span>
        </div>
      </div>
      <div className="mono relative mr-[70px] h-5 pt-1 text-[11px] text-[var(--muted)]">
        {ticks.map((t) => (
          <span key={t.t} className="absolute -translate-x-1/2 whitespace-nowrap" style={{ left: `${x(t.i)}%` }} suppressHydrationWarning>
            {clock(t.t)}
          </span>
        ))}
      </div>
    </div>
  );
}

function NetLine({ session }: { session: NetPoint[] }) {
  if (session.length < 2) {
    return (
      <p className="rounded-xl border border-dashed border-line p-4 text-sm text-[var(--muted)]">
        {session.length === 0
          ? "No snapshot has been recorded for this session."
          : "One snapshot so far. The line draws once a second one lands, five minutes after the first."}{" "}
        Opening this desk starts recording, and it keeps going until the close.
      </p>
    );
  }
  const t0 = session[0].t;
  const span = Math.max(session[session.length - 1].t - t0, 6.75 * 3_600_000);
  const max = Math.max(...session.map((s) => Math.abs(s.net))) * 1.1 || 1;
  const d = session
    .map((s, i) => `${i ? "L" : "M"}${(((s.t - t0) / span) * 100).toFixed(2)} ${(((max - s.net) / (2 * max)) * 100).toFixed(2)}`)
    .join(" ");
  const first = session[0].net;
  const last = session[session.length - 1].net;
  return (
    <div className="flex">
      <div className="relative h-28 min-w-0 flex-1">
        <div className="absolute inset-x-0 top-1/2 border-t border-dashed border-[var(--line-strong)]" />
        <svg
          viewBox="0 0 100 100"
          preserveAspectRatio="none"
          className="absolute inset-0 h-full w-full"
          role="img"
          aria-label={`Net gamma through the session, from ${formatSignedGamma(first)} to ${formatSignedGamma(last)}`}
        >
          <path d={d} fill="none" stroke="var(--paper)" strokeWidth="1.5" vectorEffect="non-scaling-stroke" />
        </svg>
      </div>
      <div className="mono flex w-16 flex-none flex-col justify-between text-right text-[11px] text-[var(--muted)]">
        <span>+{formatGamma(max)}</span>
        <span>0</span>
        <span>−{formatGamma(max)}</span>
      </div>
    </div>
  );
}

const GRID = "grid grid-cols-[minmax(0,1fr)_84px_minmax(0,1fr)_64px_56px_56px] items-center gap-2";

function Ladder({
  rows,
  spot,
  callWall,
  putWall,
  change15,
  change1h,
  held,
}: {
  rows: GammaRow[];
  spot: number;
  callWall: number | null;
  putWall: number | null;
  change15: Record<string, number> | null;
  change1h: Record<string, number> | null;
  held: HeldStrike[];
}) {
  const shown = ladderWindow(rows, spot, LADDER_SIDE);
  const max = Math.max(...shown.map((r) => Math.max(r.call, r.put)), 1);
  const heldAt = (strike: number) => held.filter((h) => h.strike === strike);
  const delta = (map: Record<string, number> | null, strike: number) => {
    const v = map?.[String(strike)];
    if (v == null) return <span className="text-right text-[var(--muted)]">–</span>;
    return <span className={`text-right ${tone(v)}`}>{formatSignedGamma(v)}</span>;
  };

  return (
    <div className="overflow-x-auto">
      <div className="mono min-w-[500px] text-xs" role="table" aria-label="Gamma by strike">
        <div className={`${GRID} eyebrow px-2 pb-2`} role="row">
          <span className="text-right" role="columnheader">Call gamma</span>
          <span className="text-center" role="columnheader">Strike</span>
          <span role="columnheader">Put gamma</span>
          <span className="text-right" role="columnheader">Net</span>
          <span className="text-right" role="columnheader">15m</span>
          <span className="text-right" role="columnheader">1h</span>
        </div>
        {shown.map((r, i) => {
          const wall = r.strike === callWall || r.strike === putWall;
          const mine = heldAt(r.strike);
          const next = shown[i + 1];
          return (
            <div key={r.strike}>
              <div className={`${GRID} rounded-lg px-2 py-1 ${wall ? "bg-[var(--panel-2)]" : ""}`} role="row">
                <span className="flex items-center gap-2" role="cell">
                  <span className="w-12 text-right text-[var(--muted)]">{formatGamma(r.call)}</span>
                  <span className="flex h-3 flex-1 justify-end">
                    <span className="rounded-l-sm bg-[var(--jade)]" style={{ width: `${(r.call / max) * 100}%` }} />
                  </span>
                </span>
                <span
                  className={`flex items-center justify-center gap-1.5 ${wall ? "text-[var(--paper)]" : "text-[var(--muted)]"}`}
                  role="cell"
                  title={mine.map((h) => `${h.contracts > 0 ? "+" : ""}${h.contracts} ${h.right} ${h.expiry}`).join(", ") || undefined}
                >
                  <span className={`h-2 w-2 rounded-full ${mine.length ? "bg-[var(--brass)]" : ""}`} />
                  {strikeLabel(r.strike)}
                  {mine.length > 0 && <span className="sr-only"> (you hold contracts here)</span>}
                </span>
                <span className="flex items-center gap-2" role="cell">
                  <span className="flex h-3 flex-1">
                    <span className="rounded-r-sm bg-[var(--coral)]" style={{ width: `${(r.put / max) * 100}%` }} />
                  </span>
                  <span className="w-12 text-[var(--muted)]">{formatGamma(r.put)}</span>
                </span>
                <span className={`text-right ${tone(r.net)}`} role="cell">{formatSignedGamma(r.net)}</span>
                {delta(change15, r.strike)}
                {delta(change1h, r.strike)}
              </div>
              {next && r.strike > spot && next.strike <= spot && (
                <div className="flex items-center gap-2 px-2 py-0.5">
                  <span className="flex-1 border-t border-dotted border-[var(--paper)]" />
                  <span className="rounded bg-[var(--paper)] px-2 py-0.5 text-[11px] text-[var(--ink)]">spot {price(spot)}</span>
                  <span className="flex-1 border-t border-dotted border-[var(--paper)]" />
                </div>
              )}
            </div>
          );
        })}
      </div>
    </div>
  );
}
