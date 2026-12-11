import Foundation

/// Phase 3: keeps the on-device ledger fed from the user's bank connections.
///
/// For each connection: `BankConnecting.source` → `BankSource.fetch` →
/// `LedgerSyncing.apply`. A failure is recorded on the connection through
/// `BankConnectionStore.recordFailure` and the loop moves on to the next one,
/// so one broken bank never holds up the rest.
///
/// ## When `force` is true
/// Only for the first fetch inside `connect(setupToken:provider:)` — the user
/// just pasted a token and expects to see accounts. Never on any refresh,
/// manual included: SimpleFIN allows roughly 24 requests a day per token and
/// the source throttles to one fetch an hour per connection, and a pull-to-
/// refresh is not a reason to burn that budget.
///
/// ## Rate limits
/// `.rateLimited` is not a failure and is never recorded. On an automatic
/// refresh (launch, foreground, the on-screen minute timer, background) it is
/// silent. On a manual one it returns a short sentence with the retry time.
///
/// ## Cancellation
/// A refresh whose task is cancelled (iOS ending a background refresh) stops
/// before the next connection, and a fetch that fails because of it is not
/// recorded as a failure.
///
/// Main-actor so the screens can drive it directly. The network fetch suspends
/// off the main actor, and `LedgerSyncing.apply` (synchronous, on its own
/// background context) runs in a detached task so a large first sync never
/// blocks the UI. `BankConnectionStore` calls are small and stay inline.
@MainActor
final class BankRefreshCoordinator: StandaloneRefreshing, BankConnectionManaging {
    private let connectors: [BankProviderKind: BankConnecting]
    private let ledger: LedgerSyncing
    private let store: BankConnectionStore
    private let now: () -> Date
    private let formatRetry: (Date) -> String
    /// Connections mid-sync. A second request for one (the minute timer firing
    /// during a manual refresh) is skipped rather than fetched twice.
    private var inFlight: Set<String> = []

    init(
        connectors: [BankConnecting],
        ledger: LedgerSyncing,
        store: BankConnectionStore,
        now: @escaping () -> Date = Date.init,
        formatRetry: @escaping (Date) -> String = BankRefreshCoordinator.defaultRetryFormat
    ) {
        var byKind: [BankProviderKind: BankConnecting] = [:]
        for c in connectors where byKind[c.kind] == nil { byKind[c.kind] = c }
        self.connectors = byKind
        self.ledger = ledger
        self.store = store
        self.now = now
        self.formatRetry = formatRetry
    }

    /// Providers this build can connect and sync.
    var supportedProviders: Set<BankProviderKind> { Set(connectors.keys) }

    // ── StandaloneRefreshing ─────────────────────────────────────────

    func refreshBanks(manual: Bool) async -> String? {
        let list: [BankConnection]
        do {
            list = try store.connections()
        } catch {
            return "Couldn't read your bank connections on this device."
        }
        var problems: [String] = []
        for connection in list {
            // Out of time (a background refresh expiring): stop asking, and
            // leave the rest for the next refresh.
            if Task.isCancelled { break }
            if let problem = await sync(connection, manual: manual, force: false) {
                problems.append(problem)
            }
        }
        return Self.combine(problems)
    }

    // ── BankConnectionManaging ───────────────────────────────────────

    func connections() throws -> [BankConnection] {
        try store.connections()
    }

    func refresh(connectionId: String, manual: Bool) async -> String? {
        guard let connection = try? store.connection(id: connectionId) else {
            return "That connection is no longer on this device."
        }
        return await sync(connection, manual: manual, force: false)
    }

    func connect(setupToken raw: String, provider: BankProviderKind) async throws -> BankConnectOutcome {
        try await connect(setupToken: raw, provider: provider, progress: { _ in })
    }

    func connect(setupToken raw: String, provider: BankProviderKind,
                 progress: @escaping @MainActor (BankConnectStage) -> Void) async throws -> BankConnectOutcome {
        guard let connector = connectors[provider] else {
            throw BankSourceError.provider(code: "PROVIDER_UNAVAILABLE", message: Self.unavailableMessage(provider))
        }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw BankSourceError.invalidSetupToken("Paste your \(Self.providerName(provider)) setup token first.")
        }

        let id: String
        progress(.claiming)
        do {
            id = try await connector.connect(setupToken: token)
        } catch {
            throw Self.bankError(error)
        }

        progress(.saving)
        do {
            try store.upsertConnection(id: id, provider: provider, displayName: Self.providerName(provider), at: now())
        } catch {
            // The token is spent and the credential saved, but without a
            // connection row nothing would ever use it. Drop it rather than
            // leave an orphan in the Keychain.
            try? connector.forget(connectionId: id)
            throw BankSourceError.provider(
                code: "LOCAL_SAVE_FAILED",
                message: "Connected, but budgetr couldn't save the connection on this device. Create a new setup token and try again."
            )
        }

        let connection = (try? store.connection(id: id)) ?? BankConnection(
            id: id, provider: provider, displayName: Self.providerName(provider),
            status: .active, lastSyncAt: nil, lastError: nil, accountCount: 0
        )
        // The one forced fetch (see the type comment).
        progress(.fetching)
        let message = await sync(connection, manual: true, force: true)
        return BankConnectOutcome(connectionId: id, firstSyncMessage: message)
    }

    func disconnect(id: String) throws {
        let provider = (try? store.connection(id: id))?.provider
        var forgetError: Error?
        // Forget with the connection's own provider; if the row is already gone,
        // with every connector (forget is idempotent).
        let targets = provider.flatMap { connectors[$0] }.map { [$0] } ?? Array(connectors.values)
        for connector in targets {
            do { try connector.forget(connectionId: id) } catch { forgetError = forgetError ?? error }
        }
        try store.removeConnection(id: id)
        if let forgetError { throw forgetError }
    }

    // ── One connection ───────────────────────────────────────────────

    private func sync(_ connection: BankConnection, manual: Bool, force: Bool) async -> String? {
        // A connection this build has no connector for (a Plaid one made
        // elsewhere): nothing to do, and nothing the user can fix here.
        guard let connector = connectors[connection.provider] else { return nil }
        guard !inFlight.contains(connection.id) else { return nil }
        inFlight.insert(connection.id)
        defer { inFlight.remove(connection.id) }

        let source: BankSource
        do {
            source = try connector.source(forConnection: connection.id)
        } catch {
            return fail(connection, Self.bankError(error))
        }

        let snapshot: BankSnapshot
        do {
            snapshot = try await source.fetch(since: connection.lastSyncAt, force: force)
        } catch {
            // Cancelled mid-request (a background refresh ran out of time) is
            // not the bank's fault: record nothing, say nothing.
            if Task.isCancelled || error is CancellationError { return nil }
            let bankError = Self.bankError(error)
            if case .rateLimited(let retryAfter) = bankError {
                return manual ? rateLimitedMessage(connection, retryAfter: retryAfter) : nil
            }
            return fail(connection, bankError)
        }

        do {
            // `apply` is synchronous (performAndWait on a background context).
            // A first sync writes thousands of rows, so run it off the main
            // actor and await it rather than blocking the UI.
            let ledger = self.ledger
            let connectionId = connection.id
            let result = try await Task.detached(priority: .userInitiated) {
                try ledger.apply(snapshot, connectionId: connectionId)
            }.value
            // Data landed, but the provider asked us to tell the user something
            // (already prefixed with the bank's name).
            return result.warnings.isEmpty ? nil : result.warnings.joined(separator: " · ")
        } catch {
            return "Couldn't save \(snapshot.institutionName)'s latest transactions on this device."
        }
    }

    /// Records a real failure. Never called with `.rateLimited`.
    private func fail(_ connection: BankConnection, _ error: BankSourceError) -> String {
        try? store.recordFailure(id: connection.id, error: error, at: now())
        return "\(connection.displayName): \(error.userMessage)"
    }

    private func rateLimitedMessage(_ connection: BankConnection, retryAfter: Date?) -> String {
        guard let retryAfter, retryAfter > now() else {
            return "\(connection.displayName) synced recently. Banks update about once an hour, so try again later."
        }
        return "\(connection.displayName) synced recently. Try again after \(formatRetry(retryAfter))."
    }

    // ── Helpers ──────────────────────────────────────────────────────

    /// One banner sentence for several problems: the first, plus a count.
    static func combine(_ problems: [String]) -> String? {
        guard let first = problems.first else { return nil }
        if problems.count == 1 { return first }
        return "\(first) (+\(problems.count - 1) more in Connections)"
    }

    static func bankError(_ error: Error) -> BankSourceError {
        (error as? BankSourceError) ?? .transport(error.localizedDescription)
    }

    static func providerName(_ provider: BankProviderKind) -> String {
        switch provider {
        case .simplefin: return "SimpleFIN"
        case .plaid: return "Plaid"
        }
    }

    static func unavailableMessage(_ provider: BankProviderKind) -> String {
        "\(providerName(provider)) isn't available in this build of budgetr yet."
    }

    /// "3:40 PM" today, "Thu 3:40 PM" otherwise.
    nonisolated static func defaultRetryFormat(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
}
