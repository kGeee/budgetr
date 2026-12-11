import CoreData
import Foundation

/// `BankConnectionStore` over the `CDItem` rows. Successful syncs are stamped by
/// `LedgerSync.apply`; this covers creating, failing, listing and removing.
///
/// Every call runs on its own background context inside `performAndWait`, so it
/// is safe from any thread; the view context picks changes up by merging.
final class CoreDataConnectionStore: BankConnectionStore {
    private let container: NSPersistentContainer

    init(container: NSPersistentContainer) {
        self.container = container
    }

    convenience init(persistence: PersistenceController) {
        self.init(container: persistence.container)
    }

    // MARK: Reads

    /// Every connection backed by a bank aggregator (the `manual` import
    /// container is not one), oldest first.
    func connections() throws -> [BankConnection] {
        try perform { context in
            let request = NSFetchRequest<CDItem>(entityName: "CDItem")
            request.sortDescriptors = [
                NSSortDescriptor(key: "createdAt", ascending: true),
                NSSortDescriptor(key: "id", ascending: true),
            ]
            var seen = Set<String>()
            var byId: [String: CDItem] = [:]
            var order: [String] = []
            for item in try context.fetch(request) {
                guard let id = item.id else { continue }
                if seen.insert(id).inserted { order.append(id); byId[id] = item }
                else if (item.accounts?.count ?? 0) > (byId[id]?.accounts?.count ?? 0) { byId[id] = item }
            }
            return order.compactMap { byId[$0].flatMap(Self.connection(from:)) }
        }
    }

    func connection(id: String) throws -> BankConnection? {
        try perform { context in
            try LedgerFetch.item(id: id, in: context).flatMap(Self.connection(from:))
        }
    }

    // MARK: Writes

    func upsertConnection(id: String, provider: BankProviderKind, displayName: String, at: Date) throws {
        try perform { context in
            let item: CDItem
            if let existing = try LedgerFetch.item(id: id, in: context) {
                item = existing
                if (item.institutionName ?? "").isEmpty { item.institutionName = displayName }
            } else {
                item = CDItem(context: context)
                item.id = id
                item.institutionId = provider.rawValue
                item.institutionName = displayName
                item.createdAt = at
            }
            item.source = provider.rawValue
            item.status = BankConnectionStatus.active.rawValue
            item.error = nil
            item.updatedAt = at
            try Self.save(context)
        }
    }

    func recordFailure(id: String, error: BankSourceError, at: Date) throws {
        if case .rateLimited = error { return }
        try perform { context in
            guard let item = try LedgerFetch.item(id: id, in: context) else { return }
            item.status = BankConnectionStatus.error.rawValue
            item.error = error.code
            item.updatedAt = at
            try Self.save(context)
        }
    }

    /// Web `disconnectItem`: delete the item; the model's cascade rules take its
    /// accounts and, through them, transactions (and their splits), holdings,
    /// balance snapshots and recurring streams. Removes duplicate copies too.
    func removeConnection(id: String) throws {
        try perform { context in
            for item in try LedgerFetch.all(CDItem.self, "CDItem", ids: [id], in: context) {
                context.delete(item)
            }
            try Self.save(context)
        }
    }

    // MARK: Helpers

    private static func connection(from item: CDItem) -> BankConnection? {
        guard let id = item.id,
              let provider = BankProviderKind(rawValue: item.source ?? "") else { return nil }
        let name = (item.institutionName ?? "").isEmpty ? defaultName(provider) : item.institutionName!
        return BankConnection(
            id: id,
            provider: provider,
            displayName: name,
            status: BankConnectionStatus(rawValue: item.status ?? "") ?? .active,
            lastSyncAt: item.lastSyncAt,
            lastError: item.error,
            accountCount: item.accounts?.count ?? 0
        )
    }

    private static func defaultName(_ provider: BankProviderKind) -> String {
        switch provider {
        case .simplefin: return "SimpleFIN"
        case .plaid: return "Plaid"
        }
    }

    private static func save(_ context: NSManagedObjectContext) throws {
        guard context.hasChanges else { return }
        do { try context.save() } catch { context.rollback(); throw error }
    }

    private func perform<T>(_ body: (NSManagedObjectContext) throws -> T) throws -> T {
        let context = container.newBackgroundContext()
        context.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        context.transactionAuthor = "bank-sync"
        var outcome: Result<T, Error>!
        context.performAndWait {
            outcome = Result { try body(context) }
        }
        return try outcome.get()
    }
}
