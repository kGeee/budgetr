"use server";

/**
 * SimpleFIN server actions — claim a setup token and run the first sync. Used by
 * the onboarding wizard and Settings → Connections (components/onboarding/
 * simplefin-connect.tsx). The protocol and DB work live in
 * lib/integrations/simplefin.ts and lib/simplefin-sync.ts.
 */

import { revalidatePath } from "next/cache";
import { isDemoMode, setDemoMode } from "@/lib/app-config";
import { wipeFinancialData } from "@/lib/demo-data";
import { connectSimplefin } from "@/lib/simplefin-sync";

export type ConnectSimplefinActionResult =
  | {
      ok: true;
      institution: string;
      accounts: number;
      added: number;
      /** Errors SimpleFIN asks to be shown (e.g. a bank needing re-auth). */
      warnings: string[];
      /** Connected, but the first fetch failed; the next Sync retries. */
      syncError?: string;
    }
  | { ok: false; error: string };

export async function connectSimplefinToken(setupToken: string): Promise<ConnectSimplefinActionResult> {
  try {
    const r = await connectSimplefin(setupToken, {
      // Real accounts never mix with the bundled sample data — the same step the
      // Plaid setup modal takes before linking a bank. Only once the token has
      // actually been claimed, so a mistyped token leaves the demo in place.
      onClaimed: () => {
        if (isDemoMode()) {
          wipeFinancialData();
          setDemoMode(false);
        }
      },
    });
    revalidatePath("/", "layout");
    return {
      ok: true,
      institution: r.institution,
      accounts: r.accounts,
      added: r.added,
      warnings: r.warnings,
      ...(r.syncError ? { syncError: r.syncError } : {}),
    };
  } catch (err) {
    // Claim failures (bad token, already used, unreachable) carry display-ready
    // messages. Never echo the token back.
    return { ok: false, error: err instanceof Error ? err.message : "Couldn't connect SimpleFIN." };
  }
}
