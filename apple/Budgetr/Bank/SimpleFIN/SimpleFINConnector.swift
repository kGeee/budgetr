import Foundation
import Security

/// Where SimpleFIN Access URLs live, keyed by connection id.
protocol SimpleFINCredentialStore: Sendable {
    func accessURL(forConnection connectionId: String) throws -> String?
    func save(accessURL: String, forConnection connectionId: String) throws
    /// Idempotent.
    func delete(connectionId: String) throws
}

/// Production store: a generic-password Keychain item per connection, this
/// device only (`…ThisDeviceOnly`, not synchronizable — never iCloud Keychain,
/// never restored to another device), readable after first unlock so a
/// background refresh can use it.
struct KeychainSimpleFINCredentialStore: SimpleFINCredentialStore {
    static let defaultService = "dev.budgetr.simplefin.access-url"
    let service: String

    init(service: String = KeychainSimpleFINCredentialStore.defaultService) {
        self.service = service
    }

    struct KeychainError: Error, Equatable { let status: OSStatus }

    private func baseQuery(_ connectionId: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: connectionId,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func accessURL(forConnection connectionId: String) throws -> String? {
        var query = baseQuery(connectionId)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return String(data: data, encoding: .utf8)
    }

    func save(accessURL: String, forConnection connectionId: String) throws {
        let query = baseQuery(connectionId)
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = Data(accessURL.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    func delete(connectionId: String) throws {
        let status = SecItemDelete(baseQuery(connectionId) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// In-memory store for tests and previews.
final class InMemorySimpleFINCredentialStore: SimpleFINCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: String] = [:]

    init() {}

    func accessURL(forConnection connectionId: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return items[connectionId]
    }

    func save(accessURL: String, forConnection connectionId: String) throws {
        lock.lock(); defer { lock.unlock() }
        items[connectionId] = accessURL
    }

    func delete(connectionId: String) throws {
        lock.lock(); defer { lock.unlock() }
        items[connectionId] = nil
    }
}

/// SimpleFIN's `BankConnecting`: claims setup tokens, keeps Access URLs in the
/// credential store, and hands out `SimpleFINSource`s.
///
/// Production: `SimpleFINConnector()` (URLSession transport, Keychain,
/// UserDefaults.standard throttle, system clock).
struct SimpleFINConnector: BankConnecting {
    let kind: BankProviderKind = .simplefin

    static let keychainErrorCode = "SIMPLEFIN_KEYCHAIN"

    private let transport: SimpleFINTransport
    private let credentials: SimpleFINCredentialStore
    private let throttle: SimpleFINFetchThrottle
    private let clock: @Sendable () -> Date

    init(
        transport: SimpleFINTransport = URLSessionSimpleFINTransport(),
        credentials: SimpleFINCredentialStore = KeychainSimpleFINCredentialStore(),
        defaults: UserDefaults = .standard,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.credentials = credentials
        self.throttle = SimpleFINFetchThrottle(defaults: defaults)
        self.clock = clock
    }

    func connect(setupToken: String) async throws -> String {
        let accessURL = try await SimpleFINClient(transport: transport).claimAccessURL(setupToken: setupToken)
        let id = SimpleFINSetup.connectionId(forAccessURL: accessURL)
        do {
            try credentials.save(accessURL: accessURL, forConnection: id)
        } catch {
            throw BankSourceError.provider(
                code: Self.keychainErrorCode,
                message: "budgetr couldn't save the bank connection securely on this device. Create a new setup token in SimpleFIN and try again.")
        }
        return id
    }

    func source(forConnection connectionId: String) throws -> BankSource {
        let stored: String?
        do {
            stored = try credentials.accessURL(forConnection: connectionId)
        } catch {
            throw BankSourceError.provider(
                code: Self.keychainErrorCode,
                message: "budgetr couldn't read the bank connection's saved credential. Unlock this device and try again.")
        }
        guard let accessURL = stored, !accessURL.isEmpty else { throw BankSourceError.authRevoked }
        return SimpleFINSource(
            connectionId: connectionId, accessURL: accessURL, transport: transport, throttle: throttle, clock: clock)
    }

    func forget(connectionId: String) throws {
        throttle.clear(connectionId: connectionId)
        do {
            try credentials.delete(connectionId: connectionId)
        } catch {
            throw BankSourceError.provider(
                code: Self.keychainErrorCode,
                message: "budgetr couldn't remove the bank connection's saved credential.")
        }
    }
}
