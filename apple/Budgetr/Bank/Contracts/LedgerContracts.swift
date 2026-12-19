import Foundation

/// What one `LedgerSyncing.apply` changed.
struct LedgerSyncResult: Equatable, Sendable {
    /// Accounts in the snapshot that were written.
    var accounts: Int = 0
    /// Transactions inserted / updated.
    var added: Int = 0
    var modified: Int = 0
    /// Stale pending rows deleted (pending → posted cleanup).
    var removed: Int = 0
    /// Provider messages recorded on the connection (`BankProviderMessage.text`).
    var warnings: [String] = []
}

/// Writes a `BankSnapshot` into the Core Data ledger.
///
/// Implemented by phase 2 (`Budgetr/Bank/LedgerSync/`). Called by phase 3's
/// refresh coordinator after a successful `BankSource.fetch`. Mirrors
/// web/lib/simplefin-sync.ts `writeAccountSet` + the `items` update after it:
///  * upsert accounts by id onto the connection's `CDItem` (`source` = provider);
///    an existing account keeps its type/subtype and user overlay (`excluded`);
///    an account seen under another connection moves to this one;
///  * one `CDBalanceSnapshot` per account per UTC day of `fetchedAt` (signed:
///    liabilities negative), updated in place on a second sync that day;
///  * upsert transactions by id, overwriting only provider fields (amount,
///    currency, date, name, merchantName, pending) so user overlays (category,
///    reviewed, notes, tags) survive; then delete pending rows of that account
///    dated inside the snapshot window that the provider no longer lists;
///  * stamp the `CDItem`: institutionName, lastSyncAt = fetchedAt, and
///    status "error" + error "simplefin:<messages joined by ' · '>" when there are
///    messages, else status "active" + error nil.
/// Must be idempotent: applying the same snapshot twice changes nothing more.
protocol LedgerSyncing {
    /// - Throws: Core Data save errors only; nothing partial is saved on throw.
    func apply(_ snapshot: BankSnapshot, connectionId: String) throws -> LedgerSyncResult
}

/// A connection's health, as stored on `CDItem.status`.
enum BankConnectionStatus: String, Codable, Sendable {
    /// Last sync landed with no provider messages.
    case active
    /// Last sync failed, or landed with provider messages; see `lastError`.
    case error
}

/// One bank connection, as the connect/settings screens list it.
struct BankConnection: Codable, Equatable, Identifiable, Sendable {
    /// `CDItem.id` (see IDS in BankModels.swift).
    let id: String
    let provider: BankProviderKind
    /// `CDItem.institutionName` — "Chase, Fidelity", "SimpleFIN" before the first sync.
    var displayName: String
    var status: BankConnectionStatus
    /// Last successful fetch (`CDItem.lastSyncAt`); nil until the first one lands.
    var lastSyncAt: Date?
    /// `CDItem.error`: a `BankSourceError.code`, or "simplefin:<provider text>".
    /// Turn into words with `BankConnection.describe(error:)`.
    var lastError: String?
    var accountCount: Int

    /// The user-facing sentence for a stored `lastError`.
    static func describe(error stored: String?) -> String? {
        guard let stored, !stored.isEmpty else { return nil }
        if stored.hasPrefix("simplefin:") { return String(stored.dropFirst("simplefin:".count)) }
        switch stored {
        case BankSourceError.setupTokenAlreadyUsed.code: return BankSourceError.setupTokenAlreadyUsed.userMessage
        case BankSourceError.authRevoked.code: return BankSourceError.authRevoked.userMessage
        case BankSourceError.paymentRequired.code: return BankSourceError.paymentRequired.userMessage
        case BankSourceError.badResponse.code: return BankSourceError.badResponse.userMessage
        case BankSourceError.transport("").code: return BankSourceError.transport("").userMessage
        default: return "The last sync failed (\(stored))."
        }
    }
}

/// Connection records (the `CDItem` rows) and their health.
///
/// Implemented by phase 2 (`Budgetr/Bank/LedgerSync/`, it owns Core Data writes).
/// Consumed by phase 3 (connect/settings UI, refresh coordinator). Successful
/// syncs are recorded by `LedgerSyncing.apply`; this records everything else.
protocol BankConnectionStore: AnyObject {
    func connections() throws -> [BankConnection]
    func connection(id: String) throws -> BankConnection?
    /// Creates the `CDItem` (or reactivates it: status active, error cleared)
    /// right after a credential is claimed — before the first fetch, so a failed
    /// first fetch still leaves a connection that the next refresh retries.
    func upsertConnection(id: String, provider: BankProviderKind, displayName: String, at: Date) throws
    /// Marks a failed sync: status error, error = `error.code`. `.rateLimited` is
    /// not a failure and must not be recorded.
    func recordFailure(id: String, error: BankSourceError, at: Date) throws
    /// Deletes the `CDItem` and (cascade) its accounts, transactions, snapshots.
    /// The caller also calls `BankConnecting.forget`.
    func removeConnection(id: String) throws
}
