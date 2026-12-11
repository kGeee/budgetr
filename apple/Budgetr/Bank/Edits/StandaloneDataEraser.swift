import CoreData
import Foundation
import Security

/// "Disconnect all banks and erase data on this iPhone".
///
/// In order, each step carrying on if an earlier one stumbles (the report says
/// what didn't go):
///  1. every bank connection is disconnected through the bank stack, which
///     forgets its Keychain credential (and, for Plaid, asks Plaid to remove the
///     item, best effort) and deletes its rows;
///  2. `credentialSweeps` delete whatever credentials are left — every SimpleFIN
///     access URL and Plaid access token by Keychain service, and the Plaid
///     developer keys — so an orphan with no connection row goes too;
///  3. every row of every Core Data entity is deleted (the ledger: accounts,
///     transactions, categories, budgets, recurring streams, holdings…);
///  4. the shared-expense store is reset to empty;
///  5. `files` are removed (summary caches, the shared JSON, the category cache);
///  6. budgetr's UserDefaults keys (mode, throttles, sync state, onboarding
///     progress, Venmo handles, the category-lookup opt-in) are removed, which
///     puts the app back to first run.
///
/// The caller then reloads the companion store (`reloadMode()`), which finds no
/// mode and no data and shows the first-run choice.
@MainActor
struct StandaloneDataEraser {
    struct Report: Equatable {
        var connectionsRemoved = 0
        var problems: [String] = []
        var isClean: Bool { problems.isEmpty }
    }

    var manager: BankConnectionManaging?
    var credentialSweeps: [() throws -> Void] = []
    var container: NSPersistentContainer
    var sharedStore: SharedLedgerStoring?
    /// Other device-local stores to empty in place (e.g. the category rules).
    var storeResets: [() throws -> Void] = []
    var files: [URL] = []
    var defaults: UserDefaults = .standard

    /// Keys starting with these are budgetr's own data, never a system key.
    static let defaultsPrefixes = [
        "budgetr.simplefin.", "budgetr.plaid.", "budgetr.standalone.", "budgetr.companion.",
        "budgetr.venmo.", "budgetr.onboarding.", "budgetr.categoryLookup.", "budgetr.sampleData",
    ]
    static let defaultsKeys = [AppMode.defaultsKey]

    func eraseAll() -> Report {
        var report = Report()
        disconnectAll(&report)
        for sweep in credentialSweeps {
            do { try sweep() } catch { report.problems.append("A saved credential couldn't be removed from the Keychain.") }
        }
        do { try wipeLedger() } catch { report.problems.append("The ledger couldn't be fully erased: \(error.localizedDescription)") }
        if let sharedStore {
            do { try sharedStore.save(SharedLedgerState()) } catch { report.problems.append("Shared expenses couldn't be cleared.") }
        }
        for reset in storeResets {
            do { try reset() } catch { report.problems.append("Category rules couldn't be cleared.") }
        }
        for url in files where FileManager.default.fileExists(atPath: url.path) {
            do { try FileManager.default.removeItem(at: url) } catch { report.problems.append("Couldn't remove \(url.lastPathComponent).") }
        }
        clearDefaults()
        return report
    }

    private func disconnectAll(_ report: inout Report) {
        guard let manager else { return }
        let list: [BankConnection]
        do { list = try manager.connections() } catch {
            report.problems.append("Couldn't read your bank connections.")
            return
        }
        for connection in list {
            do {
                try manager.disconnect(id: connection.id)
                report.connectionsRemoved += 1
            } catch {
                // The row may be gone with the credential stuck; the sweeps and
                // the ledger wipe below still take care of both.
                report.problems.append("\(connection.displayName) didn't disconnect cleanly.")
            }
        }
    }

    private func wipeLedger() throws {
        let context = container.viewContext
        var failure: Error?
        context.performAndWait {
            do {
                for name in container.managedObjectModel.entities.compactMap(\.name) {
                    let request = NSFetchRequest<NSManagedObject>(entityName: name)
                    request.includesPropertyValues = false
                    for object in try context.fetch(request) { context.delete(object) }
                }
                if context.hasChanges { try context.save() }
            } catch {
                context.rollback()
                failure = error
            }
        }
        if let failure { throw failure }
    }

    private func clearDefaults() {
        for key in defaults.dictionaryRepresentation().keys
        where Self.defaultsKeys.contains(key) || Self.defaultsPrefixes.contains(where: key.hasPrefix) {
            defaults.removeObject(forKey: key)
        }
    }
}

/// Deletes every generic-password Keychain item under one service, whatever
/// its account — how the eraser reaches credentials whose connection row is
/// already gone. Idempotent.
enum KeychainSweep {
    struct Failure: Error, Equatable { let status: OSStatus }

    static func deleteAll(service: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
