"use client";

/**
 * The first-run setup screens that aren't about connecting a bank: look and
 * currency, the sync schedule, first budgets, the phone. Each saves through the
 * same server action Settings uses, so everything here can be changed there.
 */

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { CompanionCard } from "@/components/companion-card";
import { CurrencySwitcher } from "@/components/currency-switcher";
import { Step } from "@/components/onboarding/onboarding-steps";
import { ThemeSegmented } from "@/components/theme-toggle";
import { SettingRow, SettingRows } from "@/app/(app)/settings/setting-row";
import { setBudget } from "@/lib/actions";
import { setAutoSync } from "@/lib/actions-settings";
import type { Theme } from "@/lib/theme";

type Nav = { next: () => void; back?: () => void };

export function PreferencesStep({ theme, currency, ...nav }: Nav & { theme: Theme; currency: string }) {
  return (
    <Step
      title="Make it yours"
      {...nav}
      body={
        <SettingRows className="border-t border-line">
          <SettingRow title="Theme" control={<ThemeSegmented initialTheme={theme} />}>
            System follows your Mac.
          </SettingRow>
          <SettingRow title="Currency" control={<CurrencySwitcher current={currency} />}>
            Account balances and net worth are converted to it.
          </SettingRow>
        </SettingRows>
      }
    />
  );
}

export function SyncStep({
  hours,
  options,
  ...nav
}: Nav & { hours: number; options: { hours: number; label: string }[] }) {
  const router = useRouter();
  const [picked, setPicked] = useState(hours);
  const [busy, start] = useTransition();

  return (
    <Step
      title="How often should budgetr check your banks?"
      {...nav}
      body={
        <>
          <p>
            New transactions and balances come in on this schedule while budgetr is open. With it
            off, they come in when you press Sync.
          </p>
          <div role="radiogroup" aria-label="Sync schedule" className="mt-5 grid gap-2 sm:grid-cols-2">
            {options.map((o) => {
              const on = o.hours === picked;
              return (
                <button
                  key={o.hours}
                  type="button"
                  role="radio"
                  aria-checked={on}
                  disabled={busy}
                  onClick={() => {
                    setPicked(o.hours);
                    start(async () => {
                      await setAutoSync(o.hours);
                      router.refresh();
                    });
                  }}
                  className={`rounded-xl border px-4 py-3 text-left transition-colors hover:border-[var(--brass-dim)] ${
                    on
                      ? "border-[var(--brass-dim)] bg-[var(--panel-2)] text-[var(--paper)]"
                      : "border-line text-[var(--muted)]"
                  }`}
                >
                  {o.label}
                </button>
              );
            })}
          </div>
          <p className="mt-4 text-[13px] text-[var(--muted)]">
            If you connected with Plaid, some of its plans bill for each balance check.
          </p>
        </>
      }
    />
  );
}

export type StarterBudget = {
  id: string;
  name: string;
  /** Spent in the last 30 days, 0 before any transactions are in. */
  spend30: number;
  amount: number | null;
};

export function BudgetStep({
  budgets,
  next,
  back,
}: Nav & { budgets: StarterBudget[] }) {
  const [values, setValues] = useState<Record<string, string>>(() =>
    Object.fromEntries(budgets.map((b) => [b.id, b.amount ? String(b.amount) : ""])),
  );
  const [error, setError] = useState<string | null>(null);
  const [saving, start] = useTransition();

  const save = () => {
    const parsed = budgets.map((b) => ({ ...b, value: Number(values[b.id].replace(/,/g, "") || 0) }));
    if (parsed.some((b) => !Number.isFinite(b.value) || b.value < 0)) {
      setError("Use plain numbers, or leave a category blank.");
      return;
    }
    start(async () => {
      try {
        for (const b of parsed) {
          if (b.value !== (b.amount ?? 0)) await setBudget(b.id, b.value);
        }
        setError(null);
        next();
      } catch {
        setError("Couldn't save your budgets. Please try again.");
      }
    });
  };

  return (
    <Step
      title="Set a few monthly budgets"
      back={back}
      next={save}
      nextLabel={saving ? "Saving…" : "Continue"}
      nextDisabled={saving}
      body={
        <>
          <p>Fill in the ones you want to keep an eye on. Leave the rest blank.</p>
          <div className="mt-5 border-t border-line">
            {budgets.map((b) => (
              <label key={b.id} className="flex items-center gap-4 border-b border-line py-2.5">
                <span className="min-w-0 flex-1">
                  <span className="block font-medium">{b.name}</span>
                  {b.spend30 > 0 && (
                    <span className="block text-[13px] text-[var(--muted)]">
                      ${Math.round(b.spend30).toLocaleString("en-US")} spent in the last 30 days
                    </span>
                  )}
                </span>
                {/* Budgets are kept in dollars whatever the display currency. */}
                <span className="text-sm text-[var(--muted)]">$</span>
                <input
                  type="text"
                  inputMode="decimal"
                  value={values[b.id]}
                  onChange={(e) => setValues((v) => ({ ...v, [b.id]: e.target.value }))}
                  placeholder="No limit"
                  aria-label={`Monthly budget for ${b.name}`}
                  className="tabular h-10 w-28 rounded-lg border border-line bg-[var(--panel)] px-3 text-right text-sm outline-none focus:border-[var(--brass-dim)]"
                />
              </label>
            ))}
          </div>
          {error && <p className="mt-3 text-[var(--coral)]">{error}</p>}
        </>
      }
    />
  );
}

export function PhoneStep({
  status,
  ...nav
}: Nav & { status: React.ComponentProps<typeof CompanionCard>["initial"] }) {
  return (
    <Step
      title="See it on your iPhone"
      {...nav}
      body={
        <>
          <p>
            Optional. With budgetr on your iPhone, choose &ldquo;Pair with your Mac&rdquo; there and
            scan the code from here.
          </p>
          <div className="mt-5 border-t border-line">
            <CompanionCard initial={status} />
          </div>
        </>
      }
    />
  );
}
