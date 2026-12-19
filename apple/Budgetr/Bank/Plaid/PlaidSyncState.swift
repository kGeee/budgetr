import Foundation

/// What a Plaid connection remembers between syncs, per connection id.
///
/// ## Why a two-phase cursor
/// `/transactions/sync` hands out each change once: after `next_cursor` is
/// used, the changes before it are never sent again. But `BankSource.fetch`
/// only returns a snapshot — the coordinator applies it afterwards, and that
/// can fail. So a fetch *stages* its new cursor (and pending set) next to the
/// committed one, stamped with the snapshot's `fetchedAt`. `LedgerSync` writes
/// that same instant to `CDItem.lastSyncAt`, which comes back as the next
/// fetch's `lastSuccessfulFetch`: if it has reached the staged stamp, the apply
/// landed and the staged state is promoted; otherwise it is dropped and the
/// fetch starts again from the committed cursor, so no change is lost.
///
/// ## Why the pending set
/// `LedgerSync` deletes a pending row inside the snapshot's window that the
/// snapshot no longer lists (and never deletes anything else). A cursor delta
/// lists only what changed, so every still-pending transaction is carried here
/// and re-sent with each snapshot; a pending one Plaid removed (it posted, or
/// dropped off) is then absent and inside the window, and LedgerSync deletes it.
struct PlaidSyncState: Codable, Equatable, Sendable {
    /// The cursor whose changes are known to be in the ledger. nil = start over.
    var cursor: String?
    /// Every transaction that is pending as of `cursor`.
    var pending: [BankTransaction] = []
    /// True once Plaid reported the historical pull complete (until then the
    /// source re-checks sooner, so a new connection fills in quickly).
    var historyReady: Bool = false
    var staged: Staged?
    /// The last time Plaid answered for this connection (throttle).
    var lastRequestAt: Date?

    struct Staged: Codable, Equatable, Sendable {
        var cursor: String
        var pending: [BankTransaction]
        var historyReady: Bool
        var fetchedAt: Date
    }

    /// Promotes or drops the staged fetch according to whether the ledger
    /// recorded it (see the type comment).
    func resolved(lastSuccessfulFetch: Date?) -> PlaidSyncState {
        guard let staged else { return self }
        var next = self
        next.staged = nil
        if let last = lastSuccessfulFetch, last.timeIntervalSince(staged.fetchedAt) >= -0.001 {
            next.cursor = staged.cursor
            next.pending = staged.pending
            next.historyReady = staged.historyReady
        }
        return next
    }
}

/// Persists `PlaidSyncState` in UserDefaults (inject a suite in tests). Holds
/// cursors and pending transactions — the same data the on-device ledger holds
/// — never keys or access tokens.
final class PlaidSyncStateStore: @unchecked Sendable {
    static let keyPrefix = "budgetr.plaid.sync."
    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load(connectionId: String) -> PlaidSyncState {
        lock.lock(); defer { lock.unlock() }
        guard let data = defaults.data(forKey: Self.keyPrefix + connectionId),
              let state = try? JSONDecoder().decode(PlaidSyncState.self, from: data) else { return PlaidSyncState() }
        return state
    }

    func save(_ state: PlaidSyncState, connectionId: String) {
        lock.lock(); defer { lock.unlock() }
        if let data = try? JSONEncoder().encode(state) {
            defaults.set(data, forKey: Self.keyPrefix + connectionId)
        }
    }

    func clear(connectionId: String) {
        lock.lock(); defer { lock.unlock() }
        defaults.removeObject(forKey: Self.keyPrefix + connectionId)
    }

    static let clientUserIdKey = "budgetr.plaid.clientUserId"

    /// Plaid's `user.client_user_id`: a random id per install, no personal data.
    func clientUserId() -> String {
        lock.lock(); defer { lock.unlock() }
        if let id = defaults.string(forKey: Self.clientUserIdKey), !id.isEmpty { return id }
        let id = "budgetr-" + UUID().uuidString.lowercased()
        defaults.set(id, forKey: Self.clientUserIdKey)
        return id
    }
}
