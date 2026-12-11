import Foundation

/// One Plaid Item, fetched directly from Plaid with the user's own keys.
///
/// A fetch is: `/accounts/get` (accounts, balances, institution name) →
/// `/transactions/sync` from the committed cursor, paging until `has_more` is
/// false → `/investments/holdings/get` when the Item has an investment account.
///
/// ## Mapping the cursor onto the windowed snapshot contract
/// The snapshot carries the delta (`added` + `modified`, minus `removed`) plus
/// every transaction still pending (`PlaidSyncState.pending`). Its window runs
/// from the earliest date among those and the previously pending ones to
/// fetch + 1 day. So LedgerSync upserts the changes, and deletes exactly the
/// pending rows Plaid removed or replaced — Plaid's usual `removed` case
/// (a pending charge posting under a new id). The first sync (no cursor) pages
/// Plaid's whole history (`days_requested` 730).
///
/// Gap: a POSTED transaction Plaid later removes stays in the ledger, because
/// LedgerSync only ever deletes pending rows and this phase may not change it.
/// Plaid rarely removes posted transactions.
///
/// Throttle: one fetch per 15 minutes per connection (1 minute until Plaid says
/// the historical pull is complete, so a new connection fills in quickly);
/// `force` skips it.
struct PlaidSource: BankSource {
    let kind: BankProviderKind = .plaid
    let capabilities: BankCapabilities = [.categories, .holdings]
    let connectionId: String

    static let minInterval: TimeInterval = 15 * 60
    static let warmUpInterval: TimeInterval = 60
    /// Restarts after TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION.
    static let maxRestarts = 3
    /// Safety stop for a server that never clears `has_more`.
    static let maxPages = 200

    private let client: PlaidClient
    private let credential: PlaidItemCredential
    private let state: PlaidSyncStateStore
    private let clock: @Sendable () -> Date

    init(
        connectionId: String,
        credential: PlaidItemCredential,
        keys: PlaidKeys,
        transport: PlaidTransport,
        state: PlaidSyncStateStore,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.connectionId = connectionId
        self.credential = credential
        self.client = PlaidClient(transport: transport, keys: keys)
        self.state = state
        self.clock = clock
    }

    func fetch(since lastSuccessfulFetch: Date?, force: Bool) async throws -> BankSnapshot {
        let start = clock()
        var current = state.load(connectionId: connectionId).resolved(lastSuccessfulFetch: lastSuccessfulFetch)

        if !force, let last = [current.lastRequestAt, lastSuccessfulFetch].compactMap({ $0 }).max() {
            let interval = current.historyReady ? Self.minInterval : Self.warmUpInterval
            if start.timeIntervalSince(last) < interval {
                state.save(current, connectionId: connectionId)
                throw BankSourceError.rateLimited(retryAfter: last.addingTimeInterval(interval))
            }
        }

        let pulled: Pulled
        do {
            pulled = try await pull(from: current.cursor)
        } catch let error as BankSourceError {
            // Plaid answered (quota spent) unless the network failed.
            if case .transport = error {} else { current.lastRequestAt = clock() }
            state.save(current, connectionId: connectionId)
            throw error
        }

        let fetchedAt = clock()
        let built = Self.assemble(pulled, previouslyPending: current.pending, fetchedAt: fetchedAt)
        current.lastRequestAt = fetchedAt
        current.staged = .init(cursor: pulled.cursor, pending: built.pending,
                               historyReady: pulled.historyReady, fetchedAt: fetchedAt)
        state.save(current, connectionId: connectionId)
        return built.snapshot
    }

    // MARK: Network

    struct Pulled {
        var accounts: PlaidAPI.AccountsResponse
        var added: [PlaidAPI.Transaction] = []
        var modified: [PlaidAPI.Transaction] = []
        var removed: [String] = []
        var cursor: String = ""
        var historyReady = false
        var holdings: PlaidAPI.HoldingsResponse?
    }

    private func pull(from cursor: String?) async throws -> Pulled {
        let token = credential.accessToken
        var pulled = Pulled(accounts: try await client.accounts(accessToken: token))
        try await pullTransactions(from: cursor, into: &pulled)
        if pulled.accounts.accounts.contains(where: { PlaidMapping.accountType($0.type) == "investment" }) {
            pulled.holdings = try await optionalHoldings()
        }
        return pulled
    }

    private func pullTransactions(from cursor: String?, into pulled: inout Pulled) async throws {
        var restarts = 0
        restart: while true {
            pulled.added = []; pulled.modified = []; pulled.removed = []
            var next = cursor
            for _ in 0..<Self.maxPages {
                let page: PlaidAPI.TransactionsSyncResponse
                do {
                    page = try await client.transactionsSync(accessToken: credential.accessToken, cursor: next)
                } catch BankSourceError.provider(let code, _) where code == "PLAID_TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION" && restarts < Self.maxRestarts {
                    // Plaid: restart the whole loop from the cursor it began with.
                    restarts += 1
                    continue restart
                }
                pulled.added += page.added
                pulled.modified += page.modified
                pulled.removed += page.removed.map(\.transactionId)
                pulled.historyReady = ["HISTORICAL_UPDATE_COMPLETE"].contains(page.transactionsUpdateStatus ?? "")
                next = page.nextCursor
                if !page.hasMore {
                    pulled.cursor = page.nextCursor
                    return
                }
            }
            throw BankSourceError.badResponse
        }
    }

    /// Holdings are a bonus: an Item without the investments product, or a
    /// holdings-only failure, still syncs its accounts and transactions.
    private func optionalHoldings() async throws -> PlaidAPI.HoldingsResponse? {
        do {
            return try await client.holdings(accessToken: credential.accessToken)
        } catch BankSourceError.authRevoked {
            throw BankSourceError.authRevoked
        } catch {
            return nil
        }
    }

    // MARK: Assembly (pure)

    /// The delta + the pending carry-over → a snapshot and the new pending set.
    static func assemble(_ pulled: Pulled, previouslyPending: [BankTransaction], fetchedAt: Date)
        -> (snapshot: BankSnapshot, pending: [BankTransaction]) {
        let known = Set(pulled.accounts.accounts.map { PlaidMapping.accountId($0.accountId) })
        let removed = Set(pulled.removed.map(PlaidMapping.transactionId))

        // Changes in arrival order, last copy wins, removed ones dropped.
        var changed: [String: BankTransaction] = [:]
        var order: [String] = []
        for t in (pulled.added + pulled.modified).map(PlaidMapping.transaction) where known.contains(t.accountId) {
            if changed.updateValue(t, forKey: t.id) == nil { order.append(t.id) }
        }
        order.removeAll { removed.contains($0) }

        // Still pending: what was, minus removed / now posted, plus new pending.
        var pending: [String: BankTransaction] = [:]
        var pendingOrder: [String] = []
        for t in previouslyPending where known.contains(t.accountId) && !removed.contains(t.id) {
            if pending.updateValue(t, forKey: t.id) == nil { pendingOrder.append(t.id) }
        }
        for id in order {
            let t = changed[id]!
            if t.pending {
                if pending.updateValue(t, forKey: id) == nil { pendingOrder.append(id) }
            } else {
                pending[id] = nil
            }
        }
        pendingOrder.removeAll { pending[$0] == nil }
        let stillPending = pendingOrder.compactMap { pending[$0] }

        var outgoing = order.compactMap { changed[$0] }
        let sent = Set(order)
        outgoing += stillPending.filter { !sent.contains($0.id) }

        // Window: everything sent plus every row that was pending before.
        let windowEnd = fetchedAt.addingTimeInterval(86_400)
        let days = (outgoing + previouslyPending).compactMap { PlaidMapping.day($0.date) }
        let windowStart = min(days.min() ?? fetchedAt, fetchedAt)

        let institution = pulled.accounts.item?.institutionName
        let byAccount = Dictionary(grouping: outgoing, by: \.accountId)
        let holdings = pulled.holdings.map(PlaidMapping.holdings) ?? [:]
        let accounts = pulled.accounts.accounts.map { a -> BankAccount in
            let id = PlaidMapping.accountId(a.accountId)
            return PlaidMapping.account(a, institutionName: institution,
                                        transactions: byAccount[id] ?? [], holdings: holdings[id] ?? [])
        }
        let snapshot = BankSnapshot(
            provider: .plaid, fetchedAt: fetchedAt, windowStart: windowStart, windowEnd: windowEnd,
            institutionName: PlaidMapping.institutionLabel(institution), accounts: accounts, messages: [])
        return (snapshot, stillPending)
    }
}
