import Foundation
import Security

/// Where the user's Plaid keys and each connection's access token live.
protocol PlaidCredentialStore: Sendable {
    func keys() throws -> PlaidKeys?
    func save(keys: PlaidKeys) throws
    /// Idempotent.
    func deleteKeys() throws

    func item(forConnection connectionId: String) throws -> PlaidItemCredential?
    func save(item: PlaidItemCredential, forConnection connectionId: String) throws
    /// Idempotent.
    func deleteItem(connectionId: String) throws
}

/// Production store: generic-password Keychain items, this device only
/// (`AfterFirstUnlockThisDeviceOnly`, not synchronizable — never iCloud
/// Keychain, never restored to another device), readable after first unlock so
/// a background refresh can sync. Values are JSON; nothing is ever logged.
struct KeychainPlaidCredentialStore: PlaidCredentialStore {
    static let keysService = "dev.budgetr.plaid.keys"
    static let itemService = "dev.budgetr.plaid.access-token"
    static let keysAccount = "default"

    let keysService: String
    let itemService: String

    init(keysService: String = Self.keysService, itemService: String = Self.itemService) {
        self.keysService = keysService
        self.itemService = itemService
    }

    struct KeychainError: Error, Equatable { let status: OSStatus }

    func keys() throws -> PlaidKeys? {
        try read(service: keysService, account: Self.keysAccount).flatMap { try? JSONDecoder().decode(PlaidKeys.self, from: $0) }
    }

    func save(keys: PlaidKeys) throws {
        try write(JSONEncoder().encode(keys), service: keysService, account: Self.keysAccount)
    }

    func deleteKeys() throws { try delete(service: keysService, account: Self.keysAccount) }

    func item(forConnection connectionId: String) throws -> PlaidItemCredential? {
        try read(service: itemService, account: connectionId).flatMap { try? JSONDecoder().decode(PlaidItemCredential.self, from: $0) }
    }

    func save(item: PlaidItemCredential, forConnection connectionId: String) throws {
        try write(JSONEncoder().encode(item), service: itemService, account: connectionId)
    }

    func deleteItem(connectionId: String) throws { try delete(service: itemService, account: connectionId) }

    // MARK: Keychain

    private func query(_ service: String, _ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false,
        ]
    }

    private func read(service: String, account: String) throws -> Data? {
        var q = query(service, account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainError(status: status) }
        return data
    }

    private func write(_ data: Data, service: String, account: String) throws {
        let q = query(service, account)
        SecItemDelete(q as CFDictionary)
        var attributes = q
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    private func delete(service: String, account: String) throws {
        let status = SecItemDelete(query(service, account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError(status: status) }
    }
}

/// In-memory store for tests and previews.
final class InMemoryPlaidCredentialStore: PlaidCredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storedKeys: PlaidKeys?
    private var items: [String: PlaidItemCredential] = [:]

    init(keys: PlaidKeys? = nil) { storedKeys = keys }

    func keys() throws -> PlaidKeys? { lock.lock(); defer { lock.unlock() }; return storedKeys }
    func save(keys: PlaidKeys) throws { lock.lock(); storedKeys = keys; lock.unlock() }
    func deleteKeys() throws { lock.lock(); storedKeys = nil; lock.unlock() }

    func item(forConnection connectionId: String) throws -> PlaidItemCredential? {
        lock.lock(); defer { lock.unlock() }; return items[connectionId]
    }
    func save(item: PlaidItemCredential, forConnection connectionId: String) throws {
        lock.lock(); items[connectionId] = item; lock.unlock()
    }
    func deleteItem(connectionId: String) throws { lock.lock(); items[connectionId] = nil; lock.unlock() }
}
