import Foundation

/// Recognises person-to-person money movement — Venmo, Zelle, Cash App, Apple
/// Cash, PayPal transfers, bank transfers to / from a named person, checks.
///
/// These payees usually carry a person's name, so they are never sent off the
/// phone: `CategoryEstimator` skips the remote step (and its cache) for them.
/// The user's own rules still apply to them.
///
/// Errs on the side of matching: a false positive only costs one remote lookup,
/// a false negative would send someone's name to a server.
enum PersonToPersonFilter {

    /// Whether a transaction looks person-to-person. Checks the raw descriptor,
    /// the merchant name and the cleaned label, since each hides different clues
    /// (the cleaned Zelle label is "Zelle → Name", the raw one "ZELLE PAYMENT TO").
    static func isPersonToPerson(name: String, merchantName: String? = nil) -> Bool {
        let cleaned = TransactionNames.clean(name: name, merchantName: merchantName)
        return [name, merchantName ?? "", cleaned].contains(where: matches)
    }

    /// Whether a single piece of payee text looks person-to-person.
    static func matches(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let lower = text.lowercased()
        if lower.contains("→") || lower.contains("←") { return true }   // TransactionNames' transfer arrows
        return patterns.contains { TransactionNames.matches(lower, $0) }
    }

    private static let patterns: [String] = [
        #"\bvenmo\b"#,
        #"\bzelle\b"#,
        #"\bcash\s*app\b"#,
        #"\bsquare\s*cash\b"#,
        #"\bsq\s*\*?\s*cash\b"#,
        #"\bapple\s*cash\b"#,
        #"\bpaypal\s*(?:\*\s*)?(?:inst\s*xfer|instant\s*transfer|transfer|xfer|p2p)\b"#,
        #"\bpopmoney\b"#,
        #"\bp2p\b"#,
        #"\bxfer\b"#,
        #"\b(?:transfer|trnsfr|tfr)\s+(?:to|from)\b"#,
        #"\b(?:online|mobile|internet)\s+(?:banking\s+)?transfer\b"#,
        #"\bkeep\s?the\s?change\b"#,
        #"\b(?:western\s+union|moneygram|remitly|xoom|worldremit)\b"#,
        #"^\s*(?:check|chk|cheque)\b"#,
        #"\b(?:payment|pmt)\s+(?:to|from)\s+[a-z]+\s+[a-z]+\s*$"#,
    ]
}
