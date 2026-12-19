import CoreData
import Foundation

/// What one connection brought onto this device: its accounts and how much
/// history landed. The "You're connected" step of onboarding shows it.
struct ConnectionInventory: Equatable {
    struct Account: Equatable, Identifiable {
        let id: String
        let name: String
        /// depository | credit | investment | loan | other
        let type: String
        let subtype: String?
        /// Ledger convention: liabilities are the positive amount owed.
        let balance: Double?
        let isoCurrencyCode: String?
        var excluded: Bool

        var isLiability: Bool { type == "credit" || type == "loan" }
    }

    var institutionName: String?
    var accounts: [Account]
    var transactionCount: Int
    var pendingCount: Int
    /// "YYYY-MM-DD", the oldest and newest transaction dates.
    var earliestDate: String?
    var latestDate: String?

    static let empty = ConnectionInventory(institutionName: nil, accounts: [], transactionCount: 0,
                                           pendingCount: 0, earliestDate: nil, latestDate: nil)

    /// Reads on a background context, so it is safe from the main thread.
    static func read(connectionId: String, container: NSPersistentContainer) throws -> ConnectionInventory {
        let context = container.newBackgroundContext()
        var result: Result<ConnectionInventory, Error>!
        context.performAndWait {
            result = Result { try read(connectionId: connectionId, in: context) }
        }
        return try result.get()
    }

    private static func read(connectionId: String, in context: NSManagedObjectContext) throws -> ConnectionInventory {
        guard let item = try LedgerFetch.item(id: connectionId, in: context) else { return .empty }
        let rows = (item.accounts as? Set<CDAccount>) ?? []
        let accounts = rows.compactMap { a -> Account? in
            guard let id = a.id else { return nil }
            return Account(id: id, name: a.name ?? "Account", type: a.type ?? "other", subtype: a.subtype,
                           balance: a.currentBalance?.doubleValue, isoCurrencyCode: a.isoCurrencyCode,
                           excluded: a.excluded)
        }
        .sorted { ($0.typeRank, $0.name) < ($1.typeRank, $1.name) }

        let request = NSFetchRequest<NSDictionary>(entityName: "CDTransaction")
        request.predicate = NSPredicate(format: "account.item.id == %@", connectionId)
        request.resultType = .dictionaryResultType
        request.propertiesToFetch = ["date", "pending"]
        let txns = try context.fetch(request)
        let dates = txns.compactMap { $0["date"] as? String }.filter { !$0.isEmpty }
        let pending = txns.filter { ($0["pending"] as? Bool) == true }.count

        return ConnectionInventory(
            institutionName: item.institutionName,
            accounts: accounts,
            transactionCount: txns.count,
            pendingCount: pending,
            earliestDate: dates.min(),
            latestDate: dates.max())
    }
}

private extension ConnectionInventory.Account {
    /// Cash first, then cards, investments, loans, anything else.
    var typeRank: Int {
        switch type {
        case "depository": return 0
        case "credit": return 1
        case "investment": return 2
        case "loan": return 3
        default: return 4
        }
    }
}
