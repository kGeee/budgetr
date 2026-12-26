"use client";

/**
 * First-run setup: the first and only thing a new install shows until it's
 * finished (app/(app)/layout.tsx sends every page here). It covers the basics,
 * where the numbers come from, the sync schedule, first budgets and the phone.
 *
 * Which screens appear, and in what order, is data in lib/onboarding.ts. This
 * component renders the current one and saves the position as it moves, so
 * quitting the app half-way reopens on the same screen.
 */

import { useState, useTransition } from "react";
import { ArrowRight, CheckCircle2, Loader2, ShieldCheck } from "lucide-react";
import { ApiKeysForm } from "@/components/api-keys-form";
import { BrandMark } from "@/components/brand-mark";
import { Button } from "@/components/ui/button";
import { Card } from "@/components/ui/card";
import { PlaidLink } from "@/components/onboarding/plaid-link";
import {
  SIMPLEFIN_CREATE_URL,
  SIMPLEFIN_HOME_URL,
  SimplefinConnect,
} from "@/components/onboarding/simplefin-connect";
import { Stepper, Step, Walk, A } from "@/components/onboarding/onboarding-steps";
import {
  BudgetStep,
  PhoneStep,
  PreferencesStep,
  SyncStep,
  type StarterBudget,
} from "@/components/onboarding/setup-steps";
import { GuidedSetupCallout, PlaidGuidedSetup } from "@/components/onboarding/plaid-guided-setup";
import { completeOnboarding, saveOnboardingProgress } from "@/lib/actions-onboarding";
import { usePlaidGuideBridge } from "@/lib/desktop-bridge";
import {
  ONBOARDING_STAGES,
  nextStep,
  previousStep,
  stageOf,
  type OnboardingProgress,
  type OnboardingSource,
} from "@/lib/onboarding";
import { PLAID_KEYS_URL, PLAID_SIGNUP_URL } from "@/lib/plaid-guide";
import type { Theme } from "@/lib/theme";

type Props = {
  start: OnboardingProgress;
  connected: boolean;
  keys: { hasPlaidKeys: boolean; env: string; hasFinnhub: boolean; clientIdHint: string | null };
  theme: Theme;
  currency: string;
  autoSyncHours: number;
  autoSyncOptions: { hours: number; label: string }[];
  budgets: StarterBudget[];
  phone: React.ComponentProps<typeof PhoneStep>["status"];
};

export function OnboardingWizard(props: Props) {
  const { keys } = props;
  const [progress, setProgress] = useState(props.start);
  const [linked, setLinked] = useState(props.connected);
  const [finishing, startFinish] = useTransition();
  const [error, setError] = useState<string | null>(null);
  // Desktop app only: Plaid's dashboard in a pane inside budgetr, with a checklist.
  // It stands in for the "keys" screen, which is what closing it falls back to.
  // Without the bridge (a normal browser) `guided` has no effect.
  const guideBridge = usePlaidGuideBridge();
  const [guided, setGuided] = useState(props.start.step === "keys");

  const { step, source } = progress;
  const connected = linked || props.connected;

  const go = (to: OnboardingProgress) => {
    setProgress(to);
    window.scrollTo(0, 0);
    // Only the resume point; losing one write costs nothing, so don't wait on it.
    void saveOnboardingProgress(to).catch(() => {});
  };
  const next = () => go({ source, step: nextStep(progress) });
  const previous = previousStep(progress, connected);
  const back = previous ? () => go({ source, step: previous }) : undefined;
  /** Picking a source on the "choose" screen starts that source's own screens. */
  const choose = (s: OnboardingSource) => {
    // Keys already saved (or set in the environment): straight to the bank.
    const step =
      s === "plaid" && keys.hasPlaidKeys ? "connect" : nextStep({ step: "choose", source: s });
    setGuided(step === "keys");
    go({ source: s, step });
  };

  const finish = () =>
    startFinish(async () => {
      setError(null);
      // SimpleFIN pulls as it connects; Plaid's first pull happens here.
      if (source === "plaid" && connected) {
        // Non-fatal — the dashboard's Sync button can retry.
        await fetch("/api/plaid/sync", { method: "POST" }).catch(() => {});
      }
      // Redirects on success, so anything that comes back is a failure.
      const r = await completeOnboarding(source);
      if (r?.error) setError(r.error);
    });

  if (guided && guideBridge) {
    return (
      <main className="mx-auto min-h-dvh w-full max-w-2xl px-5 pt-10 pb-8 sm:px-8">
        <PlaidGuidedSetup
          bridge={guideBridge}
          keys={keys}
          onClose={() => setGuided(false)}
          onSaved={() => {
            setGuided(false);
            go({ source: "plaid", step: "connect" });
          }}
        />
      </main>
    );
  }

  const skipBank = (
    <button
      type="button"
      onClick={() => choose("none")}
      className="mt-5 block text-sm text-[var(--muted)] hover:text-[var(--paper)]"
    >
      Skip for now. I&apos;ll connect from Settings.
    </button>
  );

  return (
    <div>
      <div className="mx-auto flex min-h-dvh w-full max-w-2xl flex-col px-5 pb-[max(2rem,env(safe-area-inset-bottom))] sm:px-8">
        {/* A <header> at this depth is the desktop window's drag handle
            (desktop/electron/main.js); the top padding clears the traffic lights. */}
        <header className="space-y-6 pt-12 pb-7">
          <div className="flex items-center gap-2.5">
            <BrandMark size={28} />
            <span className="font-display text-xl tracking-tight">budgetr</span>
            <span className="ml-auto text-[13px] text-[var(--muted)]">
              Step {stageOf(step) + 1} of {ONBOARDING_STAGES.length}
            </span>
          </div>
          <Stepper steps={ONBOARDING_STAGES} step={stageOf(step)} compact />
        </header>

        <main>
          <Card key={step} className="rise sm:p-8">
        {step === "welcome" && (
          <Step
            title="Welcome to budgetr"
            nextLabel="Get started"
            next={next}
            body={
              <>
                <p>
                  Your net worth, spending and investments in one place, kept on this Mac. Setup
                  takes a few minutes, and you can change all of it later in Settings.
                </p>
                <ul className="mt-5 border-t border-line">
                  {[
                    "Pick your theme and currency",
                    "Connect your banks, or import a file",
                    "Choose how often it syncs",
                    "Set your first budgets",
                    "Pair your iPhone, if you have the app",
                  ].map((item) => (
                    <li key={item} className="border-b border-line py-2.5">
                      {item}
                    </li>
                  ))}
                </ul>
                <p className="mt-6 flex items-start gap-2 text-[var(--jade)]">
                  <ShieldCheck size={16} className="mt-0.5 shrink-0" />
                  Bank access is read-only, and the credentials are encrypted on this Mac.
                </p>
              </>
            }
          />
        )}

        {step === "preferences" && (
          <PreferencesStep theme={props.theme} currency={props.currency} next={next} back={back} />
        )}

        {step === "choose" && (
          <Step
            title="Where should your numbers come from?"
            back={back}
            body={
              <div className="space-y-3">
                <ChoiceCard
                  title="SimpleFIN"
                  badge="Easiest"
                  selected={source === "simplefin"}
                  onClick={() => choose("simplefin")}
                >
                  Connect your banks on SimpleFIN&apos;s site, then paste one code here. It&apos;s a
                  paid service you subscribe to directly. About 2 minutes.
                </ChoiceCard>
                <ChoiceCard
                  title="Plaid"
                  badge="Own keys"
                  selected={source === "plaid"}
                  onClick={() => choose("plaid")}
                >
                  Make a free Plaid developer account and paste its keys. Real banks need Plaid&apos;s
                  approval first. Adds investment holdings and recurring bills.
                </ChoiceCard>
                <ChoiceCard
                  title="Import a file"
                  selected={source === "import"}
                  onClick={() => choose("import")}
                >
                  Use a CSV or OFX download from your bank, or an export from YNAB or Actual Budget.
                  The importer opens when setup is finished.
                </ChoiceCard>
                <ChoiceCard
                  title="Look around with sample data"
                  selected={source === "sample"}
                  onClick={() => choose("sample")}
                >
                  Opens a made-up ledger. It&apos;s cleared when you connect your own accounts.
                </ChoiceCard>
                {skipBank}
              </div>
            }
          />
        )}

        {step === "simplefin" && (
          <Step
            title="Connect with SimpleFIN"
            back={connected ? undefined : back}
            next={connected ? next : undefined}
            body={
              <>
                {!connected && (
                  <ol className="mb-5 space-y-4">
                    <Walk n={1}>
                      Sign up at <A href={SIMPLEFIN_HOME_URL}>SimpleFIN Bridge</A> and connect your
                      banks and cards there.
                    </Walk>
                    <Walk n={2}>
                      Open <A href={SIMPLEFIN_CREATE_URL}>New setup token</A> and copy the token it
                      gives you.
                    </Walk>
                    <Walk n={3}>Paste it below. budgetr pulls the last 90 days right away.</Walk>
                  </ol>
                )}
                {/* Stays on screen once connected: it reports what came in and any
                    bank SimpleFIN says needs attention. */}
                <SimplefinConnect onConnected={() => setLinked(true)} />
                {!connected && skipBank}
              </>
            }
          />
        )}

        {step === "keys" && (
          <Step
            title="Get your Plaid keys"
            back={back}
            next={next}
            body={
              <>
                {guideBridge && (
                  <div className="mb-6">
                    <GuidedSetupCallout onStart={() => setGuided(true)} />
                    <p className="mt-5 text-xs uppercase tracking-wide text-[var(--muted)]">
                      Or do it yourself
                    </p>
                  </div>
                )}
                <ol className="space-y-4">
                  <Walk n={1}>
                    Create a free account at{" "}
                    <A href={PLAID_SIGNUP_URL}>dashboard.plaid.com</A>. If Plaid asks how you&apos;ll use
                    it, pick <b>Personal use</b>, not &ldquo;App user&rdquo;.
                  </Walk>
                  <Walk n={2}>
                    Open{" "}
                    <A href={PLAID_KEYS_URL}>Developers → Keys</A> and copy
                    your <b>client ID</b> and a <b>secret</b>.
                  </Walk>
                  <Walk n={3}>
                    Pick an environment. <b>Sandbox</b> is free and uses fake data — perfect to try
                    budgetr now (log in with <code className="mono">user_good</code> /{" "}
                    <code className="mono">pass_good</code>). <b>Production</b> connects your real banks;
                    Plaid grants production access on request (pay-as-you-go with a free allowance).
                  </Walk>
                </ol>
              </>
            }
          />
        )}

        {step === "enter" && (
          <Step
            title="Enter your keys"
            back={back}
            body={
              <>
                <p className="mb-5">
                  budgetr checks your keys with Plaid before saving them. You can change them later in
                  Settings.
                </p>
                <ApiKeysForm initial={keys} saveLabel="Save & continue" onSaved={next} />
              </>
            }
          />
        )}

        {step === "connect" && (
          <Step
            title="Connect a bank"
            back={connected ? undefined : back}
            next={connected ? next : undefined}
            body={
              <>
                <p className="mb-5">
                  {connected ? (
                    "Connected. Add another, or continue."
                  ) : (
                    <>
                      Connect a card, bank, or brokerage through Plaid. In Sandbox, search any
                      institution and log in with <code className="mono">user_good</code> /{" "}
                      <code className="mono">pass_good</code>.
                    </>
                  )}
                </p>
                <PlaidLink
                  variant={connected ? "secondary" : "primary"}
                  onConnected={() => setLinked(true)}
                />
                {!connected && skipBank}
              </>
            }
          />
        )}

        {step === "sync" && (
          <SyncStep
            hours={props.autoSyncHours}
            options={props.autoSyncOptions}
            next={next}
            back={back}
          />
        )}

        {step === "budget" && (
          <BudgetStep budgets={props.budgets} next={next} back={back} />
        )}

        {step === "phone" && <PhoneStep status={props.phone} next={next} back={back} />}

        {step === "done" && (
          <div className="text-center">
            <span className="mx-auto grid h-14 w-14 place-items-center rounded-2xl border border-[color-mix(in_srgb,var(--jade)_40%,transparent)] bg-[color-mix(in_srgb,var(--jade)_10%,transparent)] text-[var(--jade)]">
              <CheckCircle2 size={26} />
            </span>
            <h2 className="mt-5 font-display text-3xl tracking-tight">You&apos;re all set</h2>
            <p className="mx-auto mt-3 max-w-sm text-[var(--muted)]">{DONE[source].body}</p>
            <div className="mt-8 flex flex-col items-center gap-4">
              <Button variant="primary" onClick={finish} disabled={finishing}>
                {finishing ? <Loader2 size={15} className="animate-spin" /> : <ArrowRight size={15} />}
                {finishing ? "Opening…" : DONE[source].button}
              </Button>
              {error && <p className="text-sm text-[var(--coral)]">{error}</p>}
              {back && (
                <button
                  type="button"
                  onClick={back}
                  disabled={finishing}
                  className="text-sm text-[var(--muted)] hover:text-[var(--paper)]"
                >
                  Back
                </button>
              )}
            </div>
          </div>
        )}
          </Card>
        </main>
      </div>
    </div>
  );
}

const DONE: Record<OnboardingSource, { body: string; button: string }> = {
  simplefin: { body: "Your accounts are connected and your dashboard is ready.", button: "Open budgetr" },
  plaid: {
    body: "Your accounts are connected. The first sync runs as budgetr opens.",
    button: "Sync and open budgetr",
  },
  import: { body: "Next, choose the file from your bank.", button: "Import transactions" },
  sample: {
    body: "Everything you're about to see is made up. When you're ready, use “Set up my accounts” at the top.",
    button: "Open the sample ledger",
  },
  none: { body: "Connect a bank or import a file whenever you're ready.", button: "Open budgetr" },
};

/** One way in on the "choose" step. */
function ChoiceCard({
  title,
  badge,
  selected,
  onClick,
  children,
}: {
  title: string;
  badge?: string;
  selected: boolean;
  onClick: () => void;
  children: React.ReactNode;
}) {
  return (
    <button
      type="button"
      onClick={onClick}
      className={`block w-full rounded-xl border px-4 py-3 text-left transition-colors hover:border-[var(--brass-dim)] ${
        selected ? "border-[var(--brass-dim)] bg-[var(--panel-2)]" : "border-line"
      }`}
    >
      <span className="flex items-center gap-2 font-medium text-[var(--paper)]">
        {title}
        {badge && (
          <span className="rounded-full border border-line px-2 py-0.5 text-[11px] font-normal text-[var(--muted)]">
            {badge}
          </span>
        )}
        <ArrowRight size={14} className="ml-auto text-[var(--muted)]" />
      </span>
      <span className="mt-1 block text-[13px] text-[var(--muted)]">{children}</span>
    </button>
  );
}
