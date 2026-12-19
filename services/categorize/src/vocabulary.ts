/**
 * The fixed category vocabulary: Plaid `personal_finance_category.primary` keys,
 * exactly the default categories budgetr seeds (web/lib/seed-categories-data.ts).
 * The iPhone maps a key straight onto `CDCategory.plaidPrimary`.
 *
 * Mirrored by apple/Budgetr/Bank/Categorise/CategoryVocabulary.swift; both are
 * checked against contract/wire-example.json by the tests.
 */
export const CATEGORY_KEYS = [
  "INCOME",
  "TRANSFER_IN",
  "TRANSFER_OUT",
  "LOAN_PAYMENTS",
  "BANK_FEES",
  "ENTERTAINMENT",
  "FOOD_AND_DRINK",
  "GENERAL_MERCHANDISE",
  "HOME_IMPROVEMENT",
  "MEDICAL",
  "PERSONAL_CARE",
  "GENERAL_SERVICES",
  "GOVERNMENT_AND_NON_PROFIT",
  "TRANSPORTATION",
  "TRAVEL",
  "RENT_AND_UTILITIES",
] as const;

export type CategoryKey = (typeof CATEGORY_KEYS)[number];

const KEY_SET: ReadonlySet<string> = new Set(CATEGORY_KEYS);

export function isCategoryKey(value: unknown): value is CategoryKey {
  return typeof value === "string" && KEY_SET.has(value);
}

/** What each key covers — part of the (cached) system prompt. */
export const CATEGORY_GUIDE: Record<CategoryKey, string> = {
  INCOME: "Money coming in: payroll and payroll processors, interest, dividends, tax refunds, government benefits, gig-platform payouts.",
  TRANSFER_IN: "Money moved in from the user's own accounts or deposits that are not income (mobile/ATM deposits, transfers from savings).",
  TRANSFER_OUT: "Money moved out to the user's own accounts: ATM withdrawals, brokerage and crypto funding, savings transfers.",
  LOAN_PAYMENTS: "Repaying debt: credit card payments, mortgages, auto loans, student loans, personal loans, buy-now-pay-later installments.",
  BANK_FEES: "Fees charged by a bank: overdraft, ATM, monthly maintenance, foreign transaction, wire, late fees, interest charges.",
  ENTERTAINMENT: "Streaming video and music, games and game stores, movie theaters, concerts and tickets, amusement parks, news and media subscriptions.",
  FOOD_AND_DRINK: "Restaurants, fast food, coffee shops, bars, food delivery, groceries and supermarkets, liquor stores.",
  GENERAL_MERCHANDISE: "Retail and online shopping: department stores, marketplaces, clothing, electronics, discount stores, pet supplies, books, office supplies.",
  HOME_IMPROVEMENT: "Hardware and home-improvement stores, furniture, mattresses, home security, pest control, repairs and contractors.",
  MEDICAL: "Pharmacies, doctors, dentists, eye care, labs, hospitals, telehealth, veterinary care.",
  PERSONAL_CARE: "Gyms and fitness, hair and beauty salons, spas and massage, laundry and dry cleaning, wellness apps.",
  GENERAL_SERVICES: "Insurance, shipping and postage, software and cloud subscriptions, education, childcare, storage, moving, legal and tax services.",
  GOVERNMENT_AND_NON_PROFIT: "Taxes and government agencies, fines and court fees, passports and permits, charities and donations.",
  TRANSPORTATION: "Fuel and EV charging, rideshare and taxis, public transit, tolls, parking, car maintenance and parts.",
  TRAVEL: "Airlines, hotels, vacation rentals, travel agencies and booking sites, car rental, cruises.",
  RENT_AND_UTILITIES: "Rent and property-management portals, electricity, gas, water, trash, phone, internet, cable and satellite TV.",
};
