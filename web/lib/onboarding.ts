/**
 * The first-run setup flow, as data: which screens each way of getting data in
 * goes through, how they group into the progress bar, and where to resume.
 *
 * Pure (no DB, no React) so the wizard, the server gate in
 * lib/onboarding-state.ts and the tests all share one definition.
 */

/** How the user chose to get their numbers in. "none" = decided to do it later. */
export const ONBOARDING_SOURCES = ["simplefin", "plaid", "import", "sample", "none"] as const;
export type OnboardingSource = (typeof ONBOARDING_SOURCES)[number];

export type OnboardingStep =
  | "welcome"
  | "preferences"
  | "choose"
  | "simplefin"
  | "keys"
  | "enter"
  | "connect"
  | "sync"
  | "budget"
  | "phone"
  | "done";

export type OnboardingProgress = { step: OnboardingStep; source: OnboardingSource };

export const ONBOARDING_START: OnboardingProgress = { step: "welcome", source: "simplefin" };

const INTRO = ["welcome", "preferences", "choose"] as const;

const FLOWS: Record<OnboardingSource, readonly OnboardingStep[]> = {
  simplefin: [...INTRO, "simplefin", "sync", "budget", "phone", "done"],
  plaid: [...INTRO, "keys", "enter", "connect", "sync", "budget", "phone", "done"],
  // Nothing to sync on a schedule without a connection.
  import: [...INTRO, "budget", "phone", "done"],
  none: [...INTRO, "budget", "phone", "done"],
  // The sample ledger comes with budgets, and invented numbers have no business
  // on a paired phone.
  sample: [...INTRO, "done"],
};

/** The progress bar. Connecting is one stage however many screens it takes, so
 * the bar doesn't grow or shrink when the user picks a source. */
export const ONBOARDING_STAGES = ["Welcome", "Basics", "Accounts", "Sync", "Budget", "Phone", "Done"] as const;

const STAGE: Record<OnboardingStep, number> = {
  welcome: 0,
  preferences: 1,
  choose: 2,
  simplefin: 2,
  keys: 2,
  enter: 2,
  connect: 2,
  sync: 3,
  budget: 4,
  phone: 5,
  done: 6,
};

export function stageOf(step: OnboardingStep): number {
  return STAGE[step];
}

export function nextStep({ step, source }: OnboardingProgress): OnboardingStep {
  const flow = FLOWS[source];
  return flow[Math.min(flow.indexOf(step) + 1, flow.length - 1)];
}

/** The screen Back goes to, or null where there is nothing to go back to. */
export function previousStep(
  { step, source }: OnboardingProgress,
  connected: boolean,
): OnboardingStep | null {
  // A linked bank isn't undone by going back a screen, so don't pretend it is.
  if (step === "sync" && connected) return null;
  return FLOWS[source][FLOWS[source].indexOf(step) - 1] ?? null;
}

/** Read the saved position. Null when it is missing or not one we understand. */
export function parseProgress(raw: string | null): OnboardingProgress | null {
  if (!raw) return null;
  try {
    const p = JSON.parse(raw) as Partial<OnboardingProgress> | null;
    const source = ONBOARDING_SOURCES.find((s) => s === p?.source);
    const step = source && FLOWS[source].find((s) => s === p?.step);
    return source && step ? { step, source } : null;
  } catch {
    return null;
  }
}

/** Where to reopen. A bank linked just before the app was closed counts, even
 * though the user never pressed Continue on that screen. */
export function resumeAt(saved: OnboardingProgress | null, connected: boolean): OnboardingProgress {
  const p = saved ?? ONBOARDING_START;
  const connecting = ["simplefin", "keys", "enter", "connect"].includes(p.step);
  return connected && connecting ? { ...p, step: "sync" } : p;
}

/** Where the last button leads. */
export function destinationFor(source: OnboardingSource): string {
  return source === "import" ? "/transactions/import" : "/overview";
}
