"use server";

/**
 * Onboarding / connections server actions — persist the user-entered Plaid +
 * Finnhub credentials (into the encrypted app_settings config, see
 * lib/app-config.ts) and verify Plaid keys before saving. Used by the onboarding
 * wizard and the Settings → Connections card.
 */

import { revalidatePath } from "next/cache";
import { redirect } from "next/navigation";
import { setAlpacaKeys, setDemoMode, setFinnhubKey, setPlaidConfig } from "@/lib/app-config";
import { verifyAlpacaKeys } from "@/lib/integrations/alpaca";
import { verifyPlaidCredentials } from "@/lib/plaid";
import { startSampleData, wipeFinancialData } from "@/lib/demo-data";
import { destinationFor, parseProgress, type OnboardingProgress } from "@/lib/onboarding";
import { finishOnboarding, needsOnboarding, setOnboardingProgress } from "@/lib/onboarding-state";

export type ApiKeysInput = {
  clientId?: string;
  secret?: string;
  /** "sandbox" | "production" */
  env?: string;
  finnhubKey?: string;
};

function normalizeEnv(env?: string): "sandbox" | "production" {
  return env === "production" ? "production" : "sandbox";
}

/**
 * Verify a candidate Plaid client id + secret (no persistence). Returns ok or a
 * display-ready error. Both fields are required to verify.
 */
export async function verifyKeys(input: ApiKeysInput): Promise<{ ok: boolean; error?: string }> {
  const clientId = input.clientId?.trim();
  const secret = input.secret?.trim();
  if (!clientId || !secret) {
    return { ok: false, error: "Enter your Plaid client ID and secret first." };
  }
  return verifyPlaidCredentials(clientId, secret, normalizeEnv(input.env));
}

/**
 * Persist API keys. Plaid client id/secret are only written when both are
 * present (so a blank Plaid pair leaves the existing keys untouched — e.g. when
 * only rotating the Finnhub key); the Plaid environment is always saved. A
 * non-empty Finnhub key is saved; blank leaves it unchanged. Revalidates the app
 * so credential-gated server components re-read immediately (no restart).
 */
export async function saveApiKeys(input: ApiKeysInput): Promise<{ ok: boolean; error?: string }> {
  try {
    const clientId = input.clientId?.trim();
    const secret = input.secret?.trim();

    const cfg: Parameters<typeof setPlaidConfig>[0] = { env: normalizeEnv(input.env) };
    if (clientId && secret) {
      cfg.clientId = clientId;
      cfg.secret = secret;
    }
    setPlaidConfig(cfg);

    if (input.finnhubKey?.trim()) setFinnhubKey(input.finnhubKey.trim());

    revalidatePath("/", "layout");
    return { ok: true };
  } catch (err) {
    // Persisting encrypts the secret at rest; if APP_ENCRYPTION_KEY is missing or
    // the DB write fails, return a message rather than throwing — a thrown Server
    // Action would otherwise crash the whole keys flow (the form awaits this).
    return { ok: false, error: err instanceof Error ? err.message : "Couldn't save your keys." };
  }
}

/** Remember the setup screen the user is on, so quitting half-way resumes there. */
export async function saveOnboardingProgress(progress: OnboardingProgress): Promise<void> {
  const valid = parseProgress(JSON.stringify(progress));
  // Never after finishing: a late write must not bring setup back.
  if (valid && needsOnboarding()) setOnboardingProgress(valid);
}

/**
 * The last button of first-run setup: load the sample ledger if that was the
 * choice, mark setup finished for good, and open the app. Only returns when it
 * fails; success redirects.
 */
export async function completeOnboarding(
  source: OnboardingProgress["source"],
): Promise<{ error: string }> {
  try {
    if (source === "sample") startSampleData();
    finishOnboarding();
  } catch (err) {
    return { error: err instanceof Error ? err.message : "Couldn't finish setup." };
  }
  revalidatePath("/", "layout");
  redirect(destinationFor(source));
}

/**
 * Leave demo mode: clear the bundled demo dataset and flip the flag off, so the
 * app is a clean slate ready for the user's real accounts. Categories, Plaid
 * keys, and other settings are preserved. Safe because demo mode only exists on a
 * fresh install that has no real financial data of its own yet. Called at the
 * start of the "set up real accounts" flow, before any real bank is linked.
 */
export async function exitDemoMode(): Promise<{ ok: boolean; error?: string }> {
  try {
    wipeFinancialData();
    setDemoMode(false);
    revalidatePath("/", "layout");
    return { ok: true };
  } catch (err) {
    return { ok: false, error: err instanceof Error ? err.message : "Couldn't clear the demo data." };
  }
}

/** Check an Alpaca key pair, then save it. An unverified pair is never stored. */
export async function saveAlpacaKeys(input: {
  keyId: string;
  secret: string;
}): Promise<{ ok: boolean; error?: string }> {
  const keys = { keyId: input.keyId.trim(), secret: input.secret.trim() };
  if (!keys.keyId || !keys.secret) return { ok: false, error: "Enter both the key ID and the secret." };
  try {
    await verifyAlpacaKeys(keys);
    setAlpacaKeys(keys);
    revalidatePath("/", "layout");
    return { ok: true };
  } catch (err) {
    return { ok: false, error: err instanceof Error ? err.message : "Couldn't save your key." };
  }
}

/** Forget the saved Alpaca key pair. */
export async function removeAlpacaKeys(): Promise<{ ok: boolean; error?: string }> {
  setAlpacaKeys(null);
  revalidatePath("/", "layout");
  return { ok: true };
}
