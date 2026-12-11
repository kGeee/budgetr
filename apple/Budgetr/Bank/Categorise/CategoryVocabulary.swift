import Foundation

/// The category lookup's vocabulary: Plaid `personal_finance_category.primary`
/// keys, exactly the ones the default categories are seeded with
/// (web/lib/seed-categories-data.ts `CATEGORY_SEED`, mirrored by
/// `SampleData.categories`). Every estimate's `categoryKey` is one of these, so
/// it maps onto `CDCategory.plaidPrimary` without translation.
///
/// The server (services/categorize/src/vocabulary.ts) holds the same list; both
/// sides' tests check it against services/categorize/contract/wire-example.json.
enum CategoryVocabulary {
    static let keys: [String] = [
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
    ]

    static let keySet: Set<String> = Set(keys)

    static func isValid(_ key: String) -> Bool { keySet.contains(key) }
}
