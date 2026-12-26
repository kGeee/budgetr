import { cookies } from "next/headers";
import { redirect } from "next/navigation";
import { OnboardingWizard } from "@/components/onboarding/onboarding-wizard";
import { getFinnhubKey, getPlaidConfig } from "@/lib/app-config";
import { AUTO_SYNC_OPTIONS, autoSyncLabel, getAutoSyncHours } from "@/lib/auto-sync";
import { getSyncStatus } from "@/lib/companion/store";
import { resumeAt } from "@/lib/onboarding";
import { getOnboardingProgress, needsOnboarding } from "@/lib/onboarding-state";
import { hasPlaidCredentials } from "@/lib/plaid";
import {
  getBudgetsWithSpend,
  getCategories,
  getDisplayCurrencySetting,
  getItems,
} from "@/lib/queries";
import { THEME_COOKIE, themeFromCookie } from "@/lib/theme";

export const dynamic = "force-dynamic";

/** Offered in the budget step: the everyday categories most people cap first. */
const STARTER_BUDGETS = [
  "cat_food_and_drink",
  "cat_general_merchandise",
  "cat_transportation",
  "cat_entertainment",
  "cat_rent_and_utilities",
  "cat_travel",
];

export default async function OnboardingPage() {
  // The other half of the gate in app/(app)/layout.tsx: setup shows once.
  if (!needsOnboarding()) redirect("/overview");

  const cookieStore = await cookies();
  const cfg = getPlaidConfig();
  const connected = getItems().length > 0;
  const categories = new Map(getCategories().map((c) => [c.id, c]));
  const limits = new Map(getBudgetsWithSpend().map((b) => [b.categoryId, b.budget]));

  return (
    <OnboardingWizard
      start={resumeAt(getOnboardingProgress(), connected)}
      connected={connected}
      keys={{
        hasPlaidKeys: hasPlaidCredentials(),
        env: cfg.env,
        hasFinnhub: Boolean(getFinnhubKey()),
        clientIdHint: cfg.clientId ? `••••${cfg.clientId.slice(-4)}` : null,
      }}
      theme={themeFromCookie(cookieStore.get(THEME_COOKIE)?.value)}
      currency={getDisplayCurrencySetting()}
      autoSyncHours={getAutoSyncHours()}
      autoSyncOptions={AUTO_SYNC_OPTIONS.map((h) => ({ hours: h, label: autoSyncLabel(h) }))}
      budgets={STARTER_BUDGETS.flatMap((id) => {
        const c = categories.get(id);
        return c ? [{ id, name: c.name, spend30: c.spend30, amount: limits.get(id) ?? null }] : [];
      })}
      phone={getSyncStatus()}
    />
  );
}
