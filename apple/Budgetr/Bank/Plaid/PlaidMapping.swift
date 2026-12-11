import Foundation

/// Plaid objects → provider-neutral `Bank*` values (web/lib/sync.ts
/// refreshAccounts / syncTransactions / syncInvestments).
///
/// Plaid already speaks the ledger's conventions — transaction amount > 0 is
/// money out, credit/loan `current` is the positive amount owed — so values pass
/// through; only ids are namespaced and the account type is narrowed.
enum PlaidMapping {
    static func accountId(_ plaidAccountId: String) -> String { "plaid:\(plaidAccountId)" }
    static func transactionId(_ plaidTransactionId: String) -> String { "plaid:\(plaidTransactionId)" }
    static func securityId(_ plaidSecurityId: String) -> String { "plaid:\(plaidSecurityId)" }
    static func connectionId(itemId: String) -> String { "plaid:\(itemId)" }

    /// depository | credit | investment | loan | other. `brokerage` is Plaid's
    /// pre-2018 name for investment; `payroll` and anything new → other.
    static func accountType(_ raw: String?) -> String {
        switch raw?.lowercased() {
        case "depository": return "depository"
        case "credit": return "credit"
        case "loan": return "loan"
        case "investment", "brokerage": return "investment"
        default: return "other"
        }
    }

    static func currency(_ iso: String?) -> String? {
        guard let iso = iso?.trimmingCharacters(in: .whitespaces), !iso.isEmpty else { return nil }
        return iso.uppercased()
    }

    static func noNegativeZero(_ v: Double) -> Double { v == 0 ? 0 : v }

    static func transaction(_ t: PlaidAPI.Transaction) -> BankTransaction {
        let name = [t.name, t.merchantName]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Transaction"
        return BankTransaction(
            id: transactionId(t.transactionId),
            accountId: accountId(t.accountId),
            amount: noNegativeZero(t.amount),
            isoCurrencyCode: currency(t.isoCurrencyCode),
            date: String(t.date.prefix(10)),
            name: name,
            merchantName: t.merchantName.flatMap { $0.isEmpty ? nil : $0 },
            pending: t.pending ?? false,
            category: t.personalFinanceCategory?.primary,
            categoryDetailed: t.personalFinanceCategory?.detailed,
            paymentChannel: t.paymentChannel
        )
    }

    static func account(_ a: PlaidAPI.Account, institutionName: String?, transactions: [BankTransaction], holdings: [BankHolding]) -> BankAccount {
        BankAccount(
            id: accountId(a.accountId),
            name: a.name ?? a.officialName ?? "Account",
            institutionName: institutionName,
            type: accountType(a.type),
            subtype: a.subtype,
            currentBalance: a.balances?.current.map(noNegativeZero),
            availableBalance: a.balances?.available.map(noNegativeZero),
            isoCurrencyCode: currency(a.balances?.isoCurrencyCode),
            balanceDate: a.balances?.lastUpdatedDatetime.flatMap(parseDateTime),
            transactions: transactions,
            holdings: holdings
        )
    }

    /// Holdings joined to their securities, keyed by namespaced account id.
    static func holdings(_ response: PlaidAPI.HoldingsResponse) -> [String: [BankHolding]] {
        let securities = Dictionary(response.securities.map { ($0.securityId, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [String: [BankHolding]] = [:]
        for h in response.holdings {
            let account = accountId(h.accountId)
            let security = securityId(h.securityId)
            let s = securities[h.securityId]
            out[account, default: []].append(BankHolding(
                id: "\(account):\(security)",
                accountId: account,
                securityId: security,
                symbol: s?.tickerSymbol,
                name: s?.name,
                quantity: noNegativeZero(h.quantity ?? 0),
                costBasis: h.costBasis,
                price: h.institutionPrice,
                value: h.institutionValue,
                isoCurrencyCode: currency(h.isoCurrencyCode ?? s?.isoCurrencyCode)
            ))
        }
        return out
    }

    /// Web `connectionLabel`-style: the institution, else "Plaid".
    static func institutionLabel(_ name: String?) -> String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Plaid" : trimmed
    }

    static func parseDateTime(_ raw: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: raw) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: raw)
    }

    /// "YYYY-MM-DD" (UTC) → the start of that day.
    static func day(_ ymd: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f.date(from: String(ymd.prefix(10)))
    }
}
