/**
 * Whether this install still has to go through first-run setup, and how far it
 * got. Server-only (reads the DB). The flow itself is lib/onboarding.ts.
 *
 * `firstRunDone` is the one-way marker: once set, setup never shows again. Every
 * install from before setup was mandatory already has it (or has data, which
 * counts), so updating the app never drops an existing user into setup.
 */

import { sql } from "drizzle-orm";
import { db } from "@/db";
import {
  isFirstRunDone,
  markFirstRunDone,
  readOnboardingProgress,
  writeOnboardingProgress,
} from "@/lib/app-config";
import { seedCategories } from "@/lib/seed-categories-data";
import { ONBOARDING_START, parseProgress, type OnboardingProgress } from "@/lib/onboarding";

/** Any financial data at all — linked, imported or typed in by hand. */
export function hasFinancialData(): boolean {
  const row = db.get<{ n: number }>(sql`
    SELECT EXISTS(SELECT 1 FROM items)
        OR EXISTS(SELECT 1 FROM accounts)
        OR EXISTS(SELECT 1 FROM transactions)
        OR EXISTS(SELECT 1 FROM manual_holdings) AS n`);
  return Boolean(row?.n);
}

/**
 * True until the user finishes setup. Cheap enough for every request: a finished
 * install is one indexed read.
 *
 * Setup that has begun is recorded, because linking a bank half-way through adds
 * data — without the record the remaining steps would be skipped.
 */
export function needsOnboarding(): boolean {
  // The public web demo is a showcase, not an install.
  if (process.env.DEMO_DB) return false;
  if (isFirstRunDone()) return false;
  if (readOnboardingProgress() !== null) return true;
  if (hasFinancialData()) {
    markFirstRunDone();
    return false;
  }
  // Before any bank is linked: the first sync files transactions into these. Not
  // conditional on an empty table, because migrations already put one row in it.
  seedCategories();
  writeOnboardingProgress(JSON.stringify(ONBOARDING_START));
  return true;
}

export function getOnboardingProgress(): OnboardingProgress | null {
  return parseProgress(readOnboardingProgress());
}

export function setOnboardingProgress(p: OnboardingProgress): void {
  writeOnboardingProgress(JSON.stringify(p));
}

export function finishOnboarding(): void {
  markFirstRunDone();
  writeOnboardingProgress(null);
}
