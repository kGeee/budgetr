import { cookies } from "next/headers";
import { notFound, redirect } from "next/navigation";
import { Sidebar, MobileNav, type SidebarStatus } from "@/components/sidebar";
import { SyncButton } from "@/components/sync-button";
import { CommandPalette } from "@/components/command-palette";
import { Topbar } from "@/components/topbar";
import { getDataFreshness } from "@/lib/data-freshness";
import { RegisterSW } from "@/components/register-sw";
import { ScaleInit, ObfuscationToggle } from "@/components/obfuscation";
import { CurrencyInit } from "@/components/currency-switcher";
import { ThemeToggle } from "@/components/theme-toggle";
import { THEME_COOKIE, themeFromCookie } from "@/lib/theme";
import { DemoBanner } from "@/components/demo-banner";
import { TrialBanner } from "@/components/license/trial-banner";
import { LicenseGate } from "@/components/license/license-gate";
import { DownloadLink } from "@/components/marketing/marketing-shell";
import { ensureFirstRunDemo } from "@/lib/demo-data";
import { needsOnboarding } from "@/lib/onboarding-state";
import { getEntitlement } from "@/lib/license";
import { getFinnhubKey, getPlaidConfig, isDemoMode } from "@/lib/app-config";
import { demoEnabled } from "@/lib/site";
import { hasPlaidCredentials } from "@/lib/plaid";
import {
  countUnreviewed,
  getAccounts,
  getDisplayCurrencyRates,
} from "@/lib/queries";
import { isTradingDeskEnabled } from "@/lib/trading-desk";
import { AssistantBubble } from "@/components/assistant/assistant-bubble";
import { getAssistantStatus } from "@/lib/assistant/settings";
import { resolveAssistantModel } from "@/lib/assistant/models";
import { OBF_COOKIE, hiddenFromCookie, setHidden } from "@/lib/scale";
import {
  CURRENCY_COOKIE,
  RATES_BASE,
  currencyFromCookie,
  setDisplayCurrency,
  setRatesMap,
} from "@/lib/currency";

// The private dashboard shell — reads cookies + live account balances at request
// time, so this segment is always dynamic. Split out of the root layout so the
// public marketing pages can render without the sidebar or any DB access.
export const dynamic = "force-dynamic";

export default async function AppLayout({ children }: { children: React.ReactNode }) {
  // The read-only web demo (DEMO_DB) serves the real dashboard on the marketing
  // site backed by an in-memory demo DB. A marketing-only deploy WITHOUT the demo
  // still 404s the private dashboard before touching any DB.
  const webDemo = demoEnabled();
  if (process.env.MARKETING_ONLY && !webDemo) notFound();

  // Web demo only: make sure the sample ledger is there. No-op on real installs.
  ensureFirstRunDemo();

  // A new install sees setup and nothing else, whichever page was asked for,
  // until it's finished.
  if (needsOnboarding()) redirect("/onboarding");

  // Licensing guard. The read-only web demo is the free showcase, so it's exempt.
  // The desktop (Electron) app runs this same Next server locally, so this single
  // gate covers both the self-hosted web app and the desktop app. When the trial
  // has ended with no valid license, we render a full-screen gate instead of the
  // app shell; while on trial, a slim countdown banner shows below.
  const entitlement = webDemo ? null : getEntitlement();
  if (entitlement && !entitlement.allowed) {
    return <LicenseGate status={entitlement.status} reason={entitlement.reason} />;
  }

  // Seed privacy mode from the cookie before any server component formats
  // currency this request.
  const cookieStore = await cookies();
  const obfHidden = hiddenFromCookie(cookieStore.get(OBF_COOKIE)?.value);
  setHidden(obfHidden);

  // Seed the display currency + cached FX rates from the cookie/DB before any
  // server component formats money this request.
  const theme = themeFromCookie(cookieStore.get(THEME_COOKIE)?.value);
  const displayCurrency = currencyFromCookie(cookieStore.get(CURRENCY_COOKIE)?.value);
  const ratesMap = getDisplayCurrencyRates(RATES_BASE);
  setDisplayCurrency(displayCurrency);
  setRatesMap(ratesMap);

  const accounts = getAccounts();
  // Drives the sidebar's Review badge — nav that reports the one queue that
  // actually accumulates, and shows nothing when it's empty.
  const reviewCount = countUnreviewed();

  const tradingDesk = isTradingDeskEnabled();

  // The optional AI assistant's bubble — only once the user has switched it on
  // in Settings, and never on the read-only web demo.
  const assistant = webDemo ? null : getAssistantStatus();

  // The sidebar's foot line: whether the data behind every figure is current.
  // Same classification the Home banner uses, said in one line on every page.
  const status = sidebarStatus(webDemo);

  // Demo banner (shown while exploring the bundled sample data). Precompute the
  // Plaid config so its "set up my accounts" modal can resume at the right step.
  const demo = isDemoMode();
  const plaidCfg = demo ? getPlaidConfig() : null;
  const demoInitial = plaidCfg
    ? {
        hasPlaidKeys: hasPlaidCredentials(),
        env: plaidCfg.env,
        hasFinnhub: Boolean(getFinnhubKey()),
        clientIdHint: plaidCfg.clientId ? `••••${plaidCfg.clientId.slice(-4)}` : null,
      }
    : null;

  return (
    <>
      <ScaleInit hidden={obfHidden} />
      <CurrencyInit currency={displayCurrency} rates={ratesMap} />
      <RegisterSW />
      <CommandPalette tradingDesk={tradingDesk} webDemo={webDemo} />
      <div className="mx-auto flex min-h-dvh max-w-[1500px]">
        <Sidebar
          accounts={accounts}
          reviewCount={reviewCount}
          webDemo={webDemo}
          tradingDesk={tradingDesk}
          status={status}
        />
        <div className="flex min-w-0 flex-1 flex-col">
          {entitlement?.status === "trial" && (
            <TrialBanner daysLeft={entitlement.trialDaysLeft} />
          )}
          {demoInitial && <DemoBanner initial={demoInitial} webDemo={webDemo} />}
          {/* pt uses the iOS safe-area inset so the notch/status bar never
              covers the controls in standalone (Add to Home Screen) mode. */}
          <header className="material sticky top-0 z-20 flex flex-wrap items-center gap-x-2 gap-y-1 border-b border-line px-4 pb-3 pt-[max(0.75rem,env(safe-area-inset-top))] sm:gap-x-7 sm:px-8 lg:px-10">
            <MobileNav
              accounts={accounts}
              reviewCount={reviewCount}
              webDemo={webDemo}
              tradingDesk={tradingDesk}
            />
            <Topbar tradingDesk={tradingDesk} reviewCount={reviewCount} />
            {/* Only the controls you reach for mid-task. Display currency and
                counting pending charges are set-once preferences — Settings. */}
            <div className="ml-auto flex shrink-0 items-center gap-1.5 sm:gap-2">
              <ThemeToggle initialTheme={theme} />
              <ObfuscationToggle initialHidden={obfHidden} />
              {/* Read-only demo: no live Sync — offer the download instead. */}
              {webDemo ? <DownloadLink label="Download" className="!px-3 !py-1.5" /> : <SyncButton />}
            </div>
          </header>
          <main className="flex-1 px-5 pt-5pb-[max(2rem,env(safe-area-inset-bottom))] sm:px-8 lg:pt-6">
            {children}
          </main>
        </div>
      </div>
      {assistant?.enabled && (
        <AssistantBubble
          hasKey={assistant.hasKey}
          noticeAcknowledged={assistant.noticeAcknowledged}
          modelLabel={resolveAssistantModel(assistant.model).label}
        />
      )}
    </>
  );
}

function sidebarStatus(webDemo: boolean): SidebarStatus {
  if (webDemo) return { tone: "ok", label: "Read-only demo" };
  const f = getDataFreshness();
  const days = (n: number) => (n <= 0 ? "today" : n === 1 ? "yesterday" : `${n} days ago`);
  if (f.state === "broken") return { tone: "bad", label: "A connection needs attention" };
  if (f.state === "stale" && Number.isFinite(f.daysSinceLatest)) {
    return { tone: "warn", label: `No new transactions in ${f.daysSinceLatest} days` };
  }
  if (f.connections.total === 0) return { tone: "ok", label: "Stays on this machine" };
  const synced = Number.isFinite(f.connections.daysSinceAnySync)
    ? ` · synced ${days(f.connections.daysSinceAnySync)}`
    : "";
  return { tone: "ok", label: `All connections healthy${synced}` };
}
