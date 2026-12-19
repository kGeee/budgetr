import CoreData
import XCTest

/// The standalone iPhone end to end, faking only the network and the Keychain:
/// raw simplefin-accounts.json → SimpleFINSource → LedgerSync (in-memory Core
/// Data) → SummaryBuilder, plus the same path driven through
/// BankRefreshCoordinator.connect with a fake claim.
@MainActor
final class StandalonePipelineTests: XCTestCase {
    private var persistence: PersistenceController!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var fixtureBody: String!

    private let connectionId = "sfin_pipeline"
    /// The fixture's `now` (2025-12-06T05:46:40Z).
    private let now = SFTest.now

    override func setUpWithError() throws {
        persistence = PersistenceController(inMemory: true)
        suiteName = "StandalonePipelineTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        fixtureBody = String(decoding: try Fixtures.data("simplefin-accounts.json"), as: UTF8.self)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }

    private func source(_ transport: FakeSimpleFINTransport, _ clock: TestClock) -> SimpleFINSource {
        SimpleFINSource(
            connectionId: connectionId, accessURL: SFTest.access, transport: transport,
            throttle: SimpleFINFetchThrottle(defaults: defaults), clock: { clock.now })
    }

    private func count(_ entity: String) throws -> Int {
        try persistence.container.viewContext.count(for: NSFetchRequest<NSFetchRequestResult>(entityName: entity))
    }

    /// The summary as JSON with the clock fields removed, for run-to-run equality.
    private func timeless(_ s: Summary) throws -> NSDictionary {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        json["asOf"] = nil
        return json as NSDictionary
    }

    private func assertFixtureSummary(_ s: Summary, file: StaticString = #filePath, line: UInt = #line) {
        // Accounts: signed, liabilities negative, sorted by id.
        let accounts = Dictionary(uniqueKeysWithValues: s.accounts.map { ($0.id, $0) })
        XCTAssertEqual(s.accounts.map(\.id), ["sfin:ACT-BRK", "sfin:ACT-CC", "sfin:ACT-CHK", "sfin:ACT-UNK"], file: file, line: line)
        XCTAssertEqual(accounts["sfin:ACT-CHK"]?.kind, "depository", file: file, line: line)
        XCTAssertEqual(accounts["sfin:ACT-CHK"]?.cents, 150_025, file: file, line: line)
        XCTAssertEqual(accounts["sfin:ACT-CC"]?.kind, "credit", file: file, line: line)
        XCTAssertEqual(accounts["sfin:ACT-CC"]?.cents, -81_240, "credit card is negative", file: file, line: line)
        XCTAssertEqual(accounts["sfin:ACT-BRK"]?.kind, "investment", file: file, line: line)
        XCTAssertEqual(accounts["sfin:ACT-BRK"]?.cents, 5_234_010, file: file, line: line)
        XCTAssertEqual(accounts["sfin:ACT-UNK"]?.cents, -12_000, "negative-balance unknown account is a liability", file: file, line: line)

        // Net worth: assets − liabilities = 1500.25 + 52340.10 − 812.40 − 120.
        XCTAssertEqual(s.netWorth.cents, 5_290_795, file: file, line: line)
        XCTAssertEqual(s.netWorth.spark.last?.cents, 5_290_795, file: file, line: line)

        // Recent: all seven rows, outflows negative, the pending one flagged.
        let recent = Dictionary(uniqueKeysWithValues: s.recent.map { ($0.id, $0) })
        XCTAssertEqual(Set(recent.keys), [
            "sfin:ACT-CHK:t1", "sfin:ACT-CHK:t2", "sfin:ACT-CHK:p1", "sfin:ACT-CHK:t3",
            "sfin:ACT-CC:c1t", "sfin:ACT-CC:c2t", "sfin:ACT-BRK:d1",
        ], file: file, line: line)
        XCTAssertEqual(recent["sfin:ACT-CHK:p1"]?.pending, true, file: file, line: line)
        XCTAssertEqual(recent["sfin:ACT-CHK:p1"]?.cents, -999, file: file, line: line)
        XCTAssertEqual(s.recent.filter(\.pending).map(\.id), ["sfin:ACT-CHK:p1"], file: file, line: line)
        XCTAssertEqual(recent["sfin:ACT-CHK:t2"]?.cents, 250_000, "payroll is an inflow", file: file, line: line)
        XCTAssertEqual(recent["sfin:ACT-CHK:t1"]?.cents, -4_210, file: file, line: line)
        XCTAssertEqual(recent["sfin:ACT-CHK:t3"]?.merchant, "Oak Apartments", file: file, line: line)
        // The ledger tape (since the first of last month) carries the same rows.
        XCTAssertEqual(Set(s.tape.map(\.id)), Set(recent.keys), file: file, line: line)
    }

    // ── Source → ledger → summary ────────────────────────────────────

    func testFixtureFlowsThroughTheWholePipelineAndIsIdempotent() async throws {
        let clock = TestClock(now)
        // The first fetch is two 45-day requests; the refresh after it is one.
        let transport = FakeSimpleFINTransport(Array(repeating: .http(200, fixtureBody), count: 3))
        let src = source(transport, clock)
        let ledger = LedgerSync(persistence: persistence)
        let store = CoreDataConnectionStore(persistence: persistence)
        let builder = SummaryBuilder(persistence: persistence)
        try store.upsertConnection(id: connectionId, provider: .simplefin, displayName: "SimpleFIN", at: clock.now)

        // First run: a full 90-day fetch.
        let first = try await src.fetch(since: nil, force: true)
        let r1 = try ledger.apply(first, connectionId: connectionId)
        XCTAssertEqual(r1.accounts, 4)
        XCTAssertEqual(r1.added, 7)
        XCTAssertEqual(r1.warnings, ["Fidelity: Re-authenticate at your bank."])
        let s1 = try builder.buildSummary(asOf: clock.now)
        assertFixtureSummary(s1)
        let conn = try XCTUnwrap(try store.connection(id: connectionId))
        XCTAssertEqual(conn.displayName, "Chase, Fidelity")
        XCTAssertEqual(conn.accountCount, 4)
        XCTAssertEqual(conn.lastSyncAt, clock.now)

        let rows = try ["CDAccount", "CDTransaction", "CDBalanceSnapshot", "CDItem"].map(count)

        // Second run, past the hourly throttle, the same server answer.
        clock.advance(2 * 3600)
        let second = try await src.fetch(since: conn.lastSyncAt)
        XCTAssertEqual(transport.requestCount, 3)
        let r2 = try ledger.apply(second, connectionId: connectionId)
        XCTAssertEqual(r2.added, 0)
        XCTAssertEqual(r2.modified, 7, "web parity: every re-read row counts as modified")
        XCTAssertEqual(r2.removed, 0)
        XCTAssertEqual(try ["CDAccount", "CDTransaction", "CDBalanceSnapshot", "CDItem"].map(count), rows,
                       "a second identical sync adds no rows")

        let s2 = try builder.buildSummary(asOf: clock.now)
        assertFixtureSummary(s2)
        XCTAssertNotEqual(s1.asOf, s2.asOf)
        XCTAssertEqual(try timeless(s1), try timeless(s2))
    }

    /// The view context must see a background sync before the next summary,
    /// even for objects it already holds (AppShell's @FetchRequest rows).
    func testSummaryOnTheViewContextSeesALaterBackgroundSync() async throws {
        let clock = TestClock(now)
        let transport = FakeSimpleFINTransport([.http(200, fixtureBody), .http(200, fixtureBody)])
        let ledger = LedgerSync(persistence: persistence)
        try CoreDataConnectionStore(persistence: persistence)
            .upsertConnection(id: connectionId, provider: .simplefin, displayName: "SimpleFIN", at: clock.now)
        _ = try ledger.apply(try await source(transport, clock).fetch(since: nil, force: true), connectionId: connectionId)

        // Hold the checking account on the view context, as a live fetch would.
        let req = NSFetchRequest<CDAccount>(entityName: "CDAccount")
        req.predicate = NSPredicate(format: "id == %@", "sfin:ACT-CHK")
        let held = try XCTUnwrap(persistence.container.viewContext.fetch(req).first)
        XCTAssertEqual(held.currentBalance?.doubleValue, 1500.25)

        let changed = fixtureBody.replacingOccurrences(of: "\"1500.25\"", with: "\"1600.25\"")
        XCTAssertNotEqual(changed, fixtureBody)
        clock.advance(2 * 3600)
        transport.enqueue(.http(200, changed))
        transport.enqueue(.http(200, changed))
        _ = try ledger.apply(try await source(transport, clock).fetch(since: nil, force: true), connectionId: connectionId)

        let s = try SummaryBuilder(persistence: persistence).buildSummary(asOf: clock.now)
        XCTAssertEqual(s.accounts.first { $0.id == "sfin:ACT-CHK" }?.cents, 160_025)
        withExtendedLifetime(held) {}
    }

    // ── Coordinator → connector → ledger → store ─────────────────────

    func testConnectThroughTheCoordinatorClaimsSyncsAndBuildsTheSummary() async throws {
        let clock = TestClock(now)
        let transport = FakeSimpleFINTransport([.http(200, SFTest.access), .http(200, fixtureBody), .http(200, fixtureBody)])
        let credentials = InMemorySimpleFINCredentialStore()
        let connector = SimpleFINConnector(
            transport: transport, credentials: credentials, defaults: defaults, clock: { clock.now })
        let coordinator = BankRefreshCoordinator(
            connectors: [connector],
            ledger: LedgerSync(persistence: persistence),
            store: CoreDataConnectionStore(persistence: persistence),
            now: { clock.now })

        let outcome = try await coordinator.connect(setupToken: "  \(SFTest.b64(SFTest.claim))\n", provider: .simplefin)

        let id = SimpleFINSetup.connectionId(forAccessURL: SFTest.access)
        XCTAssertEqual(outcome.connectionId, id)
        XCTAssertEqual(outcome.firstSyncMessage, "Fidelity: Re-authenticate at your bank.")
        XCTAssertEqual(try credentials.accessURL(forConnection: id), SFTest.access, "credential kept")
        XCTAssertEqual(transport.requests.first?.url?.absoluteString, SFTest.claim)
        XCTAssertEqual(transport.requestCount, 3, "claim + one forced 90-day fetch (two requests)")

        let connections = try coordinator.connections()
        XCTAssertEqual(connections.map(\.id), [id])
        XCTAssertEqual(connections.first?.accountCount, 4)
        XCTAssertEqual(connections.first?.lastSyncAt, clock.now)
        XCTAssertEqual(connections.first?.displayName, "Chase, Fidelity")

        // What CompanionStore.refresh() does next in standalone mode.
        let s1 = try SummaryBuilder(persistence: persistence).buildSummary(asOf: clock.now)
        assertFixtureSummary(s1)

        // An automatic refresh inside the hour is throttled silently and sends nothing.
        clock.advance(10 * 60)
        let quiet = await coordinator.refreshBanks(manual: false)
        XCTAssertNil(quiet)
        XCTAssertEqual(transport.requestCount, 3)

        // Past the hour, the same answer again changes nothing.
        clock.advance(2 * 3600)
        transport.enqueue(.http(200, fixtureBody))
        let rows = try count("CDTransaction")
        _ = await coordinator.refreshBanks(manual: false)
        XCTAssertEqual(transport.requestCount, 4)
        XCTAssertEqual(try count("CDTransaction"), rows)
        let s2 = try SummaryBuilder(persistence: persistence).buildSummary(asOf: clock.now)
        XCTAssertEqual(try timeless(s1), try timeless(s2))
    }
}
