import Foundation

/// Plaid's `BankConnecting`, self-hosted tier: the user's own Plaid keys, the
/// phone talking to Plaid directly.
///
/// `connect(setupToken:)` takes the **`public_token`** Hosted Link produced
/// (see `PlaidLink`): it is exchanged for an access token, which is saved in
/// the Keychain before anything else can fail. The connection id is
/// `plaid:<item_id>`.
///
/// Alongside the contract: the keys (`keys()`, `save(keys:)`), and the Hosted
/// Link steps (`startHostedLink()`, `waitForOutcome(linkToken:)`).
struct PlaidConnector: BankConnecting {
    let kind: BankProviderKind = .plaid

    static let keychainErrorCode = "PLAID_KEYCHAIN"
    static let clientUserIdKey = "budgetr.plaid.clientUserId"

    static let keysMissing = BankSourceError.provider(
        code: "PLAID_KEYS_MISSING",
        message: "Add your Plaid client ID and secret first (More → Connections → Plaid).")

    private let transport: PlaidTransport
    private let credentials: PlaidCredentialStore
    private let state: PlaidSyncStateStore
    private let defaults: UserDefaults
    private let clock: @Sendable () -> Date
    private let background: @Sendable (@escaping @Sendable () async -> Void) -> Void

    /// - Parameter background: runs the best-effort `/item/remove` after
    ///   `forget` (which is synchronous). Tests inject one they can await.
    init(
        transport: PlaidTransport = URLSessionPlaidTransport(),
        credentials: PlaidCredentialStore = KeychainPlaidCredentialStore(),
        defaults: UserDefaults = .standard,
        clock: @escaping @Sendable () -> Date = { Date() },
        background: @escaping @Sendable (@escaping @Sendable () async -> Void) -> Void = { work in Task { await work() } }
    ) {
        self.transport = transport
        self.credentials = credentials
        self.state = PlaidSyncStateStore(defaults: defaults)
        self.defaults = defaults
        self.clock = clock
        self.background = background
    }

    // MARK: Keys

    /// The stored keys, or nil (also when the Keychain can't be read).
    func keys() -> PlaidKeys? {
        (try? credentials.keys()).flatMap { $0.isComplete ? $0 : nil }
    }

    func save(keys: PlaidKeys) throws {
        guard keys.isComplete else {
            throw BankSourceError.invalidSetupToken("Enter both your Plaid client ID and secret.")
        }
        do { try credentials.save(keys: keys) } catch {
            throw BankSourceError.provider(code: Self.keychainErrorCode,
                                           message: "budgetr couldn't save your Plaid keys in this iPhone's Keychain.")
        }
    }

    func deleteKeys() throws {
        do { try credentials.deleteKeys() } catch {
            throw BankSourceError.provider(code: Self.keychainErrorCode, message: "budgetr couldn't remove your Plaid keys.")
        }
    }

    // MARK: Hosted Link

    /// Creates a Hosted Link session. Also the first real check of the keys:
    /// wrong ones fail here with Plaid's message.
    func startHostedLink() async throws -> PlaidLink.Session {
        let client = PlaidClient(transport: transport, keys: try requireKeys())
        let created = try await client.createHostedLinkToken(
            clientUserId: clientUserId(), completionRedirectURI: PlaidLink.completionRedirectURI)
        guard let raw = created.hostedLinkUrl, let url = URL(string: raw), url.scheme == "https" else {
            throw BankSourceError.badResponse
        }
        return PlaidLink.Session(linkToken: created.linkToken, url: url)
    }

    /// One look at the session's result.
    func outcome(linkToken: String) async throws -> PlaidLink.Outcome {
        let client = PlaidClient(transport: transport, keys: try requireKeys())
        return PlaidLink.outcome(of: try await client.getLinkToken(linkToken))
    }

    /// Polls `/link/token/get` until the session has a result (Plaid can lag
    /// the completion redirect by a moment). Returns `.pending` if it never does.
    func waitForOutcome(linkToken: String, attempts: Int = 6, delay: Duration = .milliseconds(1500)) async throws -> PlaidLink.Outcome {
        for attempt in 0..<max(attempts, 1) {
            let result = try await outcome(linkToken: linkToken)
            if result != .pending { return result }
            if attempt < attempts - 1 { try await Task.sleep(for: delay) }
        }
        return .pending
    }

    // MARK: BankConnecting

    func connect(setupToken publicToken: String) async throws -> String {
        let keys = try requireKeys()
        let token = publicToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("public-") else {
            throw BankSourceError.invalidSetupToken("That isn't a Plaid public token. Connect through Plaid Link again.")
        }
        let exchanged = try await PlaidClient(transport: transport, keys: keys).exchange(publicToken: token)
        let id = PlaidMapping.connectionId(itemId: exchanged.itemId)
        let credential = PlaidItemCredential(accessToken: exchanged.accessToken, itemId: exchanged.itemId,
                                             environment: keys.environment)
        do {
            try credentials.save(item: credential, forConnection: id)
        } catch {
            throw BankSourceError.provider(
                code: Self.keychainErrorCode,
                message: "budgetr couldn't save the bank connection securely on this device. Connect through Plaid again.")
        }
        state.clear(connectionId: id)
        return id
    }

    func source(forConnection connectionId: String) throws -> BankSource {
        let stored: PlaidItemCredential?
        do {
            stored = try credentials.item(forConnection: connectionId)
        } catch {
            throw BankSourceError.provider(
                code: Self.keychainErrorCode,
                message: "budgetr couldn't read the bank connection's saved credential. Unlock this device and try again.")
        }
        guard let credential = stored, !credential.accessToken.isEmpty else { throw BankSourceError.authRevoked }
        let keys = try requireKeys()
        guard keys.environment == credential.environment else {
            throw BankSourceError.provider(
                code: "PLAID_ENVIRONMENT_MISMATCH",
                message: "This connection was made with Plaid \(credential.environment.label) keys, but \(keys.environment.label) keys are saved now.")
        }
        return PlaidSource(connectionId: connectionId, credential: credential, keys: keys,
                           transport: transport, state: state, clock: clock)
    }

    /// Forgets the access token and sync state now, and asks Plaid to remove
    /// the Item (`/item/remove`) in the background — best effort: the token is
    /// already gone from this device either way.
    func forget(connectionId: String) throws {
        state.clear(connectionId: connectionId)
        let credential = try? credentials.item(forConnection: connectionId)
        do {
            try credentials.deleteItem(connectionId: connectionId)
        } catch {
            throw BankSourceError.provider(code: Self.keychainErrorCode,
                                           message: "budgetr couldn't remove the bank connection's saved credential.")
        }
        if let credential, let keys = keys(), keys.environment == credential.environment {
            let client = PlaidClient(transport: transport, keys: keys)
            background { try? await client.removeItem(accessToken: credential.accessToken) }
        }
    }

    // MARK: Helpers

    private func requireKeys() throws -> PlaidKeys {
        guard let keys = keys() else { throw Self.keysMissing }
        return keys
    }

    /// Plaid's `user.client_user_id`: a random id per install, no personal data.
    private func clientUserId() -> String {
        if let id = defaults.string(forKey: Self.clientUserIdKey), !id.isEmpty { return id }
        let id = "budgetr-" + UUID().uuidString.lowercased()
        defaults.set(id, forKey: Self.clientUserIdKey)
        return id
    }
}
