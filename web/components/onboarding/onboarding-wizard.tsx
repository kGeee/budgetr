"use client";

/**
 * First-run onboarding wizard. Walks a new user from zero to a connected,
 * synced ledger. Two paths after the welcome:
 *
 *   SimpleFIN (easiest): choose → paste a setup token → done.
 *   Plaid (own keys):    choose → get Plaid keys → enter keys → connect → done.
 *
 * The heavy lifting lives elsewhere — key persistence/verification in
 * lib/actions-onboarding.ts (via the shared <ApiKeysForm>), and the bank link in
 * the existing <PlaidLink>. This component is the guided shell + step state. It's
 * rendered by app/onboarding/page.tsx, which passes the current server-side state
 * (keys present? bank connected?) so the wizard can resume at the right step.
 */

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { ArrowRight, CheckCircle2, Loader2, ShieldCheck } from "lucide-react";
import { Card } from "@/components/ui/card";
import { Button } from "@/components/ui/button";
import { ApiKeysForm } from "@/components/api-keys-form";
import { PlaidLink } from "@/components/onboarding/plaid-link";
import {
  SIMPLEFIN_CREATE_URL,
  SIMPLEFIN_HOME_URL,
  SimplefinConnect,
} from "@/components/onboarding/simplefin-connect";
import { Stepper, Step, Walk, A } from "@/components/onboarding/onboarding-steps";
import { GuidedSetupCallout, PlaidGuidedSetup } from "@/components/onboarding/plaid-guided-setup";
import { usePlaidGuideBridge } from "@/lib/desktop-bridge";

type Initial = {
  hasPlaidKeys: boolean;
  env: string;
  hasFinnhub: boolean;
  clientIdHint: string | null;
  connected: boolean;
};

// Step ids, so the two paths can share the same screens without index math.
type StepId = "welcome" | "choose" | "simplefin" | "keys" | "enter" | "connect" | "done";

const PATHS = {
  simplefin: [
    ["welcome", "Welcome"],
    ["choose", "Choose"],
    ["simplefin", "Connect"],
    ["done", "Done"],
  ],
  plaid: [
    ["welcome", "Welcome"],
    ["choose", "Choose"],
    ["keys", "Get keys"],
    ["enter", "Enter keys"],
    ["connect", "Connect"],
    ["done", "Done"],
  ],
} as const satisfies Record<string, readonly (readonly [StepId, string])[]>;

export function OnboardingWizard({ initial }: { initial: Initial }) {
  const router = useRouter();
  // Resume where it makes sense: connected → done; Plaid keys set → connect
  // (they chose Plaid before); else start. SimpleFIN is the default path.
  const [path, setPath] = useState<keyof typeof PATHS>(
    initial.hasPlaidKeys && !initial.connected ? "plaid" : "simplefin",
  );
  const [current, setStep] = useState<StepId>(
    initial.connected ? "done" : initial.hasPlaidKeys ? "connect" : "welcome",
  );
  const [syncing, startSync] = useTransition();
  // Desktop app only: Plaid's dashboard in a pane inside budgetr, with a checklist.
  const guideBridge = usePlaidGuideBridge();
  const [guided, setGuided] = useState(false);
  const steps: readonly (readonly [StepId, string])[] = PATHS[path];
  const labels = steps.map(([, label]) => label);
  const index = Math.max(0, steps.findIndex(([id]) => id === current));

  const finish = () =>
    startSync(async () => {
      try {
        await fetch("/api/plaid/sync", { method: "POST" });
      } catch {
        // Non-fatal — the dashboard's Sync button can retry.
      }
      router.push("/overview");
    });

  const keys = {
    hasPlaidKeys: initial.hasPlaidKeys,
    env: initial.env,
    hasFinnhub: initial.hasFinnhub,
    clientIdHint: initial.clientIdHint,
  };

  if (guided && guideBridge) {
    return (
      <PlaidGuidedSetup
        bridge={guideBridge}
        keys={keys}
        onClose={() => setGuided(false)}
        onSaved={() => {
          setGuided(false);
          setPath("plaid");
          setStep("connect");
        }}
      />
    );
  }

  return (
    <div className="mx-auto max-w-xl space-y-6">
      <Stepper steps={labels} step={index} />

      <Card className="rise">
        {current === "welcome" && (
          <Step
            title="Welcome to budgetr"
            body={
              <>
                <p>
                  budgetr tracks your net worth, spending, and income — all read-only and stored on
                  this machine. Nothing leaves your computer except the calls that fetch your data.
                </p>
                <p className="mt-3">
                  To pull in your accounts, budgetr connects through a bank-data service you set up
                  yourself: <b>SimpleFIN</b> (paste one code) or <b>Plaid</b> (bring your own
                  developer keys). Next you&apos;ll pick one.
                </p>
                <p className="mt-3 inline-flex items-center gap-2 text-[var(--jade)]">
                  <ShieldCheck size={15} /> Your access is encrypted and never leaves this device.
                </p>
                <p className="mt-4 border-t border-line pt-4 text-sm text-[var(--muted)]">
                  No bank connection needed to start:{" "}
                  <a
                    href="/transactions/import"
                    className="text-[var(--brass)] underline decoration-[var(--brass-dim)] underline-offset-2 hover:decoration-[var(--brass)]"
                  >
                    import transactions
                  </a>{" "}
                  from your bank&apos;s CSV or OFX download, YNAB or Actual Budget, or{" "}
                  <a
                    href="/investments/import"
                    className="text-[var(--brass)] underline decoration-[var(--brass-dim)] underline-offset-2 hover:decoration-[var(--brass)]"
                  >
                    import your broker&apos;s trade history
                  </a>{" "}
                  and see your portfolio right away.
                </p>
              </>
            }
            next={() => setStep("choose")}
          />
        )}

        {current === "choose" && (
          <Step
            title="How should budgetr reach your banks?"
            back={() => setStep("welcome")}
            body={
              <div className="space-y-3">
                <ChoiceCard
                  title="SimpleFIN"
                  badge="Easiest"
                  selected={path === "simplefin"}
                  onClick={() => {
                    setPath("simplefin");
                    setStep("simplefin");
                  }}
                >
                  Connect your banks on SimpleFIN&apos;s site, then paste one setup token here.
                  SimpleFIN is a paid service you subscribe to directly; budgetr doesn&apos;t sell it.
                  Takes about 2 minutes.
                </ChoiceCard>
                <ChoiceCard
                  title="Plaid"
                  badge="Own keys"
                  selected={path === "plaid"}
                  onClick={() => {
                    setPath("plaid");
                    setStep("keys");
                  }}
                >
                  Make a free Plaid developer account and paste its keys. Real banks need Plaid to
                  approve production access first. Brings investment holdings and recurring bills.
                  Takes about 5 minutes.
                </ChoiceCard>
              </div>
            }
          />
        )}

        {current === "simplefin" && (
          <Step
            title="Connect with SimpleFIN"
            back={() => setStep("choose")}
            body={
              <>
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
                <SimplefinConnect submitLabel="Connect & continue" onConnected={() => setStep("done")} />
                <button
                  type="button"
                  onClick={() => router.push("/overview")}
                  className="mt-5 block text-sm text-[var(--muted)] hover:text-[var(--paper)]"
                >
                  Skip for now — I&apos;ll connect from Settings
                </button>
              </>
            }
          />
        )}

        {current === "keys" && (
          <Step
            title="Get your Plaid keys"
            back={() => setStep("choose")}
            next={() => setStep("enter")}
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
                    <A href="https://dashboard.plaid.com/signup">dashboard.plaid.com</A>.
                  </Walk>
                  <Walk n={2}>
                    Open{" "}
                    <A href="https://dashboard.plaid.com/developers/keys">Developers → Keys</A> and copy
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

        {current === "enter" && (
          <Step
            title="Enter your keys"
            back={() => setStep("keys")}
            body={
              <>
                <p className="mb-5">
                  Paste your keys below. budgetr verifies them with Plaid before saving — a bad pair
                  is never stored. You can change these later in Settings.
                </p>
                <ApiKeysForm
                  initial={{
                    hasPlaidKeys: initial.hasPlaidKeys,
                    env: initial.env,
                    hasFinnhub: initial.hasFinnhub,
                    clientIdHint: initial.clientIdHint,
                  }}
                  saveLabel="Save & continue"
                  onSaved={() => setStep("connect")}
                />
              </>
            }
          />
        )}

        {current === "connect" && (
          <Step
            title="Connect a bank"
            back={() => setStep("enter")}
            body={
              <>
                <p className="mb-5">
                  Launch Plaid and connect a card, bank, or brokerage. In Sandbox, search any
                  institution and log in with <code className="mono">user_good</code> /{" "}
                  <code className="mono">pass_good</code>.
                </p>
                <PlaidLink onConnected={() => setStep("done")} />
                <button
                  type="button"
                  onClick={() => router.push("/overview")}
                  className="mt-5 block text-sm text-[var(--muted)] hover:text-[var(--paper)]"
                >
                  Skip for now — I&apos;ll connect from the dashboard
                </button>
              </>
            }
          />
        )}

        {current === "done" && (
          <div className="text-center">
            <span className="mx-auto grid h-14 w-14 place-items-center rounded-2xl border border-[color-mix(in_srgb,var(--jade)_40%,transparent)] bg-[color-mix(in_srgb,var(--jade)_10%,transparent)] text-[var(--jade)]">
              <CheckCircle2 size={26} />
            </span>
            <h2 className="mt-5 font-display text-3xl tracking-tight">You&apos;re all set</h2>
            <p className="mx-auto mt-3 max-w-sm text-[var(--muted)]">
              budgetr is connected. Let&apos;s pull your first sync and open your dashboard.
            </p>
            <div className="mt-8 flex justify-center">
              <Button variant="primary" onClick={finish} disabled={syncing}>
                {syncing ? <Loader2 size={15} className="animate-spin" /> : <ArrowRight size={15} />}
                {syncing ? "Syncing…" : "Sync & open dashboard"}
              </Button>
            </div>
          </div>
        )}
      </Card>
    </div>
  );
}

/** One of the two connection choices on the "choose" step. */
function ChoiceCard({
  title,
  badge,
  selected,
  onClick,
  children,
}: {
  title: string;
  badge: string;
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
        <span className="rounded-full border border-line px-2 py-0.5 text-[11px] font-normal text-[var(--muted)]">
          {badge}
        </span>
        <ArrowRight size={14} className="ml-auto text-[var(--muted)]" />
      </span>
      <span className="mt-1 block text-[13px] text-[var(--muted)]">{children}</span>
    </button>
  );
}
