import XCTest

final class PlaidSourceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private let id = PlaidMapping.connectionId(itemId: PlaidSamples.itemId)
    typealias S = PlaidSamples

    override func setUp() {
        super.setUp()
        suiteName = "PlaidSourceTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private var state: PlaidSyncStateStore { PlaidSyncStateStore(defaults: defaults) }

    private func source(_ t: FakePlaidTransport, _ clock: TestClock) -> PlaidSource {
        PlaidSource(connectionId: id, credential: S.credential, keys: S.keys(), transport: t, state: state, clock: { clock.now })
    }

    private func txns(_ snap: BankSnapshot) -> [String: BankTransaction] {
        Dictionary(uniqueKeysWithValues: snap.accounts.flatMap(\.transactions).map { ($0.id, $0) })
    }

    // ── First sync ───────────────────────────────────────────────────

    func testFirstSyncPagesEverythingAndMapsToLedgerConventions() async throws {
        let clock = TestClock(S.now)
        let t = FakePlaidTransport([
            "/accounts/get": [.http(200, S.accounts)],
            "/transactions/sync": [
                .http(200, S.sync(added: [
                    S.txn("lPNjeW1nR6CDn5okmGQ6hEpMo4lLNoSrzqDje", amount: 72.1, date: "2025-12-01", name: "WALMART #1234", merchant: "Walmart"),
                    S.txn("pay1", amount: -2500, date: "2025-11-28", name: "ACME PAYROLL", category: "INCOME", detailed: "INCOME_WAGES"),
                ], next: "c1", hasMore: true)),
                .http(200, S.sync(added: [
                    S.txn("pend1", account: S.card, amount: 9.99, date: "2025-12-05", name: "Uber Eats", pending: true),
                    S.txn("refund", account: S.card, amount: 0, date: "2025-12-02", name: "Adj", category: nil),
                ], next: "c2")),
            ],
        ])
        let snap = try await source(t, clock).fetch(since: nil, force: true)

        XCTAssertEqual(t.paths, ["/accounts/get", "/transactions/sync", "/transactions/sync"])
        let syncBodies = t.bodies("/transactions/sync")
        XCTAssertNil(syncBodies[0]["cursor"])
        XCTAssertEqual(syncBodies[1]["cursor"] as? String, "c1")

        XCTAssertEqual(snap.provider, .plaid)
        XCTAssertEqual(snap.institutionName, "First Platypus Bank")
        XCTAssertEqual(snap.fetchedAt, clock.now)
        XCTAssertEqual(snap.accounts.map(\.id), ["plaid:\(S.checking)", "plaid:\(S.card)"])
        let checking = snap.accounts[0], card = snap.accounts[1]
        XCTAssertEqual(checking.type, "depository")
        XCTAssertEqual(checking.subtype, "checking")
        XCTAssertEqual(checking.currentBalance, 110)
        XCTAssertEqual(checking.availableBalance, 100)
        XCTAssertEqual(checking.isoCurrencyCode, "USD")
        XCTAssertEqual(checking.institutionName, "First Platypus Bank")
        XCTAssertEqual(card.type, "credit")
        XCTAssertEqual(card.currentBalance, 410, "credit stays the positive amount owed")

        let all = txns(snap)
        XCTAssertEqual(all.count, 4)
        let walmart = try XCTUnwrap(all["plaid:lPNjeW1nR6CDn5okmGQ6hEpMo4lLNoSrzqDje"])
        XCTAssertEqual(walmart.accountId, "plaid:\(S.checking)")
        XCTAssertEqual(walmart.amount, 72.1, "Plaid's sign is the ledger's: positive = money out")
        XCTAssertEqual(walmart.name, "WALMART #1234")
        XCTAssertEqual(walmart.merchantName, "Walmart")
        XCTAssertEqual(walmart.category, "FOOD_AND_DRINK")
        XCTAssertEqual(walmart.categoryDetailed, "FOOD_AND_DRINK_RESTAURANT")
        XCTAssertEqual(walmart.paymentChannel, "in store")
        XCTAssertEqual(walmart.date, "2025-12-01")
        XCTAssertFalse(walmart.pending)
        XCTAssertEqual(all["plaid:pay1"]?.amount, -2500)
        XCTAssertEqual(all["plaid:pay1"]?.category, "INCOME")
        XCTAssertEqual(all["plaid:pend1"]?.pending, true)
        XCTAssertEqual(all["plaid:refund"]?.amount.sign, .plus, "no -0")
        XCTAssertNil(all["plaid:refund"]?.category)

        XCTAssertEqual(LedgerDates.day(snap.windowStart), "2025-11-28")
        XCTAssertEqual(snap.windowEnd, clock.now.addingTimeInterval(86_400))

        // Staged, not committed, until the ledger records the fetch.
        let saved = state.load(connectionId: id)
        XCTAssertNil(saved.cursor)
        XCTAssertEqual(saved.staged?.cursor, "c2")
        XCTAssertEqual(saved.staged?.pending.map(\.id), ["plaid:pend1"])
        XCTAssertEqual(saved.staged?.fetchedAt, snap.fetchedAt)
    }

    // ── Cursor persistence ───────────────────────────────────────────

    func testNextSyncContinuesFromTheCursorOnceTheLedgerRecordedIt() async throws {
        let clock = TestClock(S.now)
        let t = FakePlaidTransport([
            "/accounts/get": [.http(200, S.accounts), .http(200, S.accounts)],
            "/transactions/sync": [.http(200, S.sync(next: "c1")), .http(200, S.sync(next: "c2"))],
        ])
        let first = try await source(t, clock).fetch(since: nil, force: true)
        clock.advance(3600)
        _ = try await source(t, clock).fetch(since: first.fetchedAt)
        XCTAssertEqual(t.bodies("/transactions/sync")[1]["cursor"] as? String, "c1")
        let saved = state.load(connectionId: id)
        XCTAssertEqual(saved.cursor, "c1")
        XCTAssertEqual(saved.staged?.cursor, "c2")
    }

    func testAFetchTheLedgerNeverRecordedIsReplayedFromTheCommittedCursor() async throws {
        let clock = TestClock(S.now)
        let t = FakePlaidTransport([
            "/accounts/get": [.http(200, S.accounts), .http(200, S.accounts)],
            "/transactions/sync": [.http(200, S.sync(next: "c1")), .http(200, S.sync(next: "c1b"))],
        ])
        _ = try await source(t, clock).fetch(since: nil, force: true)
        clock.advance(3600)
        // The apply failed: lastSyncAt is still nil.
        _ = try await source(t, clock).fetch(since: nil)
        XCTAssertNil(t.bodies("/transactions/sync")[1]["cursor"], "starts over rather than skipping the lost delta")
    }

    func testMutationDuringPaginationRestartsFromTheStartingCursor() async throws {
        let clock = TestClock(S.now)
        state.save(PlaidSyncState(cursor: "c0", historyReady: true), connectionId: id)
        let t = FakePlaidTransport([
            "/accounts/get": [.http(200, S.accounts)],
            "/transactions/sync": [
                .http(200, S.sync(added: [S.txn("a", amount: 1, date: "2025-12-01", name: "A")], next: "c1", hasMore: true)),
                .http(400, S.error(type: "TRANSACTIONS_ERROR", code: "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION", message: "Underlying transaction data changed")),
                .http(200, S.sync(added: [S.txn("a", amount: 1, date: "2025-12-01", name: "A")], next: "c1x", hasMore: true)),
                .http(200, S.sync(added: [S.txn("b", amount: 2, date: "2025-12-02", name: "B")], next: "c2x")),
            ],
        ])
        let snap = try await source(t, clock).fetch(since: nil, force: true)
        XCTAssertEqual(t.bodies("/transactions/sync").map { $0["cursor"] as? String }, ["c0", "c1", "c0", "c1x"])
        XCTAssertEqual(Set(txns(snap).keys), ["plaid:a", "plaid:b"], "no duplicates from the abandoned pass")
        XCTAssertEqual(state.load(connectionId: id).staged?.cursor, "c2x")
    }

    // ── Pending → posted ─────────────────────────────────────────────

    func testRemovedPendingIsLeftOutAndInsideTheWindow() async throws {
        let clock = TestClock(S.now)
        let t = FakePlaidTransport([
            "/accounts/get": [.http(200, S.accounts), .http(200, S.accounts)],
            "/transactions/sync": [
                .http(200, S.sync(added: [
                    S.txn("p1", amount: 9.99, date: "2025-11-20", name: "Coffee", pending: true),
                    S.txn("p2", amount: 5, date: "2025-12-04", name: "Bagel", pending: true),
                ], next: "c1")),
                .http(200, S.sync(added: [S.txn("posted1", amount: 9.99, date: "2025-11-21", name: "Coffee")],
                                  removed: ["p1"], next: "c2")),
            ],
        ])
        let first = try await source(t, clock).fetch(since: nil, force: true)
        clock.advance(3600)
        let second = try await source(t, clock).fetch(since: first.fetchedAt)

        let ids = Set(txns(second).keys)
        XCTAssertEqual(ids, ["plaid:posted1", "plaid:p2"], "still-pending p2 is re-sent; removed p1 is not")
        XCTAssertLessThanOrEqual(LedgerDates.day(second.windowStart), "2025-11-20",
                                 "the window reaches the removed pending row so LedgerSync drops it")
        XCTAssertEqual(state.load(connectionId: id).staged?.pending.map(\.id), ["plaid:p2"])
    }

    // ── Throttle ─────────────────────────────────────────────────────

    func testThrottleIsQuarterHourOnceHistoryIsReadyAndAMinuteBefore() async throws {
        let clock = TestClock(S.now)
        let t = FakePlaidTransport([
            "/accounts/get": [.http(200, S.accounts), .http(200, S.accounts), .http(200, S.accounts)],
            "/transactions/sync": [.http(200, S.sync(next: "c1", status: "NOT_READY")),
                                   .http(200, S.sync(next: "c2")), .http(200, S.sync(next: "c3"))],
        ])
        let a = try await source(t, clock).fetch(since: nil, force: true)
        clock.advance(90)
        let b = try await source(t, clock).fetch(since: a.fetchedAt) // warm-up: a minute is enough
        clock.advance(5 * 60)
        do {
            _ = try await source(t, clock).fetch(since: b.fetchedAt)
            XCTFail("expected throttle")
        } catch BankSourceError.rateLimited(let retry) {
            XCTAssertEqual(retry, b.fetchedAt.addingTimeInterval(PlaidSource.minInterval))
        }
        XCTAssertEqual(t.paths.filter { $0 == "/accounts/get" }.count, 2)
        _ = try await source(t, clock).fetch(since: b.fetchedAt, force: true)
        XCTAssertEqual(t.paths.filter { $0 == "/accounts/get" }.count, 3)
    }

    // ── Holdings ─────────────────────────────────────────────────────

    func testHoldingsAreJoinedToSecurities() async throws {
        let clock = TestClock(S.now)
        let t = FakePlaidTransport([
            "/accounts/get": [.http(200, S.accountsWithBrokerage)],
            "/transactions/sync": [.http(200, S.sync(next: "c1"))],
            "/investments/holdings/get": [.http(200, S.holdings)],
        ])
        let snap = try await source(t, clock).fetch(since: nil, force: true)
        let ira = try XCTUnwrap(snap.accounts.first { $0.id == "plaid:\(S.brokerage)" })
        XCTAssertEqual(ira.type, "investment")
        XCTAssertEqual(ira.holdings.count, 2)
        let fund = try XCTUnwrap(ira.holdings.first { $0.symbol == "MIPTX" })
        XCTAssertEqual(fund.id, "plaid:\(S.brokerage):plaid:JDdP7XPMklt5vwPmDN45t3KAoWAPmjtpaW7DP")
        XCTAssertEqual(fund.securityId, "plaid:JDdP7XPMklt5vwPmDN45t3KAoWAPmjtpaW7DP")
        XCTAssertEqual(fund.accountId, ira.id)
        XCTAssertEqual(fund.name, "Matthews Pacific Tiger Fund Insti Class")
        XCTAssertEqual(fund.quantity, 23.567)
        XCTAssertEqual(fund.price, 27)
        XCTAssertEqual(fund.value, 636.309)
        XCTAssertEqual(fund.costBasis, 1)
        XCTAssertEqual(fund.isoCurrencyCode, "USD")
        XCTAssertTrue(snap.accounts.first { $0.type == "depository" }?.holdings.isEmpty ?? false)
    }

    func testHoldingsFailureDoesNotFailTheSyncButLoginRequiredDoes() async throws {
        let clock = TestClock(S.now)
        let t = FakePlaidTransport([
            "/accounts/get": [.http(200, S.accountsWithBrokerage), .http(200, S.accountsWithBrokerage)],
            "/transactions/sync": [.http(200, S.sync(next: "c1")), .http(200, S.sync(next: "c1"))],
            "/investments/holdings/get": [
                .http(400, S.error(type: "INVALID_REQUEST", code: "PRODUCTS_NOT_SUPPORTED", message: "nope")),
                .http(400, S.error(type: "ITEM_ERROR", code: "ITEM_LOGIN_REQUIRED", message: "login")),
            ],
        ])
        let snap = try await source(t, clock).fetch(since: nil, force: true)
        XCTAssertEqual(snap.accounts.count, 2)
        do {
            _ = try await source(t, clock).fetch(since: nil, force: true)
            XCTFail("expected authRevoked")
        } catch let e as BankSourceError {
            XCTAssertEqual(e, .authRevoked)
        }
    }

    func testFailureStampsTheThrottleOnlyWhenPlaidAnswered() async throws {
        let clock = TestClock(S.now)
        let t = FakePlaidTransport(["/accounts/get": [.fail(URLError(.timedOut)), .http(500, "")]])
        _ = try? await source(t, clock).fetch(since: nil, force: true)
        XCTAssertNil(state.load(connectionId: id).lastRequestAt)
        _ = try? await source(t, clock).fetch(since: nil, force: true)
        XCTAssertEqual(state.load(connectionId: id).lastRequestAt, clock.now)
    }
}
