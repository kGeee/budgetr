/**
 * First-run setup: the flow each choice goes through, and the gate against a
 * real (scratch) database — new installs in, everyone else out.
 */
import { beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import {
  ONBOARDING_SOURCES,
  ONBOARDING_STAGES,
  nextStep,
  parseProgress,
  previousStep,
  resumeAt,
  stageOf,
  type OnboardingStep,
} from "@/lib/onboarding";

let seedReimbursableCategory: () => number;

vi.mock("next/cache", () => ({ revalidatePath: () => {} }));

describe("flow", () => {
  it.each(ONBOARDING_SOURCES)("%s reaches done without the progress bar going backwards", (source) => {
    let step: OnboardingStep = "welcome";
    for (let i = 0; i < 20 && step !== "done"; i++) {
      const next = nextStep({ step, source });
      expect(stageOf(next)).toBeGreaterThanOrEqual(stageOf(step));
      expect(previousStep({ step: next, source }, false)).toBe(step);
      step = next;
    }
    expect(step).toBe("done");
    expect(stageOf("done")).toBe(ONBOARDING_STAGES.length - 1);
  });

  it("only asks about a sync schedule when something is connected", () => {
    expect(nextStep({ step: "choose", source: "import" })).toBe("budget");
    expect(nextStep({ step: "simplefin", source: "simplefin" })).toBe("sync");
  });

  it("ignores a saved position it can't use", () => {
    expect(parseProgress(null)).toBeNull();
    expect(parseProgress("nope")).toBeNull();
    expect(parseProgress("null")).toBeNull();
    expect(parseProgress('{"step":"keys","source":"simplefin"}')).toBeNull();
    expect(parseProgress('{"step":"keys","source":"plaid"}')).toEqual({ step: "keys", source: "plaid" });
  });

  it("resumes past connecting once a bank is linked", () => {
    expect(resumeAt({ step: "connect", source: "plaid" }, true).step).toBe("sync");
    expect(resumeAt({ step: "connect", source: "plaid" }, false).step).toBe("connect");
    expect(resumeAt({ step: "budget", source: "plaid" }, true).step).toBe("budget");
  });
});

describe("gate", () => {
  let db: typeof import("@/db")["db"];
  let s: typeof import("@/db/schema");
  let state: typeof import("@/lib/onboarding-state");
  let demo: typeof import("@/lib/demo-data");
  let cfg: typeof import("@/lib/app-config");

  beforeAll(async () => {
    // DEMO_DB routes @/db at a throwaway temp file; dropped again once it's open
    // so the gate sees an ordinary install.
    process.env.DEMO_DB = "1";
    db = (await import("@/db")).db;
    delete process.env.DEMO_DB;
    s = await import("@/db/schema");
    state = await import("@/lib/onboarding-state");
    demo = await import("@/lib/demo-data");
    cfg = await import("@/lib/app-config");
    ({ seedReimbursableCategory } = await import("@/lib/seed-categories-data"));
  });

  beforeEach(() => {
    demo.wipeFinancialData();
    db.delete(s.appSettings).run();
    db.delete(s.categories).run();
  });

  const link = () =>
    db.insert(s.items).values({ id: "item_1", accessToken: "x", createdAt: new Date(), updatedAt: new Date() }).run();

  it("holds a new install in setup, with categories and no sample data", () => {
    // Migrations leave this one row behind, so "is the table empty" is no test.
    seedReimbursableCategory();
    expect(demo.ensureFirstRunDemo()).toBe(false);
    expect(state.needsOnboarding()).toBe(true);
    expect(state.hasFinancialData()).toBe(false);
    expect(db.select().from(s.categories).all().length).toBeGreaterThan(10);
  });

  it("keeps going after a bank is linked, until finished", () => {
    state.needsOnboarding();
    link();
    expect(state.needsOnboarding()).toBe(true);
    state.finishOnboarding();
    expect(state.needsOnboarding()).toBe(false);
  });

  it("never shows to an install that already has data or already ran", () => {
    link();
    expect(state.needsOnboarding()).toBe(false);
    demo.wipeFinancialData();
    expect(state.needsOnboarding()).toBe(false);
  });

  it("loads sample data on request, but never over real data", () => {
    state.needsOnboarding();
    link();
    expect(demo.startSampleData()).toBe(false);
    expect(db.select().from(s.items).all()).toHaveLength(1);

    demo.wipeFinancialData();
    expect(demo.startSampleData()).toBe(true);
    expect(cfg.isDemoMode()).toBe(true);
    expect(state.needsOnboarding()).toBe(false);
  });
});
