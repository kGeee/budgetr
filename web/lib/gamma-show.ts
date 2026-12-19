/**
 * Turns one recorded gamma snapshot into a show for the social slideshow
 * generator (marketing/social/index.html). Pure: the export script owns the
 * database and the file write, this owns the words and the markup.
 *
 * The slides use the generator's existing classes (`k`, `h`, `s`, `big`,
 * `rows`/`row`, `note`), so a gamma show renders with the same type and
 * spacing as every hand-written one. Every figure comes from the snapshot;
 * a slide whose data is missing is left out rather than filled in.
 */

import {
  formatGamma,
  formatSignedGamma,
  ladderChange,
  type GammaRow,
  type GammaState,
} from "@/lib/quant/gamma-desk";

export type ShowSlide = { c: "dark" | "paper"; html: string };

export type Show = {
  id: string;
  title: string;
  angle: string;
  caption: string;
  tags: string;
  slides: ShowSlide[];
};

export type GammaShowInput = {
  ticker: string;
  /** Session date, YYYY-MM-DD. */
  date: string;
  /** How the snapshot's time reads on a slide, e.g. "1:15 PM PST". */
  timeLabel: string;
  at: GammaState;
  /** The snapshot `windowMinutes` earlier, when one was recorded. */
  before?: { state: GammaState; timeLabel: string } | null;
  windowMinutes: number;
};

const num = (v: number, digits = 0) =>
  v.toLocaleString("en-US", { minimumFractionDigits: digits, maximumFractionDigits: digits });
/** Strikes print whole unless the chain really lists a fractional one. */
const strike = (v: number) => num(v, Number.isInteger(v) ? 0 : 2);
const points = (v: number) => `${v >= 0 ? "+" : "−"}${Math.abs(v).toFixed(0)}`;

function rowsHtml(rows: [string, string, string, boolean?][]): string {
  return `<div class="rows">${rows
    .map(
      ([a, b, c, flag]) =>
        `<div class="row${flag ? " flag" : ""}"><span>${a}</span><span>${b}</span><span>${c}</span></div>`,
    )
    .join("")}</div>`;
}

/** The `count` strikes carrying the most gamma on either side, highest strike first. */
export function heaviestStrikes(rows: GammaRow[], count: number): GammaRow[] {
  return [...rows]
    .sort((a, b) => Math.max(b.call, b.put) - Math.max(a.call, a.put))
    .slice(0, count)
    .sort((a, b) => b.strike - a.strike);
}

export function buildGammaShow(input: GammaShowInput): Show {
  const { ticker, date, timeLabel, at, before, windowMinutes } = input;
  const { callWall, putWall, flip } = at.levels;
  const short = at.net < 0;
  const slides: ShowSlide[] = [];

  slides.push({
    c: "dark",
    html:
      `<div class="k">${ticker} · ${date} · ${timeLabel}</div>` +
      `<div class="h">Dealers are <em>${short ? "short" : "long"} gamma</em></div>` +
      `<div class="s">${short ? "Their hedging adds to a move." : "Their hedging leans against a move."}</div>`,
  });

  slides.push({
    c: "dark",
    html:
      `<div class="k">net dealer gamma · per 1% move</div>` +
      `<div class="big"${short ? ' style="color:#f0897b"' : ""}>${formatSignedGamma(at.net)}</div>` +
      `<div class="s">Calls <b>${formatGamma(at.call)}</b> against puts <b>${formatGamma(at.put)}</b>.</div>`,
  });

  const levels: { label: string; value: number; flag?: boolean }[] = [];
  if (callWall != null) levels.push({ label: "Call wall", value: callWall });
  if (flip != null) levels.push({ label: "Gamma flip", value: flip });
  if (putWall != null) levels.push({ label: "Put wall", value: putWall });
  if (levels.length > 0) {
    levels.push({ label: "Spot", value: at.spot, flag: true });
    levels.sort((a, b) => b.value - a.value);
    slides.push({
      c: "dark",
      html:
        `<div class="k">the levels</div>` +
        rowsHtml(
          levels.map((l) => [
            l.flag ? "" : points(l.value - at.spot),
            l.label,
            num(l.value, l.flag ? 2 : Number.isInteger(l.value) ? 0 : 1),
            l.flag,
          ]),
        ) +
        `<div class="note">Left column is points from spot.</div>`,
    });
  }

  const heavy = heaviestStrikes(at.rows, 5);
  if (heavy.length > 0) {
    slides.push({
      c: "paper",
      html:
        `<div class="k">where the gamma sits</div>` +
        rowsHtml(
          heavy.map((r) => [
            strike(r.strike),
            `C ${formatGamma(r.call)} · P ${formatGamma(r.put)}`,
            formatSignedGamma(r.net),
            r.strike === callWall || r.strike === putWall,
          ]),
        ) +
        `<div class="note">Highlighted rows are the call and put walls.</div>`,
    });
  }

  if (before) {
    const moved = at.net - before.state.net;
    const changes = [...ladderChange(at.rows, before.state.rows).entries()].sort(
      (a, b) => Math.abs(b[1]) - Math.abs(a[1]),
    );
    const top = changes[0];
    slides.push({
      c: "dark",
      html:
        `<div class="h sm">In ${windowMinutes} minutes, net gamma moved <em>${formatSignedGamma(moved)}</em></div>` +
        `<div class="s">From <b>${formatSignedGamma(before.state.net)}</b> at ${before.timeLabel} to <b>${formatSignedGamma(at.net)}</b> at ${timeLabel}.` +
        (top && top[1] !== 0
          ? ` The biggest shift was at the <b>${strike(top[0])}</b> strike: ${formatSignedGamma(top[1])}.`
          : "") +
        `</div>`,
    });
  }

  slides.push({
    c: "dark",
    html:
      `<div class="h sm">How to read it</div>` +
      `<div class="s">Dollar gamma per 1% move, from indicative prices that may be delayed. It assumes dealers are <b>short calls and long puts</b>, which is a convention and can be wrong. Not advice.</div>`,
  });

  return {
    id: `gamma-${ticker.toLowerCase()}-${date}`,
    title: `${ticker} gamma`,
    angle: `${date} · ${timeLabel}`,
    caption:
      `${ticker} dealer gamma at ${timeLabel} on ${date}: net ${formatSignedGamma(at.net)} per 1% move` +
      (callWall != null && putWall != null
        ? `, call wall ${strike(callWall)}, put wall ${strike(putWall)}.`
        : ".") +
      `\n\nDelayed data and a modelling convention, not advice.`,
    tags: `#${ticker.toLowerCase()} #gammaexposure #0dte #optionstrading #stocktok`,
    slides,
  };
}

/** The file the generator loads: appends the shows to `window.EXTRA_SHOWS`. */
export function showScript(shows: Show[]): string {
  return (
    `// Written by web/scripts/export-gamma-show.ts. Regenerated on every export.\n` +
    `window.EXTRA_SHOWS = (window.EXTRA_SHOWS || []).concat(${JSON.stringify(shows, null, 2)});\n`
  );
}
