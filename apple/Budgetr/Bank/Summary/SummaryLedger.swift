import CoreData
import Foundation

/// A plain, Core-Data-free copy of everything the summary reads — the rows the
/// web's queries see. Reading it once (inside `performAndWait`) and computing
/// on values keeps the math testable and off the managed objects.
///
/// Rows are in a deterministic order (by id / account+date), standing in for
/// SQLite's rowid order, which only ever matters to the last bit of a float sum.
struct SummaryLedger {
    struct Account {
        var id: String
        var name: String
        var type: String?
        var currentBalance: Double?
        var excluded: Bool
    }

    struct Category {
        var id: String
        var name: String
        var icon: String?
        var group: String?
        var plaidPrimary: String?
        var sortOrder: Int64
        var archived: Bool
        /// The category's budget row, when it has one (`LEFT JOIN budgets`).
        var budgetAmount: Double?
        var budgetFixed: Bool
        /// The budget may be read as fixed from its history (`budgets.fixed_auto`).
        var budgetFixedAuto: Bool = true
    }

    struct Split {
        var amount: Double
        var categoryId: String?
    }

    struct Transaction {
        var id: String
        var accountId: String?
        /// Plaid-signed dollars: positive = money out.
        var amount: Double
        /// YYYY-MM-DD.
        var date: String
        var name: String
        var merchantName: String?
        /// Plaid primary (`transactions.category`).
        var plaidCategory: String?
        var userCategoryId: String?
        var pending: Bool
        var splits: [Split]
    }

    struct Snapshot {
        var accountId: String
        var date: String
        var balance: Double
        var type: String?
    }

    struct Stream {
        var id: String
        var direction: String?
        var description: String?
        var merchantName: String?
        var averageAmount: Double?
        var lastAmount: Double?
        var lastDate: String?
        var predictedNextDate: String?
        var isActive: Bool
        var status: String?
    }

    struct Holding {
        var id: String
        var accountId: String?
        var quantity: Double?
        var costBasis: Double?
        /// `institutionPrice`.
        var price: Double?
        /// `institutionValue`.
        var value: Double?
        var closePrice: Double?
        var ticker: String?
        var securityName: String?
    }

    struct Match {
        var txnA: String?
        var txnB: String?
        var status: String?
    }

    struct Dismissed {
        var alertKey: String
        var snoozeUntil: String?
    }

    var accounts: [Account] = []
    var categories: [Category] = []
    var transactions: [Transaction] = []
    var snapshots: [Snapshot] = []
    var streams: [Stream] = []
    var holdings: [Holding] = []
    var matches: [Match] = []
    var dismissed: [Dismissed] = []
    /// `investment_sectors`: sectorKey → sector name.
    var sectors: [String: String] = [:]
}

extension SummaryLedger {
    /// Reads the ledger from Core Data. Call on the context's queue.
    ///
    /// CloudKit-shaped stores have no unique constraints, so a business id can
    /// in principle appear twice (a sync race). The web's SQLite cannot hold
    /// duplicates, so the first row per id is kept to stay comparable.
    static func read(from ctx: NSManagedObjectContext) throws -> SummaryLedger {
        func fetch<T: NSManagedObject>(_ type: T.Type, _ entity: String) throws -> [T] {
            let req = NSFetchRequest<T>(entityName: entity)
            req.returnsObjectsAsFaults = false
            // Bank sync writes on background contexts. The view context merges
            // those saves asynchronously, so an object it already holds (a
            // @FetchRequest's rows) can still carry pre-sync values here;
            // refetching refreshes them from the store instead.
            req.shouldRefreshRefetchedObjects = true
            return try ctx.fetch(req)
        }
        func uniq<T>(_ rows: [T], _ id: (T) -> String) -> [T] {
            var seen = Set<String>()
            return rows.filter { seen.insert(id($0)).inserted }
                .sorted { WebCompat.sqlLess(id($0), id($1)) }
        }

        var ledger = SummaryLedger()

        ledger.accounts = uniq(try fetch(CDAccount.self, "CDAccount").compactMap { a in
            guard let id = a.id else { return nil }
            return Account(id: id, name: a.name ?? "", type: a.type,
                           currentBalance: a.currentBalance?.doubleValue, excluded: a.excluded)
        }, \.id)

        ledger.categories = uniq(try fetch(CDCategory.self, "CDCategory").compactMap { c in
            guard let id = c.id else { return nil }
            return Category(id: id, name: c.name ?? "", icon: c.icon, group: c.group,
                            plaidPrimary: c.plaidPrimary, sortOrder: c.sortOrder, archived: c.archived,
                            budgetAmount: c.budget.map { $0.amount }, budgetFixed: c.budget?.fixed ?? false,
                            budgetFixedAuto: c.budget?.fixedAuto ?? true)
        }, \.id)

        ledger.transactions = uniq(try fetch(CDTransaction.self, "CDTransaction").compactMap { t in
            guard let id = t.id, let date = t.date else { return nil }
            let splits = ((t.splits as? Set<CDTransactionSplit>) ?? [])
                .sorted { WebCompat.sqlLess($0.id ?? "", $1.id ?? "") }
                .map { Split(amount: $0.amount, categoryId: $0.category?.id) }
            return Transaction(id: id, accountId: t.account?.id, amount: t.amount, date: date,
                               name: t.name ?? "", merchantName: t.merchantName,
                               plaidCategory: t.category, userCategoryId: t.userCategory?.id,
                               pending: t.pending, splits: splits)
        }, \.id)

        ledger.snapshots = try fetch(CDBalanceSnapshot.self, "CDBalanceSnapshot").compactMap { s in
            guard let accountId = s.account?.id, let date = s.date else { return nil }
            return Snapshot(accountId: accountId, date: date, balance: s.balance, type: s.type)
        }.sorted { ($0.date, $0.accountId) < ($1.date, $1.accountId) }

        ledger.streams = uniq(try fetch(CDRecurringStream.self, "CDRecurringStream").compactMap { r in
            guard let id = r.id else { return nil }
            return Stream(id: id, direction: r.direction, description: r.streamDescription,
                          merchantName: r.merchantName, averageAmount: r.averageAmount?.doubleValue,
                          lastAmount: r.lastAmount?.doubleValue, lastDate: r.lastDate,
                          predictedNextDate: r.predictedNextDate, isActive: r.isActive, status: r.status)
        }, \.id)

        ledger.holdings = uniq(try fetch(CDHolding.self, "CDHolding").compactMap { h in
            guard let id = h.id else { return nil }
            return Holding(id: id, accountId: h.account?.id, quantity: h.quantity,
                           costBasis: h.costBasis?.doubleValue, price: h.institutionPrice?.doubleValue,
                           value: h.institutionValue?.doubleValue, closePrice: h.security?.closePrice?.doubleValue,
                           ticker: h.security?.tickerSymbol, securityName: h.security?.name)
        }, \.id)

        ledger.matches = try fetch(CDTransactionMatch.self, "CDTransactionMatch").map {
            Match(txnA: $0.txnAId, txnB: $0.txnBId, status: $0.status)
        }
        ledger.dismissed = try fetch(CDDismissedAlert.self, "CDDismissedAlert").compactMap {
            guard let key = $0.alertKey else { return nil }
            return Dismissed(alertKey: key, snoozeUntil: $0.snoozeUntil)
        }
        for s in try fetch(CDInvestmentSector.self, "CDInvestmentSector") {
            if let key = s.sectorKey, let name = s.sector, ledger.sectors[key] == nil { ledger.sectors[key] = name }
        }
        return ledger
    }
}
