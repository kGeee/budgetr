import CoreData
import XCTest

// Phase 10: background refresh decisions, connect stages and cancellation,
// what a connection brought in, erasing everything, the onboarding's logic,
// and the Activity screen's day labels and purchases line.

private let now = Date(timeIntervalSince1970: 1_797_000_000) // 2026-12-11 UTC

// ── Fakes ────────────────────────────────────────────────────────────

private final class StubSource: BankSource, @unchecked Sendable {
    let kind = BankProviderKind.simplefin
    let capabilities: BankCapabilities = []
    let connectionId: String
    let snapshot: BankSnapshot?
    let delay: Duration?

    init(_ id: String, snapshot: BankSnapshot? = nil, delay: Duration? = nil) {
        connectionId = id
        self.snapshot = snapshot
        self.delay = delay
    }

    func fetch(since lastSuccessfulFetch: Date?, force: Bool) async throws -> BankSnapshot {
        if let delay { try await Task.sleep(for: delay) }
        guard let snapshot else { throw BankSourceError.badResponse }
        return snapshot
    }
}

private final class StubConnector: BankConnecting, @unchecked Sendable {
    let kind = BankProviderKind.simplefin
    var sources: [String: StubSource] = [:]
    var newId = "sfin_ship"
    var forgotten: [String] = []

    func connect(setupToken: String) async throws -> String { newId }
    func source(forConnection connectionId: String) throws -> BankSource {
        guard let s = sources[connectionId] else { throw BankSourceError.authRevoked }
        return s
    }
    func forget(connectionId: String) throws { forgotten.append(connectionId) }
}

private final class RecordingStore: BankConnectionStore {
    var rows: [BankConnection] = []
    var failures: [String] = []
    func connections() throws -> [BankConnection] { rows }
    func connection(id: String) throws -> BankConnection? { rows.first { $0.id == id } }
    func upsertConnection(id: String, provider: BankProviderKind, displayName: String, at: Date) throws {
        rows.append(BankConnection(id: id, provider: provider, displayName: displayName, status: .active,
                                   lastSyncAt: nil, lastError: nil, accountCount: 0))
    }
    func recordFailure(id: String, error: BankSourceError, at: Date) throws { failures.append(id) }
    func removeConnection(id: String) throws { rows.removeAll { $0.id == id } }
}

private final class NullLedger: LedgerSyncing {
    func apply(_ snapshot: BankSnapshot, connectionId: String) throws -> LedgerSyncResult {
        LedgerSyncResult(accounts: snapshot.accounts.count, warnings: [])
    }
}

private func snapshot(_ accounts: [BankAccount], name: String = "Chase") -> BankSnapshot {
    BankSnapshot(provider: .simplefin, fetchedAt: now, windowStart: now.addingTimeInterval(-90 * 86_400),
                 windowEnd: now.addingTimeInterval(86_400), institutionName: name, accounts: accounts, messages: [])
}

private func txn(_ id: String, account: String, _ amount: Double, _ date: String, pending: Bool = false) -> BankTransaction {
    BankTransaction(id: id, accountId: account, amount: amount, isoCurrencyCode: "USD", date: date,
                    name: "Shop \(id)", merchantName: nil, pending: pending)
}

private func sampleAccounts() -> [BankAccount] {
    [
        BankAccount(id: "sfin:CARD", name: "Sapphire", institutionName: "Chase", type: "credit", subtype: nil,
                    currentBalance: 420.5, availableBalance: nil, isoCurrencyCode: "USD", balanceDate: now,
                    transactions: [txn("c1", account: "sfin:CARD", 12, "2026-11-02")]),
        BankAccount(id: "sfin:CHK", name: "Checking", institutionName: "Chase", type: "depository", subtype: "checking",
                    currentBalance: 1_000, availableBalance: 990, isoCurrencyCode: "USD", balanceDate: now,
                    transactions: [txn("k1", account: "sfin:CHK", 42.1, "2026-09-12"),
                                   txn("k2", account: "sfin:CHK", -2_000, "2026-12-01"),
                                   txn("k3", account: "sfin:CHK", 5, "2026-12-10", pending: true)]),
    ]
}

// ── Background refresh ───────────────────────────────────────────────

final class BackgroundRefreshPolicyTests: XCTestCase {
    func testPlanFollowsTheMode() {
        XCTAssertEqual(BackgroundRefreshPolicy.plan(isStandalone: true, isPaired: true), .standalone,
                       "standalone reports phase paired too; standalone wins")
        XCTAssertEqual(BackgroundRefreshPolicy.plan(isStandalone: false, isPaired: true), .relay)
        XCTAssertEqual(BackgroundRefreshPolicy.plan(isStandalone: false, isPaired: false), .nothing)
    }

    func testStandaloneAsksLessOftenThanThePairedRelay() {
        XCTAssertEqual(BackgroundRefreshPolicy.nextInterval(for: .relay), 30 * 60)
        XCTAssertEqual(BackgroundRefreshPolicy.nextInterval(for: .standalone), 4 * 3600)
        XCTAssertGreaterThanOrEqual(BackgroundRefreshPolicy.nextInterval(for: .standalone), 3600,
                                    "never sooner than SimpleFIN's hourly throttle")
        XCTAssertLessThan(BackgroundRefreshPolicy.budget, .seconds(30), "inside iOS's app-refresh allowance")
    }

    func testWorkThatFinishesInTimeReturnsItsValue() async {
        let outcome = await BackgroundRefreshPolicy.run(within: .seconds(5)) { 42 }
        guard case .finished(let v) = outcome else { return XCTFail("expected finished") }
        XCTAssertEqual(v, 42)
    }

    func testWorkThatOverrunsIsCancelledAndReportsTimedOut() async {
        let started = Date()
        let outcome = await BackgroundRefreshPolicy.run(within: .milliseconds(50)) { () -> Bool in
            do { try await Task.sleep(for: .seconds(10)); return false } catch { return true }
        }
        guard case .timedOut = outcome else { return XCTFail("expected timedOut") }
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "the overrunning work honoured cancellation")
    }
}

// ── Coordinator: stages and cancellation ─────────────────────────────

@MainActor
final class CoordinatorShipTests: XCTestCase {
    func testConnectReportsClaimingSavingFetchingInOrder() async throws {
        let connector = StubConnector()
        connector.sources["sfin_ship"] = StubSource("sfin_ship", snapshot: snapshot([]))
        let coordinator = BankRefreshCoordinator(connectors: [connector], ledger: NullLedger(), store: RecordingStore(), now: { now })
        var stages: [BankConnectStage] = []
        let outcome = try await coordinator.connect(setupToken: "token", provider: .simplefin) { stages.append($0) }
        XCTAssertEqual(stages, [.claiming, .saving, .fetching])
        XCTAssertEqual(outcome.connectionId, "sfin_ship")
    }

    func testACancelledRefreshRecordsNoFailure() async {
        let connector = StubConnector()
        let store = RecordingStore()
        store.rows = [BankConnection(id: "a", provider: .simplefin, displayName: "A", status: .active,
                                     lastSyncAt: nil, lastError: nil, accountCount: 1)]
        connector.sources["a"] = StubSource("a", snapshot: snapshot([]), delay: .seconds(10))
        let coordinator = BankRefreshCoordinator(connectors: [connector], ledger: NullLedger(), store: store, now: { now })
        let task = Task { await coordinator.refreshBanks(manual: false) }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let message = await task.value
        XCTAssertNil(message, "running out of time is not the bank's problem")
        XCTAssertTrue(store.failures.isEmpty, "nothing recorded against the connection")
    }
}

// ── What a connection brought in, and erasing it all ─────────────────

@MainActor
final class InventoryAndEraseTests: XCTestCase {
    private var persistence: PersistenceController!
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        persistence = PersistenceController(inMemory: true)
        suite = "StandaloneShipTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func land(_ id: String = "sfin_ship") throws {
        try CoreDataConnectionStore(persistence: persistence).upsertConnection(id: id, provider: .simplefin, displayName: "SimpleFIN", at: now)
        _ = try LedgerSync(persistence: persistence).apply(snapshot(sampleAccounts()), connectionId: id)
    }

    private func count(_ entity: String) throws -> Int {
        try persistence.container.viewContext.count(for: NSFetchRequest<NSFetchRequestResult>(entityName: entity))
    }

    func testInventoryListsAccountsCashFirstWithHistoryRange() throws {
        try land()
        let inv = try ConnectionInventory.read(connectionId: "sfin_ship", container: persistence.container)
        XCTAssertEqual(inv.accounts.map(\.name), ["Checking", "Sapphire"])
        XCTAssertEqual(inv.accounts.last?.balance, 420.5)
        XCTAssertTrue(inv.accounts.last?.isLiability ?? false)
        XCTAssertEqual(inv.transactionCount, 4)
        XCTAssertEqual(inv.pendingCount, 1)
        XCTAssertEqual(inv.earliestDate, "2026-09-12")
        XCTAssertEqual(inv.latestDate, "2026-12-10")
        XCTAssertEqual(try ConnectionInventory.read(connectionId: "nope", container: persistence.container), .empty)
    }

    func testExcludingAnAccountShowsInTheInventory() throws {
        try land()
        try CoreDataLedgerEditor(context: persistence.container.viewContext).setAccountExcluded(accountId: "sfin:CARD", true)
        let inv = try ConnectionInventory.read(connectionId: "sfin_ship", container: persistence.container)
        XCTAssertEqual(inv.accounts.first { $0.id == "sfin:CARD" }?.excluded, true)
    }

    func testEraseDisconnectsWipesTheLedgerStoresFilesAndDefaults() throws {
        try land()
        let connector = StubConnector()
        let coordinator = BankRefreshCoordinator(connectors: [connector], ledger: LedgerSync(persistence: persistence),
                                                 store: CoreDataConnectionStore(persistence: persistence), now: { now })
        let shared = InMemorySharedLedgerStore(SharedLedgerState(people: [.init(id: "p", name: "Maya", createdAt: 0)]))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cache = dir.appendingPathComponent("standalone-summary.json")
        try Data("{}".utf8).write(to: cache)
        AppMode.standalone.save(to: defaults)
        defaults.set(1.0, forKey: "budgetr.simplefin.lastFetch.sfin_ship")
        OnboardingProgress(entry: .firstRun, step: .connected, connectionId: "sfin_ship").save(to: defaults)
        defaults.set("keep", forKey: "someone.elses.key")
        var swept = 0

        let report = StandaloneDataEraser(
            manager: coordinator, credentialSweeps: [{ swept += 1 }, { swept += 1 }],
            container: persistence.container, sharedStore: shared, files: [cache, dir.appendingPathComponent("missing.json")],
            defaults: defaults
        ).eraseAll()

        XCTAssertTrue(report.isClean, "\(report.problems)")
        XCTAssertEqual(report.connectionsRemoved, 1)
        XCTAssertEqual(connector.forgotten, ["sfin_ship"], "the credential is forgotten through its connector")
        XCTAssertEqual(swept, 2)
        for entity in ["CDItem", "CDAccount", "CDTransaction", "CDBalanceSnapshot"] {
            XCTAssertEqual(try count(entity), 0, entity)
        }
        XCTAssertTrue(shared.load().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertEqual(AppMode.load(from: defaults), .paired, "back to first run")
        XCTAssertNil(defaults.object(forKey: "budgetr.simplefin.lastFetch.sfin_ship"))
        XCTAssertNil(OnboardingProgress.load(.firstRun, from: defaults))
        XCTAssertEqual(defaults.string(forKey: "someone.elses.key"), "keep")
    }

    func testEraseCarriesOnPastAFailingSweepAndSaysSo() throws {
        try land()
        struct Boom: Error {}
        let report = StandaloneDataEraser(manager: nil, credentialSweeps: [{ throw Boom() }],
                                          container: persistence.container, sharedStore: nil, defaults: defaults).eraseAll()
        XCTAssertEqual(report.problems.count, 1)
        XCTAssertEqual(try count("CDTransaction"), 0, "the ledger is still wiped")
    }
}

// ── Onboarding logic ─────────────────────────────────────────────────

final class OnboardingLogicTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!

    override func setUp() {
        super.setUp()
        suite = "OnboardingLogicTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testFirstRunHasFiveStepsAndAddBankSkipsTheIntro() {
        XCTAssertEqual(OnboardingEntry.firstRun.steps.count, 5)
        XCTAssertEqual(OnboardingEntry.addBank.first, .account)
        XCTAssertEqual(OnboardingProgress(entry: .addBank).position.count, 4)
    }

    func testBackAndNextWalkTheStepsAndStopOnceConnected() {
        var p = OnboardingProgress(entry: .firstRun)
        XCTAssertNil(p.previous, "back from the first step leaves the flow")
        XCTAssertEqual(p.next, .account)
        p.step = .paste
        XCTAssertEqual(p.previous, .token)
        p.step = .connected
        XCTAssertNil(p.previous, "the token is spent; no going back")
        XCTAssertNil(p.next)
        XCTAssertNil(OnboardingProgress(entry: .addBank).previous)
    }

    func testProgressSurvivesARelaunchButNeverTheToken() throws {
        OnboardingProgress(entry: .firstRun, step: .token).save(to: defaults)
        XCTAssertEqual(OnboardingProgress.load(.firstRun, from: defaults)?.step, .token)
        XCTAssertNil(OnboardingProgress.load(.addBank, from: defaults), "each entry keeps its own place")
        let raw = try XCTUnwrap(defaults.data(forKey: OnboardingProgress.key(.firstRun)))
        XCTAssertEqual(Set((try JSONSerialization.jsonObject(with: raw) as? [String: Any])?.keys ?? [:].keys),
                       ["entry", "step"], "only the place, nothing secret")
        OnboardingProgress.clear(.firstRun, from: defaults)
        XCTAssertNil(OnboardingProgress.load(.firstRun, from: defaults))
    }

    func testConnectedWithoutAConnectionResumesAtPaste() {
        OnboardingProgress(entry: .firstRun, step: .connected).save(to: defaults)
        XCTAssertEqual(OnboardingProgress.load(.firstRun, from: defaults)?.step, .paste)
    }

    func testTheShellIsHeldOnceTheFlowIsUnderWay() {
        XCTAssertFalse(OnboardingProgress(entry: .firstRun).holdsShell)
        XCTAssertTrue(OnboardingProgress(entry: .firstRun, step: .paste).holdsShell)
        XCTAssertTrue(OnboardingProgress(entry: .firstRun, step: .connected, connectionId: "x").holdsShell)
    }

    func testTokenCheckCatchesObviousMistakesBeforeTheNetwork() {
        let good = Data("https://bridge.simplefin.org/simplefin/claim/DEMO123".utf8).base64EncodedString()
        XCTAssertEqual(TokenCheck.evaluate("  \n"), .empty)
        XCTAssertEqual(TokenCheck.evaluate(good), .looksValid)
        XCTAssertEqual(TokenCheck.evaluate("  \(good)\n"), .looksValid)
        guard case .invalid = TokenCheck.evaluate("hello there, not a token!") else { return XCTFail() }
        guard case .invalid(let why) = TokenCheck.evaluate("https://user:pass@bridge.simplefin.org/simplefin") else { return XCTFail() }
        XCTAssertTrue(why.contains("access URL"))
    }

    func testRecoveryAdviceForUsedTokensAndPayment() {
        XCTAssertTrue(ConnectRecovery.advice(for: .setupTokenAlreadyUsed)?.contains("new token") ?? false)
        XCTAssertTrue(ConnectRecovery.advice(for: .paymentRequired)?.contains("payment") ?? false)
        XCTAssertTrue(ConnectRecovery.needsNewToken(.setupTokenAlreadyUsed))
        XCTAssertFalse(ConnectRecovery.needsNewToken(.transport("offline")))
        XCTAssertNil(ConnectRecovery.advice(for: nil))
    }

    func testHistoryLineCountsAndDates() {
        var inv = ConnectionInventory.empty
        XCTAssertTrue(ConnectedCopy.history(inv, now: now).hasPrefix("No accounts"))
        inv.accounts = [.init(id: "a", name: "A", type: "depository", subtype: nil, balance: 1, isoCurrencyCode: "USD", excluded: false)]
        XCTAssertTrue(ConnectedCopy.history(inv, now: now).hasPrefix("No transactions"))
        inv.transactionCount = 412
        inv.earliestDate = "2026-09-12"
        XCTAssertEqual(ConnectedCopy.history(inv, now: now), "412 transactions, back to Sep 12 (90 days)")
    }
}

// ── Activity: day labels and purchases ───────────────────────────────

final class ActivityDayTests: XCTestCase {
    private let day = 86_400
    private var today: Int { Int(CompanionModel.utc.startOfDay(for: now).timeIntervalSince1970) }

    func testFutureDatesAreNotToday() {
        XCTAssertEqual(CompanionModel.daysAgo(today + 3600, now: now), 0)
        XCTAssertEqual(CompanionModel.daysAgo(today - day, now: now), 1)
        XCTAssertEqual(CompanionModel.daysAgo(today + 2 * day, now: now), -2, "two days ahead, as the demo data was")
    }

    func testPendingAndFutureDatedPurchasesAreHeldApartFromOut() {
        let index = ["FOOD": Summary.Category(id: "FOOD", name: "Food", icon: nil, group: "spending"),
                     "PAY": Summary.Category(id: "PAY", name: "Pay", icon: nil, group: "income")]
        let tape: [Summary.Txn] = [
            .init(id: "a", ts: today, merchant: "A", cents: -1_000, category: "FOOD", pending: false),
            .init(id: "b", ts: today, merchant: "B", cents: -500, category: "FOOD", pending: true),
            .init(id: "c", ts: today + 2 * day, merchant: "C", cents: -250, category: "FOOD", pending: false),
            .init(id: "d", ts: today - day, merchant: "D", cents: 9_000, category: "PAY", pending: false),
        ]
        let p = CompanionModel.purchases(tape, index, now: now)
        XCTAssertEqual(p.counted.map(\.id), ["a"])
        XCTAssertEqual(p.countedCents, 1_000)
        XCTAssertEqual(p.held.map(\.id), ["b", "c"])
        XCTAssertEqual(p.heldCents, 750)
    }

    // MARK: - "Today" on the phone's own clock

    /// 06:55 UTC on Dec 11 is 10:55 PM on Dec 10 in Los Angeles.
    func testStandaloneDayMathFollowsThePhonesClock() throws {
        let la = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let dec10 = Int(try XCTUnwrap(CompanionModel.utc.date(from: DateComponents(year: 2026, month: 12, day: 10))).timeIntervalSince1970)
        let now = Date(timeIntervalSince1970: TimeInterval(dec10 + 86_400 + 6 * 3_600 + 55 * 60))

        let phone = CompanionModel.wallClock(now, mode: .standalone, zone: la)
        XCTAssertEqual(CompanionModel.daysAgo(dec10, now: phone), 0, "Dec 10 is today")
        XCTAssertEqual(CompanionModel.daysAgo(dec10 + 86_400, now: phone), -1, "Dec 11 is still ahead")
        XCTAssertEqual(CompanionModel.Month(now: phone).dayOfMonth, 10)
        XCTAssertEqual(LedgerDates.localDay(now, zone: la), "2026-12-10")
        XCTAssertEqual(LedgerDates.day(now), "2026-12-11")

        // Paired: the Mac's summary is UTC-judged, so the phone follows it.
        let paired = CompanionModel.wallClock(now, mode: .paired, zone: la)
        XCTAssertEqual(paired, now)
        XCTAssertEqual(CompanionModel.daysAgo(dec10, now: paired), 1)
    }
}
