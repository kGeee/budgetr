import Foundation

/// What the connect and settings screens need from the bank stack: list the
/// connections, claim a new one, refresh one on request, remove one.
///
/// `BankRefreshCoordinator` is the real one. The UI takes this protocol (not
/// the coordinator) so previews and builds without phases 1 + 2 can stand in a
/// fake. Main-actor: the Core Data store behind it writes on the view context.
@MainActor
protocol BankConnectionManaging: AnyObject {
    func connections() throws -> [BankConnection]
    /// Claims `setupToken`, records the connection, and runs its first sync.
    /// - Throws: `BankSourceError` only — show `userMessage` verbatim.
    func connect(setupToken: String, provider: BankProviderKind) async throws -> BankConnectOutcome
    /// One connection, now. `manual` as in `StandaloneRefreshing.refreshBanks`.
    /// - Returns: a sentence when it needs the user's attention, else nil.
    func refresh(connectionId: String, manual: Bool) async -> String?
    /// Forgets the credential and deletes the connection (and its rows).
    func disconnect(id: String) throws
}

/// What a successful claim produced.
struct BankConnectOutcome: Equatable, Sendable {
    let connectionId: String
    /// A sentence when the first sync didn't land cleanly. The connection is
    /// saved either way; the next refresh retries it.
    let firstSyncMessage: String?
}
