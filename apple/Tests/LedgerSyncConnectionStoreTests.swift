import CoreData
import XCTest

/// Phase 2: `CoreDataConnectionStore` — connect, list, health, failures, remove.
final class LedgerSyncConnectionStoreTests: XCTestCase {
    var persistence: PersistenceController!
    var store: CoreDataConnectionStore!
    let at = Date(timeIntervalSince1970: LedgerSyncTests.now)

    override func setUp() {
        super.setUp()
        persistence = PersistenceController(inMemory: true)
        store = CoreDataConnectionStore(persistence: persistence)
    }

    func testUpsertBeforeFirstFetchListsAnActiveConnection() throws {
        try store.upsertConnection(id: "sfin_1", provider: .simplefin, displayName: "SimpleFIN", at: at)
        try store.upsertConnection(id: "sfin_1", provider: .simplefin, displayName: "SimpleFIN", at: at)

        let all = try store.connections()
        XCTAssertEqual(all, [BankConnection(id: "sfin_1", provider: .simplefin, displayName: "SimpleFIN",
                                            status: .active, lastSyncAt: nil, lastError: nil, accountCount: 0)])
        XCTAssertNil(try store.connection(id: "nope"))
    }

    func testSyncFillsTheConnectionAndUpsertKeepsItsName() throws {
        try store.upsertConnection(id: "sfin_1", provider: .simplefin, displayName: "SimpleFIN", at: at)
        _ = try LedgerSync(persistence: persistence).apply(LedgerSyncTests().chase(), connectionId: "sfin_1")

        var conn = try XCTUnwrap(store.connection(id: "sfin_1"))
        XCTAssertEqual(conn.displayName, "Chase")
        XCTAssertEqual(conn.accountCount, 2)
        XCTAssertEqual(conn.lastSyncAt, at)

        // Reconnecting the same Access URL reactivates without renaming it back.
        try store.recordFailure(id: "sfin_1", error: .authRevoked, at: at)
        try store.upsertConnection(id: "sfin_1", provider: .simplefin, displayName: "SimpleFIN", at: at)
        conn = try XCTUnwrap(store.connection(id: "sfin_1"))
        XCTAssertEqual(conn.displayName, "Chase")
        XCTAssertEqual(conn.status, .active)
        XCTAssertNil(conn.lastError)
    }

    func testRecordFailureStoresTheCodeAndIgnoresRateLimits() throws {
        try store.upsertConnection(id: "sfin_1", provider: .simplefin, displayName: "SimpleFIN", at: at)

        try store.recordFailure(id: "sfin_1", error: .rateLimited(retryAfter: nil), at: at)
        XCTAssertEqual(try store.connection(id: "sfin_1")?.status, .active, "throttling is not a failure")
        XCTAssertNil(try store.connection(id: "sfin_1")?.lastError)

        try store.recordFailure(id: "sfin_1", error: .authRevoked, at: at)
        var conn = try XCTUnwrap(store.connection(id: "sfin_1"))
        XCTAssertEqual(conn.status, .error)
        XCTAssertEqual(conn.lastError, "SIMPLEFIN_ACCESS_REVOKED")
        XCTAssertEqual(BankConnection.describe(error: conn.lastError), BankSourceError.authRevoked.userMessage)

        try store.recordFailure(id: "sfin_1", error: .provider(code: "SIMPLEFIN_HTTP_500", message: "x"), at: at)
        conn = try XCTUnwrap(store.connection(id: "sfin_1"))
        XCTAssertEqual(BankConnection.describe(error: conn.lastError), "The last sync failed (SIMPLEFIN_HTTP_500).")

        // A later rate limit leaves the real failure in place.
        try store.recordFailure(id: "sfin_1", error: .rateLimited(retryAfter: at), at: at)
        XCTAssertEqual(try store.connection(id: "sfin_1")?.lastError, "SIMPLEFIN_HTTP_500")

        // Unknown connection: nothing to record, nothing created.
        try store.recordFailure(id: "ghost", error: .authRevoked, at: at)
        XCTAssertEqual(try store.connections().map(\.id), ["sfin_1"])
    }

    func testRemoveDeletesTheConnectionAndEverythingItBroughtIn() throws {
        let sync = LedgerSync(persistence: persistence)
        let helper = LedgerSyncTests()
        _ = try sync.apply(helper.chase(), connectionId: "sfin_1")
        // A second, unrelated connection and a manual container must survive.
        var other = helper.draft()
        other.accounts = [.init(id: "sfin:ACT-OTHER", name: "Savings", type: "depository", subtype: "savings",
                                currentBalance: 10, transactions: [
                                    helper.tx("ACT-OTHER", "o1", 1, daysAgo: 1, name: "INTEREST"),
                                ])]
        _ = try sync.apply(other.build(), connectionId: "sfin_2")
        let ctx = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        ctx.persistentStoreCoordinator = persistence.container.persistentStoreCoordinator
        let manual = CDItem(context: ctx); manual.id = "manual"; manual.source = "manual"
        try ctx.save()

        XCTAssertEqual(try store.connections().map(\.id), ["sfin_1", "sfin_2"], "manual is not a bank connection")
        try store.removeConnection(id: "sfin_1")
        try store.removeConnection(id: "sfin_1") // idempotent

        let check = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        check.persistentStoreCoordinator = persistence.container.persistentStoreCoordinator
        func ids(_ entity: String) throws -> [String] {
            let r = NSFetchRequest<NSManagedObject>(entityName: entity)
            return try check.fetch(r).compactMap { $0.value(forKey: "id") as? String }.sorted()
        }
        XCTAssertEqual(try store.connections().map(\.id), ["sfin_2"])
        XCTAssertEqual(try ids("CDItem"), ["manual", "sfin_2"])
        XCTAssertEqual(try ids("CDAccount"), ["sfin:ACT-OTHER"])
        XCTAssertEqual(try ids("CDTransaction"), ["sfin:ACT-OTHER:o1"])
        XCTAssertEqual(try ids("CDBalanceSnapshot").count, 1)
    }
}
