/**
 * Suggest where each source category lands in budgetr — pure, no DB.
 *
 * Two strategies, because the sources mean different things by "category":
 *  - Budgeting apps (YNAB, Actual): the categories are the user's own system, so
 *    anything without an exact match becomes a new budgetr category with the
 *    same name. Collapsing "Groceries" and "Restaurants" into one bucket would
 *    throw away the detail they built.
 *  - Bank CSVs: the bank's labels ("Food & Drink", "Gas") are generic, so they
 *    map onto budgetr's built-in categories by keyword, else stay uncategorized.
 * The review screen shows every suggestion and the user can change any of them.
 */

export type BudgetrCategory = {
  id: string;
  name: string;
  group: string; // income | spending | transfer
  plaidPrimary: string | null;
  archived?: boolean;
};

export type CategoryChoice =
  | { kind: "existing"; categoryId: string }
  | { kind: "create"; name: string; group: "income" | "spending" | "transfer" }
  | { kind: "none" };

/** Split "Group: Name" into its parts (Actual/YNAB labels); plain labels have no group. */
export function splitLabel(label: string): { group: string | null; leaf: string } {
  const i = label.indexOf(": ");
  return i > 0 ? { group: label.slice(0, i).trim(), leaf: label.slice(i + 2).trim() } : { group: null, leaf: label.trim() };
}

const KEYWORDS: [RegExp, string][] = [
  [/inflow|ready to assign|to be budgeted|income|paycheck|salary|payroll|wages|bonus|dividend|interest income/i, "INCOME"],
  [/credit card payment|card payment|transfer|savings contribution/i, "TRANSFER_OUT"],
  [/loan|mortgage payment|student|debt payment|car payment/i, "LOAN_PAYMENTS"],
  [/fee|interest charge|finance charge|overdraft|\batm\b/i, "BANK_FEES"],
  [/grocer|supermarket|restaurant|dining|food|drink|coffee|cafe|\bbars?\b|takeout|fast food|lunch/i, "FOOD_AND_DRINK"],
  [/rent|mortgage|utilit|electric|water|internet|phone|mobile|cable|trash|housing|power bill|gas bill/i, "RENT_AND_UTILITIES"],
  [/\bgas\b|fuel|\bauto\b|\bcars?\b|transport|uber|lyft|taxi|parking|transit|toll|commute/i, "TRANSPORTATION"],
  [/travel|vacation|hotel|flight|airline|airbnb|lodging/i, "TRAVEL"],
  [/medical|health|doctor|pharmacy|dental|vision|hospital|therapy/i, "MEDICAL"],
  [/entertain|movie|music|stream|\bgam(e|es|ing)\b|hobb|concert|sport|recreation|\bfun\b/i, "ENTERTAINMENT"],
  [/personal care|hair|beauty|gym|fitness|spa|salon/i, "PERSONAL_CARE"],
  [/home|household|furnish|garden|maintenance|repair|improvement/i, "HOME_IMPROVEMENT"],
  [/insurance|service|childcare|daycare|education|tuition|subscription|software|legal|professional/i, "GENERAL_SERVICES"],
  [/gift|charit|donat|\btax(es)?\b|government|church|tithe/i, "GOVERNMENT_AND_NON_PROFIT"],
  [/shop|merchandise|cloth|apparel|amazon|electronics|general|retail|\bpets?\b/i, "GENERAL_MERCHANDISE"],
];

function norm(s: string): string {
  return s.toLowerCase().replace(/&/g, "and").replace(/[^a-z0-9]+/g, " ").trim();
}

export function suggestCategoryMap(
  labels: string[],
  existing: BudgetrCategory[],
  strategy: "budgetApp" | "bank",
): Record<string, CategoryChoice> {
  const live = existing.filter((c) => !c.archived);
  const byName = new Map(live.map((c) => [norm(c.name), c.id] as const));
  const byPlaid = new Map(live.filter((c) => c.plaidPrimary).map((c) => [c.plaidPrimary!, c.id] as const));
  const out: Record<string, CategoryChoice> = {};

  // Leaf names that appear under more than one group need the group to stay distinct.
  const leafCount = new Map<string, number>();
  for (const l of labels) {
    const leaf = norm(splitLabel(l).leaf);
    leafCount.set(leaf, (leafCount.get(leaf) ?? 0) + 1);
  }

  for (const label of labels) {
    const { group, leaf } = splitLabel(label);
    const exact = byName.get(norm(label)) ?? byName.get(norm(leaf));
    if (exact) {
      out[label] = { kind: "existing", categoryId: exact };
      continue;
    }
    const isIncome = /^inflow\b/i.test(label) || /income/i.test(group ?? "") || KEYWORDS[0][0].test(leaf);
    if (isIncome && byPlaid.has("INCOME")) {
      out[label] = { kind: "existing", categoryId: byPlaid.get("INCOME")! };
      continue;
    }
    if (/credit card payments/i.test(group ?? "") && byPlaid.has("TRANSFER_OUT")) {
      out[label] = { kind: "existing", categoryId: byPlaid.get("TRANSFER_OUT")! };
      continue;
    }
    if (strategy === "budgetApp") {
      const dup = (leafCount.get(norm(leaf)) ?? 0) > 1;
      out[label] = { kind: "create", name: dup && group ? `${group}: ${leaf}` : leaf, group: "spending" };
      continue;
    }
    const hit = KEYWORDS.find(([re]) => re.test(label));
    const id = hit ? byPlaid.get(hit[1]) : undefined;
    out[label] = id ? { kind: "existing", categoryId: id } : { kind: "none" };
  }
  return out;
}

/** The built-in category a transfer lands in, by direction (Plaid sign). */
export function transferCategoryId(existing: BudgetrCategory[], amount: number): string | null {
  const want = amount > 0 ? "TRANSFER_OUT" : "TRANSFER_IN";
  return existing.find((c) => c.plaidPrimary === want && !c.archived)?.id ?? null;
}
