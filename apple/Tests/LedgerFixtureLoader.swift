import CoreData
import XCTest

/// Inserts the rows of apple/Tests/Fixtures/ledger.json (the web's drizzle
/// rows, camelCase) into a Core Data context, linking relationships by id.
/// Test-only; the inverse of nothing — production fills the ledger via sync.
enum LedgerFixtureLoader {
    /// A fresh in-memory stack holding `ledger.json`, plus the fixture clock.
    static func loadFixture() throws -> (PersistenceController, Date) {
        let persistence = PersistenceController(inMemory: true)
        let json = try Fixtures.json("ledger.json")
        try insert(json, into: persistence.container.viewContext)
        let asOf = try XCTUnwrap(json["asOf"] as? Int)
        return (persistence, Date(timeIntervalSince1970: TimeInterval(asOf)))
    }

    static func insert(_ json: [String: Any], into ctx: NSManagedObjectContext) throws {
        func rows(_ table: String) -> [[String: Any]] { json[table] as? [[String: Any]] ?? [] }
        func str(_ r: [String: Any], _ k: String) -> String? { r[k] as? String }
        func num(_ r: [String: Any], _ k: String) -> NSNumber? {
            guard let v = r[k], !(v is NSNull) else { return nil }
            return v as? NSNumber
        }
        func dbl(_ r: [String: Any], _ k: String) -> Double? { num(r, k)?.doubleValue }
        func bool(_ r: [String: Any], _ k: String) -> Bool { num(r, k)?.boolValue ?? false }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        func date(_ r: [String: Any], _ k: String) -> Date? { str(r, k).flatMap(iso.date(from:)) }

        var items: [String: CDItem] = [:]
        for r in rows("items") {
            let o = CDItem(context: ctx)
            o.id = str(r, "id")
            o.plaidEnv = str(r, "plaidEnv")
            o.institutionId = str(r, "institutionId")
            o.institutionName = str(r, "institutionName")
            o.transactionsCursor = str(r, "transactionsCursor")
            o.status = str(r, "status")
            o.error = str(r, "error")
            o.source = str(r, "source")
            o.createdAt = date(r, "createdAt")
            o.updatedAt = date(r, "updatedAt")
            items[o.id ?? ""] = o
        }

        var accounts: [String: CDAccount] = [:]
        for r in rows("accounts") {
            let o = CDAccount(context: ctx)
            o.id = str(r, "id")
            o.name = str(r, "name")
            o.officialName = str(r, "officialName")
            o.mask = str(r, "mask")
            o.type = str(r, "type")
            o.subtype = str(r, "subtype")
            o.currentBalance = num(r, "currentBalance")
            o.availableBalance = num(r, "availableBalance")
            o.isoCurrencyCode = str(r, "isoCurrencyCode")
            o.source = str(r, "source")
            o.excluded = bool(r, "excluded")
            o.updatedAt = date(r, "updatedAt")
            o.item = str(r, "itemId").flatMap { items[$0] }
            accounts[o.id ?? ""] = o
        }

        var categories: [String: CDCategory] = [:]
        for r in rows("categories") {
            let o = CDCategory(context: ctx)
            o.id = str(r, "id")
            o.name = str(r, "name")
            o.icon = str(r, "icon")
            o.color = str(r, "color")
            o.group = str(r, "group")
            o.plaidPrimary = str(r, "plaidPrimary")
            o.sortOrder = num(r, "sortOrder")?.int64Value ?? 0
            o.archived = bool(r, "archived")
            categories[o.id ?? ""] = o
        }

        for r in rows("budgets") {
            let o = CDBudget(context: ctx)
            o.id = str(r, "id")
            o.amount = dbl(r, "amount") ?? 0
            o.fixed = bool(r, "fixed")
            o.rollover = bool(r, "rollover")
            o.category = str(r, "categoryId").flatMap { categories[$0] }
        }

        for r in rows("transactions") {
            let o = CDTransaction(context: ctx)
            o.id = str(r, "id")
            o.amount = dbl(r, "amount") ?? 0
            o.isoCurrencyCode = str(r, "isoCurrencyCode")
            o.date = str(r, "date")
            o.name = str(r, "name")
            o.merchantName = str(r, "merchantName")
            o.category = str(r, "category")
            o.categoryDetailed = str(r, "categoryDetailed")
            o.pending = bool(r, "pending")
            o.paymentChannel = str(r, "paymentChannel")
            o.reviewed = bool(r, "reviewed")
            o.notes = str(r, "notes")
            o.account = str(r, "accountId").flatMap { accounts[$0] }
            o.userCategory = str(r, "userCategoryId").flatMap { categories[$0] }
        }

        for (i, r) in rows("balanceSnapshots").enumerated() {
            let o = CDBalanceSnapshot(context: ctx)
            o.id = "snap_\(i)"
            o.date = str(r, "date")
            o.balance = dbl(r, "balance") ?? 0
            o.type = str(r, "type")
            o.isoCurrencyCode = str(r, "isoCurrencyCode")
            o.account = str(r, "accountId").flatMap { accounts[$0] }
        }

        for r in rows("recurringStreams") {
            let o = CDRecurringStream(context: ctx)
            o.id = str(r, "id")
            o.direction = str(r, "direction")
            o.streamDescription = str(r, "description")
            o.merchantName = str(r, "merchantName")
            o.userLabel = str(r, "userLabel")
            o.category = str(r, "category")
            o.frequency = str(r, "frequency")
            o.averageAmount = num(r, "averageAmount")
            o.lastAmount = num(r, "lastAmount")
            o.lastDate = str(r, "lastDate")
            o.predictedNextDate = str(r, "predictedNextDate")
            o.isoCurrencyCode = str(r, "isoCurrencyCode")
            o.isActive = bool(r, "isActive")
            o.status = str(r, "status")
            o.updatedAt = date(r, "updatedAt")
            o.account = str(r, "accountId").flatMap { accounts[$0] }
        }

        var securities: [String: CDSecurity] = [:]
        for r in rows("securities") {
            let o = CDSecurity(context: ctx)
            o.id = str(r, "id")
            o.name = str(r, "name")
            o.tickerSymbol = str(r, "tickerSymbol")
            o.type = str(r, "type")
            o.closePrice = num(r, "closePrice")
            o.isoCurrencyCode = str(r, "isoCurrencyCode")
            securities[o.id ?? ""] = o
        }

        for r in rows("holdings") {
            let o = CDHolding(context: ctx)
            o.id = str(r, "id")
            o.quantity = dbl(r, "quantity") ?? 0
            o.costBasis = num(r, "costBasis")
            o.institutionPrice = num(r, "institutionPrice")
            o.institutionValue = num(r, "institutionValue")
            o.isoCurrencyCode = str(r, "isoCurrencyCode")
            o.updatedAt = date(r, "updatedAt")
            o.account = str(r, "accountId").flatMap { accounts[$0] }
            o.security = str(r, "securityId").flatMap { securities[$0] }
        }

        try ctx.save()
    }
}
