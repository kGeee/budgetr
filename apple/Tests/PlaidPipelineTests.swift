import CoreData
import XCTest

/// Plaid end to end, faking only the network and the Keychain: Plaid JSON →
/// PlaidConnector / PlaidSource → real LedgerSync (in-memory Core Data) →
/// SummaryBuilder, driven through BankRefreshCoordinator like the app does.
@MainActor
final class PlaidPipelineTests: XCTestCase {
    private var persistence: PersistenceController!
    private var defaults: UserDefaults!
    private var suiteName: String!
    typealias S = PlaidSamples

    override func setUp() {
        super.setUp()
        persistence = PersistenceController(inMemory: true)
        suiteName = "PlaidPipelineTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func count(_ entity: String) throws -> Int {
        try persistence.container.viewContext.count(for: NSFetchRequest<NSFetchRequestResult>(entityName: entity))
    }

    private func counts() throws -> [Int] {
        try ["CDAccount", "CDTransaction", "CDBalanceSnapshot", "CDItem"].map(count)
    }

    private func timeless(_ s: Summary) throws -> NSDictionary {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        json["asOf"] = nil
        return json as NSDictionary
    }

    private let firstPage = PlaidSamples.sync(added: [
        PlaidSamples.txn("walmart", amount: 72.1, date: "2025-12-01", name: "WALMART #1234", merchant: "Walmart"),
        PlaidSamples.txn("payroll", amount: -2500, date: "2025-11-28", name: "ACME PAYROLL", category: "INCOME", detailed: "INCOME_WAGES"),
        PlaidSamples.txn("p1", account: PlaidSamples.card, amount: 9.99, date: "2025-12-05", name: "Uber Eats", pending: true),
    ], next: "c1")

    func testConnectSyncAndPendingPostingThroughTheRealLedger() async throws {
        let clock = TestClock(S.now)
        let t = FakePlaidTransport([
            "/item/public_token/exchange": [.http(200, #"{"access_token":"\#(S.accessToken)","item_id":"\#(S.itemId)"}"#)],
            "/accounts/get": [.http(200, S.accounts), .http(200, S.accounts), .http(200, S.accounts)],
            "/transactions/sync": [
                .http(200, firstPage),
                .http(200, S.sync(added: [S.txn("posted1", account: S.card, amount: 9.99, date: "2025-12-05", name: "Uber Eats")],
                                  removed: ["p1"], next: "c2")),
                .http(200, S.sync(next: "c2")),
            ],
        ])
        let connector = PlaidConnector(transport: t, credentials: InMemoryPlaidCredentialStore(keys: S.keys()),
                                       defaults: defaults, clock: { clock.now }, background: { _ in })
        let coordinator = BankRefreshCoordinator(
            connectors: [connector], ledger: LedgerSync(persistence: persistence),
            store: CoreDataConnectionStore(persistence: persistence), now: { clock.now })
        let builder = SummaryBuilder(persistence: persistence)

        // Connect: exchange + one forced sync.
        let outcome = try await coordinator.connect(setupToken: S.publicToken, provider: .plaid)
        XCTAssertEqual(outcome.connectionId, "plaid:\(S.itemId)")
        XCTAssertNil(outcome.firstSyncMessage)
        let conn = try XCTUnwrap(try coordinator.connections().first)
        XCTAssertEqual(conn.provider, .plaid)
        XCTAssertEqual(conn.displayName, "First Platypus Bank")
        XCTAssertEqual(conn.accountCount, 2)
        XCTAssertEqual(conn.lastSyncAt, clock.now)

        let s1 = try builder.buildSummary(asOf: clock.now)
        let accounts = Dictionary(uniqueKeysWithValues: s1.accounts.map { ($0.id, $0) })
        XCTAssertEqual(accounts["plaid:\(S.checking)"]?.kind, "depository")
        XCTAssertEqual(accounts["plaid:\(S.checking)"]?.cents, 11_000)
        XCTAssertEqual(accounts["plaid:\(S.card)"]?.kind, "credit")
        XCTAssertEqual(accounts["plaid:\(S.card)"]?.cents, -41_000, "credit card owed is negative in the summary")
        XCTAssertEqual(s1.netWorth.cents, 11_000 - 41_000)
        let recent = Dictionary(uniqueKeysWithValues: s1.recent.map { ($0.id, $0) })
        XCTAssertEqual(Set(recent.keys), ["plaid:walmart", "plaid:payroll", "plaid:p1"])
        XCTAssertEqual(recent["plaid:walmart"]?.cents, -7_210, "money out is negative on the phone")
        XCTAssertEqual(recent["plaid:payroll"]?.cents, 250_000)
        XCTAssertEqual(recent["plaid:p1"]?.pending, true)

        // Later: the pending charge posts under a new id; Plaid removes the old one.
        clock.advance(20 * 60)
        let quiet = await coordinator.refreshBanks(manual: false)
        XCTAssertNil(quiet)
        XCTAssertEqual(try count("CDTransaction"), 3)
        let s2 = try builder.buildSummary(asOf: clock.now)
        XCTAssertEqual(Set(s2.recent.map(\.id)), ["plaid:walmart", "plaid:payroll", "plaid:posted1"])
        XCTAssertTrue(s2.recent.filter(\.pending).isEmpty)
        XCTAssertEqual(t.bodies("/transactions/sync")[1]["cursor"] as? String, "c1")

        // Nothing new: the same rows, the same summary.
        clock.advance(20 * 60)
        let rows = try counts()
        _ = await coordinator.refreshBanks(manual: false)
        XCTAssertEqual(t.bodies("/transactions/sync")[2]["cursor"] as? String, "c2")
        XCTAssertEqual(try counts(), rows)
        XCTAssertEqual(try timeless(s2), try timeless(try builder.buildSummary(asOf: clock.now)))
    }

    func testTheSameSnapshotAppliedTwiceAddsNoRows() async throws {
        let clock = TestClock(S.now)
        let t = FakePlaidTransport([
            "/accounts/get": [.http(200, S.accountsWithBrokerage)],
            "/transactions/sync": [.http(200, firstPage)],
            "/investments/holdings/get": [.http(200, S.holdings)],
        ])
        let id = "plaid:\(S.itemId)"
        let source = PlaidSource(connectionId: id, credential: S.credential, keys: S.keys(), transport: t,
                                 state: PlaidSyncStateStore(defaults: defaults), clock: { clock.now })
        let ledger = LedgerSync(persistence: persistence)
        try CoreDataConnectionStore(persistence: persistence).upsertConnection(id: id, provider: .plaid, displayName: "Plaid", at: clock.now)
        let snap = try await source.fetch(since: nil, force: true)

        let r1 = try ledger.apply(snap, connectionId: id)
        XCTAssertEqual(r1.accounts, 2)
        XCTAssertEqual(r1.added, 2, "the card's pending row has no account in this item, so only checking's two land")
        let rows = try counts() + [try count("CDHolding"), try count("CDSecurity")]
        XCTAssertEqual(rows.suffix(2), [2, 2])
        let s1 = try SummaryBuilder(persistence: persistence).buildSummary(asOf: clock.now)

        let r2 = try ledger.apply(snap, connectionId: id)
        XCTAssertEqual(r2.added, 0)
        XCTAssertEqual(r2.removed, 0)
        XCTAssertEqual(try counts() + [try count("CDHolding"), try count("CDSecurity")], rows)
        XCTAssertEqual(try timeless(s1), try timeless(try SummaryBuilder(persistence: persistence).buildSummary(asOf: clock.now)))
    }
}
