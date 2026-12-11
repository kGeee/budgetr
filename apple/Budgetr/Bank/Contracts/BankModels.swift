import Foundation

// Provider-neutral bank data — what a `BankSource` returns and `LedgerSyncing`
// writes. Phase 0 contract; every phase codes against these, nobody edits them
// without telling the others.
//
// The conventions are the web's (web/lib/integrations/simplefin.ts,
// web/lib/simplefin-sync.ts, web/db/schema.ts), so a ledger filled on the phone
// is row-for-row what the Mac would have written:
//
//  * SIGNS — Plaid convention throughout:
//      - `BankTransaction.amount`: POSITIVE = money LEAVING the account
//        (spending), NEGATIVE = money entering (income, refunds). SimpleFIN
//        reports the opposite (positive = into the account), so its client
//        negates. No -0: a zero amount is stored as 0.
//      - `BankAccount.currentBalance` / `availableBalance`: liabilities
//        (`credit`, `loan`) are the POSITIVE amount owed; assets as-is.
//        SimpleFIN reports owed money as negative, so its client flips
//        liabilities (web `storedBalance`).
//      - Balance snapshots (written by ledger sync, not carried here) are
//        SIGNED: liabilities negative (web `signedBalance`).
//  * IDS — stable across syncs and across reconnecting with a new token:
//      - SimpleFIN account:      "sfin:<simplefin account id>"
//      - SimpleFIN transaction:  "sfin:<simplefin account id>:<simplefin txn id>"
//      - SimpleFIN connection:   "sfin_" + first 16 hex of SHA-256(Access URL)
//      - Plaid: Plaid's own account_id / transaction_id / item_id.
//  * DATES — `BankTransaction.date` is "YYYY-MM-DD" in UTC: the posted time, or
//    for a pending one (SimpleFIN `posted == 0`) `transacted_at`, else the fetch
//    time.
//  * TYPES — `BankAccount.type` is one of depository | credit | investment |
//    loan | other. SimpleFIN doesn't say, so its client infers type + subtype
//    from the name (web `inferAccountType`). Ledger sync keeps the type an
//    existing account already has; inference is for new rows only.
//
// apple/Tests/Fixtures/simplefin-accounts.json is a raw SimpleFIN response and
// simplefin-expected.json is what the web makes of it under these rules.

/// Which aggregator a connection goes through.
enum BankProviderKind: String, Codable, CaseIterable, Sendable {
    case simplefin
    case plaid
}

/// What a provider can supply beyond accounts, balances and transactions.
struct BankCapabilities: OptionSet, Codable, Hashable, Sendable {
    let rawValue: Int
    init(rawValue: Int) { self.rawValue = rawValue }

    /// Transactions arrive with a provider category (Plaid
    /// personal_finance_category). SimpleFIN: no — rows land uncategorised.
    static let categories = BankCapabilities(rawValue: 1 << 0)
    /// The provider detects recurring streams. SimpleFIN: no.
    static let recurring = BankCapabilities(rawValue: 1 << 1)
    /// Brokerage positions. SimpleFIN: unofficial (some servers send them).
    static let holdings = BankCapabilities(rawValue: 1 << 2)
}

/// One account as the provider reports it, already in ledger conventions.
struct BankAccount: Codable, Equatable, Identifiable, Sendable {
    /// Stable ledger id (see IDS above).
    let id: String
    var name: String
    /// The bank this account belongs to (SimpleFIN connection name), if known.
    var institutionName: String?
    /// depository | credit | investment | loan | other
    var type: String
    var subtype: String?
    /// Plaid convention: liabilities are the positive amount owed.
    var currentBalance: Double?
    var availableBalance: Double?
    /// ISO 4217, upper-case; nil for a custom (URL) currency.
    var isoCurrencyCode: String?
    /// When the provider says the balance was true.
    var balanceDate: Date?
    var transactions: [BankTransaction]
    /// Empty unless the provider has `.holdings`.
    var holdings: [BankHolding] = []
}

/// One transaction, already in ledger conventions.
struct BankTransaction: Codable, Equatable, Identifiable, Sendable {
    /// Stable ledger id (see IDS above).
    let id: String
    /// The owning `BankAccount.id`.
    let accountId: String
    /// Plaid convention: positive = money OUT of the account.
    var amount: Double
    var isoCurrencyCode: String?
    /// "YYYY-MM-DD", UTC.
    var date: String
    /// Display text: the description, else the payee, else "Transaction".
    var name: String
    var merchantName: String?
    var pending: Bool
    /// Plaid personal_finance_category.primary; always nil from SimpleFIN.
    var category: String? = nil
    var categoryDetailed: String? = nil
    var paymentChannel: String? = nil
}

/// A brokerage position (only from providers with `.holdings`).
struct BankHolding: Codable, Equatable, Identifiable, Sendable {
    /// Stable ledger id: "<accountId>:<securityId>".
    let id: String
    let accountId: String
    /// Stable security id ("sfin:sym:<SYMBOL>" when the provider has none).
    let securityId: String
    var symbol: String?
    var name: String?
    var quantity: Double
    /// Total cost, dollars.
    var costBasis: Double?
    /// Unit price the institution reports.
    var price: Double?
    /// Market value, dollars.
    var value: Double?
    var isoCurrencyCode: String?
}

/// Something the provider asked us to show the user, verbatim (SimpleFIN
/// `errlist` / v1 `errors`). Data still arrived; the connection just needs a
/// look. Ledger sync marks the connection `.error` with these as the reason.
struct BankProviderMessage: Codable, Equatable, Sendable {
    /// Provider code, e.g. "con.auth"; nil for v1 string errors.
    var code: String?
    /// Display-ready, already prefixed with the bank name when the provider tied
    /// it to a connection ("Chase: Re-authenticate at your bank."). Show as-is.
    var text: String
    var accountId: String? = nil
}

/// Everything one fetch of one connection returned.
struct BankSnapshot: Codable, Equatable, Sendable {
    let provider: BankProviderKind
    /// When the fetch completed — ledger sync stamps lastSyncAt and the
    /// per-day balance snapshot (UTC date of this instant) from it.
    let fetchedAt: Date
    /// The window requested. Ledger sync drops pending rows inside it that the
    /// provider no longer lists (pending → posted cleanup).
    let windowStart: Date
    let windowEnd: Date
    /// Connection display label: its banks, briefly ("Chase, Fidelity",
    /// "A, B +2 more", "SimpleFIN" when unknown) — web `connectionLabel`.
    let institutionName: String
    let accounts: [BankAccount]
    let messages: [BankProviderMessage]
}
