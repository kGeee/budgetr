// Shared wire contracts for the budgetr companion (spec §4).
//
// These types are the single source of truth for everything crossing the
// relay. Do not redefine them in any other package — import them from
// @budgetr/core. The relay never imports them except in tests; it treats
// payloads as opaque ciphertext.
//
// Invariants (enforced by buildSummary + validate.ts, tested in test/):
//   1. Money is integer cents. No float ever reaches a contract.
//   2. Summary is derived and lossy by design — lots, cost basis, and full
//      transaction history must be unreconstructable from it. This is a
//      security property, not a nicety.
//   3. Ops are intents, not state.
//   4. Ids are stable; the same op id applied twice is a no-op.
//   5. Versioned: a reader seeing a higher `v` than it knows must refuse
//      gracefully, never crash or partially parse.
//
// All timestamps are unix SECONDS (UTC). Format for display only at the view
// layer.

// ── Format version. Bump on any breaking change to Summary/Outbox. ──
export const SUMMARY_VERSION = 2;
export const OUTBOX_VERSION = 3;
/**
 * The oldest outbox a current desktop still applies. v3 only added `addPerson`;
 * a phone sends v2 for batches without it, so a desktop that predates v3 keeps
 * applying ordinary edits and only refuses the batches it truly can't read.
 */
export const MIN_OUTBOX_VERSION = 2;

/** The lowest OutboxBatch.v that can carry these ops. */
export function outboxVersionFor(ops: readonly Pick<Op, 'kind'>[]): number {
  return ops.some((o) => o.kind === 'addPerson') ? OUTBOX_VERSION : MIN_OUTBOX_VERSION;
}

// ── Desktop → Phone ────────────────────────────────────────────────

export interface Summary {
  v: number; // === SUMMARY_VERSION at write time
  asOf: number; // unix seconds, when the desktop generated this
  appliedOpIds: string[]; // op ids the desktop has applied (bounded: last 200).
  // The phone uses this to clear its local outbox.
  netWorth: {
    cents: number;
    spark: SparkPoint[]; // ascending by day; ~90 points
  };
  accounts: AccountSummary[];
  budgets: BudgetSummary[];
  recent: TxnSummary[]; // most-recent first; ~40 items
  // Every transaction from the first day of last month to now, most recent
  // first — so the phone can show two whole months rather than the last forty
  // rows. `recent` stays as it was for phones that predate this; a phone that
  // knows `ledger` reads it instead. Capped at MAX_LEDGER_TXNS.
  ledger?: TxnSummary[];
  positions: PositionSummary[]; // descending by value
  alerts: AlertSummary[];
  investments?: InvestmentsSummary; // optional: older writers simply omit it
  // Daily spending totals (positive cents per day, days with no spend absent),
  // ascending, ≤ MAX_SPARK_POINTS. Backs the Budgets/Activity charts.
  spendByDay?: SparkPoint[];
  // The budget month's daily spend across BUDGETED categories only — what the
  // desktop's Budgets pace line plots, so an unbudgeted category (rent with no
  // envelope) never counts against the budget on the phone either. Optional.
  budgetSpendByDay?: SparkPoint[];
  // The same series with fixed budgets left out — what the desktop's "Flexible
  // pace" line plots. Present only when at least one budget is fixed; without
  // it the phone paces against budgetSpendByDay as before.
  flexibleSpendByDay?: SparkPoint[];
  // The unit price each position was valued at when this was published, so the
  // phone can move a value with the market between syncs:
  //   live value = cents × live price ÷ (micros / 1e6).
  // Only positions that are purely units of one quoted symbol appear — never
  // one with option legs or a fixed-value holding folded in. It sits beside
  // `positions` rather than on them because the position validator is strict,
  // and an older phone would reject a summary carrying a key it doesn't know.
  // It reveals nothing new: value and quantity are already on the wire.
  positionPx?: PositionPx[];
  // Active categories in the desktop's display order; ≤ MAX_CATEGORIES.
  categories?: CategoryInfo[];
  // ── v2: shared expenses ──────────────────────────────────────────
  // People you split with, and what each of them nets out to. Optional so a
  // v2 phone against a v1-shaped payload degrades to an empty tab rather than
  // failing validation.
  people?: PersonSummary[]; // ≤ MAX_PEOPLE
  shared?: SharedExpenseSummary[]; // most recent first; ≤ MAX_SHARED
  // Repayments the desktop believes it has spotted (a Venmo inflow matching an
  // outstanding share), for one-tap confirmation on the phone.
  settleSuggestions?: SettleSuggestionSummary[]; // ≤ MAX_SETTLE_SUGGESTIONS
  /**
   * Answers to `scanReceipt` ops, keyed by the op id that asked. The phone
   * cannot read a receipt itself, so this is how the Mac replies — on the next
   * poll, which is why the phone's scan UI is built around waiting rather than
   * pretending to be instant.
   */
  scans?: ScanResultSummary[]; // ≤ MAX_SCAN_RESULTS
  /**
   * The newest OutboxBatch.v this desktop applies. A phone sends ops that need
   * a newer outbox only when this says the desktop reads them, and holds them
   * otherwise. Absent = a desktop from before the field, which reads v2 only.
   */
  outboxVersion?: number;
  /**
   * Year / quarter "in review" stories, newest first; ≤ MAX_RECAPS. Each is a
   * finished set of display figures the desktop worked out from the whole
   * ledger — the phone only lays them out. Optional: older desktops omit it.
   */
  recaps?: RecapSummary[];
  /**
   * Dealer gamma for the nearest expiry of the symbols last opened on the
   * desktop's Gamma desk, newest first; ≤ MAX_GAMMA. Market-wide figures worked
   * out from the public chain — nothing about your own legs rides along.
   * Optional: older desktops, and ones that never opened the desk, omit it.
   */
  gamma?: GammaSummary[];
}

/**
 * One symbol's nearest-expiry gamma. Prices are cents; gamma figures are whole
 * dollars of dealer exposure per 1% move, signed (calls +, puts −).
 */
export interface GammaSummary {
  ticker: string;
  asOf: number; // unix seconds of the snapshot this was read from
  expiries: string[]; // YYYY-MM-DD the scope resolved to; ≤ MAX_GAMMA_EXPIRIES
  spot: number; // cents
  call: number;
  put: number;
  net: number;
  callWall?: number; // cents
  putWall?: number; // cents
  flip?: number; // cents
  rows: GammaStrike[]; // ascending by strike, centred on spot; ≤ MAX_GAMMA_ROWS
  session: GammaPoint[]; // net through the session, ascending; ≤ MAX_GAMMA_POINTS
}

export interface GammaStrike {
  strike: number; // cents
  call: number;
  put: number;
  net: number;
}

export interface GammaPoint {
  t: number; // unix seconds
  net: number;
  spot: number; // cents
}

/** One period's recap. Percentages travel as basis points (integers). */
export interface RecapSummary {
  key: string; // "2026" | "2026-Q4"
  label: string; // "2026" | "Q4 2026"
  kind: 'year' | 'quarter';
  from: number; // unix seconds (day) — the part of the period the ledger covers
  to: number;
  days: number;
  inProgress: boolean;
  spentCents: number;
  earnedCents: number;
  txCount: number;
  accountsCount: number;
  /** Share of income kept, basis points; absent with no income recorded. */
  savingsBp?: number;
  months: RecapMonth[]; // ascending; ≤ MAX_RECAP_MONTHS
  /** The heaviest spending day. */
  biggestDay?: SparkPoint;
  categories: RecapRow[]; // descending; ≤ MAX_RECAP_ROWS, tail folded into one line
  merchants: RecapRow[]; // descending; ≤ MAX_RECAP_ROWS
  /** Against the prior period; absent when that period has no spending. */
  change?: {
    prevLabel: string;
    prevCents: number;
    deltaCents: number; // signed: positive = spent more
    movers: RecapRow[]; // signed cents, biggest swing first; ≤ MAX_RECAP_ROWS
  };
  portfolio?: {
    bp: number; // time-weighted return over the window
    spyBp?: number; // S&P 500 over the same dates
    best?: { symbol: string; bp: number };
    worst?: { symbol: string; bp: number };
    dividendsCents: number;
    optionsClosed: number;
    optionsWins: number;
    buys: number;
    sells: number;
    series: RecapReturnPoint[]; // ascending; ≤ MAX_RECAP_POINTS
  };
  netWorth?: {
    startCents: number;
    endCents: number;
    spark: SparkPoint[]; // ascending; ≤ MAX_RECAP_POINTS
    /** The largest round figure crossed, and the day it happened. */
    milestone?: SparkPoint;
  };
  persona: { title: string; line: string };
}

export interface RecapMonth {
  m: string; // "2026-09"
  spentCents: number;
  earnedCents: number;
}

export interface RecapRow {
  name: string;
  cents: number;
  /** Purchases, for merchants. */
  count?: number;
}

export interface RecapReturnPoint {
  d: number; // unix seconds (day)
  bp: number; // cumulative return since the window opened
  spyBp?: number;
}

export interface ScanResultSummary {
  /** The ScanReceiptOp.id this answers. */
  opId: string;
  txnId: string;
  ts: number;
  /** Parsed receipt as JSON (a ParsedReceipt), when the read succeeded. */
  receiptJson?: string | null;
  /** Why it failed, in the user's terms, when it didn't. */
  error?: string | null;
}

export interface PersonSummary {
  id: string;
  name: string;
  /** Hex, desktop-assigned, so both clients colour a person identically. */
  color?: string | null;
  /**
   * Net position, signed: positive = they owe you. Already netted against
   * settlements on the desktop; the phone never recomputes a balance.
   */
  cents: number;
  /** Unsettled bills they appear on. */
  openCount: number;
  /** Last settlement, unix seconds — null if you have never squared up. */
  lastSettledAt?: number | null;
  /**
   * Free text as entered on the desktop — usually a Venmo @handle, sometimes a
   * phone or email. Lets the phone open a prefilled Venmo request. Display and
   * deep-link only; never matched against transactions.
   */
  handle?: string | null;
}

export interface SharedExpenseSummary {
  /** The shared-expense row id, not the transaction's. */
  id: string;
  txnId: string;
  ts: number;
  merchant: string;
  /** The whole bill, positive cents. */
  cents: number;
  /** Your own slice of it. */
  myCents: number;
  shares: { personId: string; cents: number }[];
  /** True when this split was built from a receipt, for the "by item" chip. */
  itemized: boolean;
  note?: string | null;
}

export interface SettleSuggestionSummary {
  /** The inflow transaction that looks like a repayment. */
  txnId: string;
  personId: string;
  ts: number;
  cents: number;
  /** Pre-rendered on the desktop, e.g. "Venmo · matches their Ippudo share". */
  detail: string;
}

export interface SparkPoint {
  d: number; // unix seconds (day)
  cents: number;
}

export type AccountKind = 'depository' | 'credit' | 'investment' | 'loan' | 'other';

export interface AccountSummary {
  id: string;
  name: string;
  kind: AccountKind;
  cents: number; // signed; liabilities negative
}

export type BudgetState = 'ok' | 'warn' | 'over';

export interface BudgetSummary {
  category: string; // stable category key, matches TxnSummary.category
  spentCents: number;
  limitCents: number;
  state: BudgetState; // desktop computes; phone never recomputes pace
  // A fixed cost (rent, a loan payment): lands in one charge, so it is judged
  // as paid-or-not rather than against an even pace. Present only when true —
  // an older phone ignores it, an older desktop never sends it.
  fixed?: boolean;
}

export interface PositionPx {
  symbol: string; // matches PositionSummary.symbol
  micros: number; // unit price × 1e6, integer — cents are too coarse for crypto
}

export interface TxnSummary {
  id: string; // stable desktop txn id
  ts: number; // unix seconds
  merchant: string;
  cents: number; // signed; outflow negative
  category: string; // current category key
  pending: boolean;
}

export interface PositionSummary {
  symbol: string;
  cents: number; // current market value
  // Optional pre-rendered display fields (all computed on the desktop):
  name?: string; // security name, e.g. "SPDR S&P 500 ETF Trust"
  dayBp?: number; // day move in basis points, signed int (+82 = +0.82%)
  pnlCents?: number; // unrealized P&L, signed — a conscious, pre-rendered
  // output (reveals aggregate basis for THIS position; per-lot detail stays home)
  qtyLabel?: string; // pre-rendered quantity, e.g. "46" or "17,919.28"
  sector?: string; // assigned sector display name
  // NOTE: still no per-lot data, no greeks, no raw basis fields — the strict
  // validator rejects anything beyond the keys above.
}

// ── Investments (optional Summary extension — added post-v1, no bump) ──
// Everything here is derived and lossy: market values, sector buckets, and
// PRE-RENDERED strategy labels. maxProfit / maxLoss / breakevens / payoff
// legs are basis-derived on the desktop and MUST NOT cross the wire —
// validators are strict-keyed on these shapes to enforce that.

export interface SectorSlice {
  sector: string; // display name, e.g. "Technology", "Other", "Unclassified"
  cents: number; // current market value in this bucket
}

/** One vertex of the expiry payoff polyline (piecewise linear between them). */
export interface PayoffVertex {
  p: number; // underlying price, cents
  pnl: number; // P&L at expiry at that price, cents (signed)
}

export interface StrategySummary {
  id: string; // stable slug, e.g. "AAPL:2026-08-21:bull-call-spread"
  underlying: string; // ticker
  label: string; // pre-rendered, e.g. "Bull call spread"
  detail: string; // pre-rendered, e.g. "$430 / $450 · Aug 21 '26"
  expiry: number; // unix seconds — drives "topical" ordering + DTE display
  cents: number; // current market value of the structure (signed)
  // Pre-rendered payoff visualization, computed ON THE DESKTOP. These are
  // finished display outputs (like label/detail) — the raw inputs that made
  // them (per-leg premiums, payoffLegs) still never cross the wire.
  // Field semantics: absent = unknown (no basis recorded), null = unbounded.
  curve?: PayoffVertex[]; // ≤ MAX_CURVE_POINTS vertices, ascending by price
  breakevens?: number[]; // underlying prices, cents, ascending
  maxProfitCents?: number | null;
  maxLossCents?: number | null; // positive magnitude
}

export interface InvestmentsSummary {
  valueCents: number;
  spark: SparkPoint[]; // investment accounts only; ascending; ≤ MAX_SPARK_POINTS
  sectors: SectorSlice[]; // descending by value; ≤ MAX_SECTOR_SLICES (rest in "Other")
  strategies: StrategySummary[]; // soonest expiry first; ≤ MAX_STRATEGIES
}

// The user's category vocabulary — real display names and icons, so every
// client shows identical labels. Phones fall back to prettifying the key
// only when a summary predates this field.
export interface CategoryInfo {
  id: string; // stable key, matches TxnSummary.category / BudgetSummary.category
  name: string; // display name, e.g. "Food & Drink"
  icon?: string; // lucide icon name or emoji, as configured on the desktop
  group: 'income' | 'spending' | 'transfer';
}

export type AlertKind = 'overspend' | 'large_move' | 'low_balance' | 'other';

export interface AlertSummary {
  id: string;
  kind: AlertKind;
  text: string; // pre-rendered, human-readable
  ts: number;
}

// ── Phone → Desktop ────────────────────────────────────────────────

export interface OutboxBatch {
  v: number; // === OUTBOX_VERSION
  deviceId: string; // stable per install
  batchId: string; // uuid v4; idempotency key for the whole batch
  createdAt: number; // unix seconds
  ops: Op[];
}

export type Op =
  | RecategorizeOp
  | DismissAlertOp
  | SplitBillOp
  | RecordSettlementOp
  | ScanReceiptOp
  | AddPersonOp;

export interface OpBase {
  id: string; // uuid v4; idempotency key for the single op
  ts: number; // unix seconds, when the user made the edit
}

export interface RecategorizeOp extends OpBase {
  kind: 'recategorize';
  txnId: string; // must reference a TxnSummary.id the phone has seen
  toCategory: string; // must be a known category key
}

export interface DismissAlertOp extends OpBase {
  kind: 'dismissAlert';
  alertId: string;
}

/**
 * Split a bill the phone is looking at.
 *
 * Carries resolved per-person amounts rather than a mode plus inputs: the
 * allocator is shared code (`allocateReceipt`), so the phone can compute the
 * exact cents and the desktop stores them. The desktop still owns the
 * accounting — it routes this through the same saveSharedExpense path the
 * desktop UI uses, including the reimbursable transfer-category overlay.
 */
export interface SplitBillOp extends OpBase {
  kind: 'splitBill';
  txnId: string;
  /** Positive cents owed, per person. Must reference known PersonSummary ids. */
  shares: { personId: string; cents: number }[];
  /**
   * What the split was computed over, when it isn't the transaction's own
   * amount — a restaurant that authorises pre-tip and settles the tip later.
   */
  basisCents?: number | null;
  /** Receipt lines + assignment, opaque JSON, round-tripped for re-editing. */
  itemsJson?: string | null;
  note?: string | null;
}

/**
 * Someone new to split with (OUTBOX v3). The phone mints `personId` so a
 * splitBill in the same batch can name them before the desktop has replied.
 * Idempotent on personId: re-delivery never creates a second person.
 */
export interface AddPersonOp extends OpBase {
  kind: 'addPerson';
  personId: string;
  name: string;
  /** Venmo @handle, phone or email — optional, display/deep-link only. */
  handle?: string | null;
  /** Hex, e.g. "#6FE3A6". The desktop assigns one when absent. */
  color?: string | null;
}

/** "They paid me back." */
export interface RecordSettlementOp extends OpBase {
  kind: 'recordSettlement';
  personId: string;
  cents: number; // positive
  /** The inflow this settles, when confirming a suggestion. */
  txnId?: string | null;
}

/**
 * A photographed receipt for the desktop to read.
 *
 * The phone cannot do this itself: Expo Go loads no custom native modules, so
 * there is no on-device text recognition available to it. The Mac has Apple's
 * Vision framework already wired, so the photo travels — sealed in the same
 * end-to-end encrypted envelope as every other op, through a relay that holds
 * only ciphertext — and the parsed lines come back in the next Summary.
 *
 * This is a weaker privacy claim than the desktop's ("never leaves your Mac")
 * and the UI must say the weaker one.
 */
export interface ScanReceiptOp extends OpBase {
  kind: 'scanReceipt';
  txnId: string;
  /** JPEG bytes, base64. Resized on device — see MAX_RECEIPT_BYTES. */
  imageBase64: string;
}

// ── Contract bounds (shared by buildSummary and validators) ────────
export const MAX_APPLIED_OP_IDS = 200;
export const MAX_RECENT_TXNS = 40;
// Two months of a busy household's ledger, with room to spare, and still well
// inside the relay's 256 KB body limit once sealed.
export const MAX_LEDGER_TXNS = 1200;
export const MAX_SPARK_POINTS = 92;
export const MAX_SECTOR_SLICES = 10;
export const MAX_STRATEGIES = 8;
export const MAX_CURVE_POINTS = 16;
export const MAX_CATEGORIES = 96;
export const MAX_PEOPLE = 32;
export const MAX_SHARED = 40;
export const MAX_SETTLE_SUGGESTIONS = 10;
export const MAX_SCAN_RESULTS = 5;
export const MAX_RECAPS = 6;
export const MAX_RECAP_MONTHS = 12;
export const MAX_RECAP_ROWS = 6;
export const MAX_RECAP_POINTS = 48;
export const MAX_GAMMA = 2;
export const MAX_GAMMA_EXPIRIES = 4;
export const MAX_GAMMA_ROWS = 25;
export const MAX_GAMMA_POINTS = 82;
/**
 * Ceiling for a receipt photo, before base64. Every other op is a small JSON
 * object; this one carries an image, and an unbounded upload through a shared
 * relay is a denial-of-service on your own channel. A 1600px-wide JPEG of a
 * receipt lands around 250-400 KB, so 2 MB is headroom rather than a target.
 */
export const MAX_RECEIPT_BYTES = 2 * 1024 * 1024;
