import Foundation

/// The payee key a rule is made under, and the safety policy for
/// person-to-person payees.
enum CategoryRuleKey {
    /// The key a rule for this transaction would use, or nil when no rule may
    /// be made for it.
    ///
    /// - Ordinary merchants: the `PayeeNormalizer` key, cut back to the bundled
    ///   table's merchant name when the table knows the merchant (so a rule made
    ///   on "Blue Bottle Coffee Oakland" covers every Blue Bottle descriptor).
    /// - Person-to-person payees ("Venmo …", "Zelle to …"): the full key, and
    ///   only when it still names someone once the rail words are removed —
    ///   never a blanket `venmo` / `zelle` rule.
    static func make(name: String, merchantName: String?, table: BundledMerchantTable = .shared) -> String? {
        guard let key = PayeeNormalizer.key(name: name, merchantName: merchantName) else { return nil }
        if PersonToPersonFilter.isPersonToPerson(name: name, merchantName: merchantName) {
            return isSpecificPersonToPerson(key) ? key : nil
        }
        if let match = table.lookup(key: key) { return match.entry }
        return key
    }

    /// True when a person-to-person key has at least one token left that is
    /// not a rail, a direction or a generic payment word — i.e. a name.
    static func isSpecificPersonToPerson(_ key: String) -> Bool {
        key.split(separator: " ").contains { tok in
            tok.count >= 2 && !genericPersonToPersonTokens.contains(String(tok))
        }
    }

    /// Display text for a key: "blue bottle" → "Blue Bottle".
    static func displayName(_ key: String) -> String {
        key.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }

    /// Whether `rule` covers `key`: equal, or a whole-token prefix of it.
    static func covers(_ rule: String, _ key: String) -> Bool {
        key == rule || key.hasPrefix(rule + " ")
    }

    static let genericPersonToPersonTokens: Set<String> = [
        "venmo", "zelle", "cash", "app", "cashapp", "square", "sq", "apple", "paypal", "pypl", "pp",
        "popmoney", "pmnt", "pmt", "pymt", "payment", "payments", "pay", "paid", "transfer", "trnsfr", "tfr",
        "xfer", "inst", "instant", "to", "from", "for", "sent", "send", "received", "receive", "request",
        "requested", "cashout", "out", "in", "p2p", "online", "mobile", "internet", "banking",
        "bank", "web", "id", "ref", "conf", "confirmation", "keep", "the", "change", "keepthechange",
        "check", "chk", "cheque", "deposit", "withdrawal", "western", "union", "moneygram", "remitly",
        "xoom", "worldremit", "debit", "credit", "card", "purchase", "inc", "llc", "co", "com",
    ]
}

/// The user's rules as the estimator's first step, and the lookup the
/// auto-categoriser uses to apply them to new transactions.
///
/// The longest matching rule wins (`blue bottle coffee` over `blue bottle`).
struct UserRuleMatcher: UserRuleMatching {
    let rules: [CategoryRule]
    /// `CDCategory.id` → `plaidPrimary`, for the estimator's vocabulary keys.
    let categoryKeys: [String: String]

    init(rules: [CategoryRule], categoryKeys: [String: String] = [:]) {
        // Longest first, so the first cover is the most specific.
        self.rules = rules.sorted { $0.payeeKey.count > $1.payeeKey.count }
        self.categoryKeys = categoryKeys
    }

    /// The rule for a payee key, if any.
    func rule(forKey key: String?) -> CategoryRule? {
        guard let key else { return nil }
        return rules.first { CategoryRuleKey.covers($0.payeeKey, key) }
    }

    /// The rule for a transaction's payee. A person-to-person payee only takes
    /// a rule that itself names someone, so a merchant rule like `apple` never
    /// reaches "Apple Cash … to Sam".
    func rule(for payee: PayeeQuery) -> CategoryRule? { rule(for: payee, key: payee.key) }

    private func rule(for payee: PayeeQuery, key: String?) -> CategoryRule? {
        guard let r = rule(forKey: key) else { return nil }
        if payee.isPersonToPerson && !CategoryRuleKey.isSpecificPersonToPerson(r.payeeKey) { return nil }
        return r
    }

    // UserRuleMatching: a rule whose category has no vocabulary key (one the
    // user made up) can't be expressed as an estimate and is skipped here; the
    // auto-categoriser applies those by id instead.
    func categoryKey(for payee: PayeeQuery, key: String?) -> String? {
        rule(for: payee, key: key).flatMap { categoryKeys[$0.categoryId] }
    }
}
