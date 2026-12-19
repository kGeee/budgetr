/**
 * Money and date parsing for bank exports — pure, no DB.
 *
 * Bank and budgeting-app exports are far messier than broker files: currency
 * prefixes ("kr 30,00", "-€197,44"), comma decimals, "(12.50)" negatives,
 * trailing CR/DR markers, and dates in whatever order the user's locale uses.
 * Everything here returns null rather than guessing when a value can't be read,
 * so the caller can skip the row and count it.
 */

export type DecimalMark = "." | "," | "auto";

/**
 * Parse a money string to a signed number. `decimal` forces the decimal mark;
 * "auto" infers it per value (last of "." / "," wins when both appear; a lone
 * "," followed by exactly 1–2 digits is a decimal comma).
 */
export function parseAmount(raw: string | null | undefined, decimal: DecimalMark = "auto"): number | null {
  if (raw == null) return null;
  let s = String(raw).trim();
  if (!s || s === "-" || s === "--" || /^n\/?a$/i.test(s)) return null;

  let sign = 1;
  if (/^\(.*\)$/.test(s)) {
    sign = -1;
    s = s.slice(1, -1).trim();
  }
  // Trailing CR / DR (credit / debit) markers some banks append.
  const crdr = s.match(/\s*(CR|DR)\.?$/i);
  if (crdr) {
    if (crdr[1].toUpperCase() === "DR") sign *= -1;
    s = s.slice(0, crdr.index).trim();
  }
  // Minus can sit before or after a currency symbol, or trail the number.
  if (/^[^\d]*-/.test(s) || /-$/.test(s)) sign *= -1;
  // Keep digits and separators only (drops $, €, kr, USD, spaces, +, -).
  s = s.replace(/[^\d.,']/g, "").replace(/'/g, "");
  if (!/\d/.test(s)) return null;

  const mark = decimal === "auto" ? inferDecimal(s) : decimal;
  if (mark === ",") s = s.replace(/\./g, "").replace(",", ".");
  else s = s.replace(/,/g, "");
  // Multiple dots left (e.g. "1.234.567" with mark "." misread) → not a number.
  if ((s.match(/\./g) ?? []).length > 1) {
    s = s.replace(/\.(?=.*\.)/g, "");
  }
  const n = Number(s);
  return Number.isFinite(n) ? sign * n : null;
}

function inferDecimal(s: string): "." | "," {
  const lastDot = s.lastIndexOf(".");
  const lastComma = s.lastIndexOf(",");
  if (lastDot >= 0 && lastComma >= 0) return lastComma > lastDot ? "," : ".";
  if (lastComma >= 0) {
    const tail = s.slice(lastComma + 1);
    const commas = (s.match(/,/g) ?? []).length;
    return commas === 1 && tail.length >= 1 && tail.length <= 2 ? "," : ".";
  }
  if (lastDot >= 0) {
    const dots = (s.match(/\./g) ?? []).length;
    // "1.234.567" is dot-grouped thousands; treat as comma-decimal (no decimals).
    if (dots > 1) return ",";
  }
  return ".";
}

/** Pick the decimal mark that reads a whole column consistently. */
export function detectDecimal(samples: (string | null | undefined)[]): "." | "," {
  let comma = 0;
  let dot = 0;
  for (const raw of samples) {
    if (!raw) continue;
    const s = raw.replace(/[^\d.,]/g, "");
    if (!s) continue;
    if (inferDecimal(s) === ",") comma++;
    else if (/[.]\d{1,2}$/.test(s)) dot++;
  }
  return comma > dot ? "," : ".";
}

// ── dates ────────────────────────────────────────────────────────────────────

export type DateOrder = "auto" | "ymd" | "mdy" | "dmy";

const MONTHS: Record<string, number> = {
  jan: 1, feb: 2, mar: 3, apr: 4, may: 5, jun: 6, jul: 7, aug: 8, sep: 9, sept: 9, oct: 10, nov: 11, dec: 12,
};

function pad(n: number): string {
  return String(n).padStart(2, "0");
}

function fullYear(y: string): number {
  const n = Number(y);
  if (y.length <= 2) return n > 70 ? 1900 + n : 2000 + n;
  return n;
}

function valid(y: number, m: number, d: number): string | null {
  if (!(y >= 1900 && y <= 2200 && m >= 1 && m <= 12 && d >= 1 && d <= 31)) return null;
  const dt = new Date(Date.UTC(y, m - 1, d));
  if (dt.getUTCMonth() !== m - 1) return null; // e.g. Feb 30
  return `${y}-${pad(m)}-${pad(d)}`;
}

/**
 * Parse a date to YYYY-MM-DD. Unambiguous forms (ISO, YYYYMMDD, month names)
 * always parse; numeric d/m/y forms follow `order` ("auto" = month first, the
 * US convention, unless the value itself rules that out).
 */
export function parseDateValue(raw: string | null | undefined, order: DateOrder = "auto"): string | null {
  if (!raw) return null;
  const s = String(raw).trim();
  if (!s) return null;
  let m: RegExpMatchArray | null;

  if ((m = s.match(/^(\d{4})[-/.](\d{1,2})[-/.](\d{1,2})/))) return valid(+m[1], +m[2], +m[3]);
  if ((m = s.match(/^(\d{4})(\d{2})(\d{2})(?:\d{6})?(?:\.\d+)?(?:\[.*\])?$/))) return valid(+m[1], +m[2], +m[3]);

  // "31 Jan 2024", "31-Jan-24"
  if ((m = s.match(/^(\d{1,2})[\s\-/.]+([A-Za-z]{3,9})\.?[\s\-/.,]+(\d{2,4})/))) {
    const mo = MONTHS[m[2].slice(0, 4).toLowerCase()] ?? MONTHS[m[2].slice(0, 3).toLowerCase()];
    return mo ? valid(fullYear(m[3]), mo, +m[1]) : null;
  }
  // "Jan 31, 2024", "January 31 2024"
  if ((m = s.match(/^([A-Za-z]{3,9})\.?\s+(\d{1,2}),?\s+(\d{2,4})/))) {
    const mo = MONTHS[m[1].slice(0, 4).toLowerCase()] ?? MONTHS[m[1].slice(0, 3).toLowerCase()];
    return mo ? valid(fullYear(m[3]), mo, +m[2]) : null;
  }

  if ((m = s.match(/^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})/))) {
    const a = +m[1];
    const b = +m[2];
    const y = fullYear(m[3]);
    if (order === "dmy") return valid(y, b, a);
    if (order === "mdy") return valid(y, a, b);
    if (order === "ymd") return null;
    // auto: month first unless the first part can't be a month.
    return a > 12 ? valid(y, b, a) : valid(y, a, b);
  }
  return null;
}

/**
 * Infer day/month order for a column of numeric dates. Returns "dmy" when any
 * value's first part exceeds 12, "mdy" when any second part does, and "mdy" with
 * `ambiguous: true` when nothing settles it (every day was ≤ 12).
 */
export function detectDateOrder(samples: (string | null | undefined)[]): { order: DateOrder; ambiguous: boolean } {
  let firstBig = false;
  let secondBig = false;
  let numeric = false;
  for (const raw of samples) {
    const m = String(raw ?? "").trim().match(/^(\d{1,2})[-/.](\d{1,2})[-/.](\d{2,4})/);
    if (!m) continue;
    numeric = true;
    if (+m[1] > 12) firstBig = true;
    if (+m[2] > 12) secondBig = true;
  }
  if (!numeric) return { order: "auto", ambiguous: false };
  if (firstBig && !secondBig) return { order: "dmy", ambiguous: false };
  if (secondBig && !firstBig) return { order: "mdy", ambiguous: false };
  return { order: "mdy", ambiguous: !firstBig && !secondBig };
}
