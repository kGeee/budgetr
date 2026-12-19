import CoreData
import XCTest

/// The seams between the standalone wave-A phases (edits, recurring, Plaid,
/// category seeding), each exercised through the real pieces over an
/// in-memory store. Only the network and the Keychain are faked.
@MainActor
final class StandaloneWaveATests: XCTestCase {
    private var persistence: PersistenceController!
    private var defaults: UserDefaults!
    private var suiteName: String!
    private var ctx: NSManagedObjectContext { persistence.container.viewContext }

    override func setUp() {
        super.setUp()
        persistence = PersistenceController(inMemory: true)
        suiteName = "StandaloneWaveATests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        LedgerEditHooks.onCategorySet = nil
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    /// The app's ledger stack (BankRegistration.registerLive), minus the app.
    private func liveLedger(now: Date) -> LedgerSyncing {
        RecurringDetectingLedger(
            CategorySeedingLedger(LedgerSync(persistence: persistence), persistence: persistence),
            container: persistence.container, now: { now })
    }

    /// The app's summary provider (BudgetrApp + StandaloneEditing.registerLive).
    private func liveProvider(_ store: SharedLedgerStoring) -> SummaryProviding {
        StandaloneSummaryProvider(
            base: SummaryBuilder(persistence: persistence, countUncategorized: true).includingRecaps(),
            context: ctx, store: store)
    }

    private func count(_ entity: String) throws -> Int {
        try ctx.count(for: NSFetchRequest<NSFetchRequestResult>(entityName: entity))
    }

    // ── 1. SimpleFIN → sync → edit → summary ─────────────────────────

    func testSimpleFINSyncThenCategoryAndBudgetEditsReachTheSummary() async throws {
        let clock = TestClock(SFTest.now)
        let body = String(decoding: try Fixtures.data("simplefin-accounts.json"), as: UTF8.self)
        let source = SimpleFINSource(
            connectionId: "sfin_wave", accessURL: SFTest.access, transport: FakeSimpleFINTransport([.http(200, body), .http(200, body)]),
            throttle: SimpleFINFetchThrottle(defaults: defaults), clock: { clock.now })
        try CoreDataConnectionStore(persistence: persistence)
            .upsertConnection(id: "sfin_wave", provider: .simplefin, displayName: "SimpleFIN", at: clock.now)
        _ = try liveLedger(now: clock.now).apply(try await source.fetch(since: nil, force: true), connectionId: "sfin_wave")

        XCTAssertEqual(try count("CDCategory"), DefaultCategories.seed.count + 1, "the first sync seeds the defaults")

        var fired: [(String, String?)] = []
        LedgerEditHooks.onCategorySet = { fired.append(($0, $1)) }
        let editor = CoreDataLedgerEditor(context: ctx)
        let food = DefaultCategories.slug("FOOD_AND_DRINK")
        try editor.setCategory(transactionId: "sfin:ACT-CHK:t1", categoryId: food)
        try editor.setCategory(transactionId: "sfin:ACT-CHK:t1", categoryId: food) // no change, no second call
        try editor.setBudget(categoryId: food, amount: 100, fixed: nil)

        let s = try liveProvider(InMemorySharedLedgerStore()).buildSummary(asOf: clock.now)
        XCTAssertEqual(fired.count, 1)
        XCTAssertEqual(fired.first?.0, "sfin:ACT-CHK:t1")
        XCTAssertEqual(fired.first?.1, food)
        let budget = try XCTUnwrap(s.budgets.first { $0.category == food })
        XCTAssertEqual(budget.spentCents, 4_210, "the $42.10 grocery charge")
        XCTAssertEqual(budget.limitCents, 10_000)
        XCTAssertEqual(s.recent.first { $0.id == "sfin:ACT-CHK:t1" }?.category, food)
        XCTAssertNotNil(s.recaps, "the live provider keeps recaps on")
    }

    // ── 2. Monthly charge → recurring stream via the wrapped ledger ──

    func testThreeMonthsOfAMonthlyChargeAreDetectedAfterSync() throws {
        let now = Date(timeIntervalSince1970: 1_795_014_000) // 2026-11-18
        let account = "sfin:ACT-STREAM"
        let txns = ["2026-08-14", "2026-09-14", "2026-10-14", "2026-11-14"].map {
            BankTransaction(id: "\(account):\($0)", accountId: account, amount: 15.49, isoCurrencyCode: "USD",
                            date: $0, name: "NETFLIX.COM", merchantName: nil, pending: false)
        }
        let snapshot = BankSnapshot(
            provider: .simplefin, fetchedAt: now, windowStart: now.addingTimeInterval(-120 * 86_400), windowEnd: now,
            institutionName: "Card Co",
            accounts: [BankAccount(id: account, name: "Card", institutionName: "Card Co", type: "credit", subtype: nil,
                                   currentBalance: 15.49, availableBalance: nil, isoCurrencyCode: "USD",
                                   balanceDate: now, transactions: txns)],
            messages: [])
        try CoreDataConnectionStore(persistence: persistence)
            .upsertConnection(id: "sfin_stream", provider: .simplefin, displayName: "SimpleFIN", at: now)
        XCTAssertEqual(try count("CDRecurringStream"), 0)

        _ = try liveLedger(now: now).apply(snapshot, connectionId: "sfin_stream")

        ctx.refreshAllObjects()
        let streams = try ctx.fetch(NSFetchRequest<CDRecurringStream>(entityName: "CDRecurringStream"))
        XCTAssertEqual(streams.count, 1)
        XCTAssertEqual(streams.first?.id, "det:\(account):outflow:netflix com")
    }

    // ── 3. Split op applied on device → people / shared / applied ids ─

    func testASplitAppliedInStandaloneReachesTheSummaryAlongsideRecaps() throws {
        let ledger = try EditTestLedger()
        let store = InMemorySharedLedgerStore()
        try ledger.txn("txn-dinner", 60, name: "IPPUDO", category: "cat_dining")
        let applier = StandaloneOpApplier(context: ledger.ctx, store: store)
        let ops: [CompanionOp] = [
            .addPerson(.init(id: "op-add", ts: 1_796_904_000, personId: "p-eesh", name: "Eesh", handle: nil, color: nil)),
            .splitBill(.init(id: "op-split", ts: 1_796_904_000, txnId: "txn-dinner",
                             shares: [.init(personId: "p-eesh", cents: 3_000)], note: nil, basisCents: nil, itemsJson: nil)),
        ]
        let result = try applier.apply(ops)
        XCTAssertEqual(Set(result.applied), ["op-add", "op-split"])

        let provider = StandaloneSummaryProvider(
            base: SummaryBuilder(context: ledger.ctx, countUncategorized: true).includingRecaps(),
            context: ledger.ctx, store: store)
        let s = try provider.buildSummary(asOf: ledger.asOf)
        XCTAssertTrue(s.appliedOpIds.contains("op-split"))
        XCTAssertEqual(s.people?.map(\.id), ["p-eesh"])
        XCTAssertEqual(s.people?.first?.cents, 3_000, "Eesh owes $30")
        XCTAssertEqual(s.shared?.map(\.txnId), ["txn-dinner"])
        XCTAssertEqual(s.shared?.first?.cents, 6_000)
        XCTAssertNotNil(s.recaps, "wrapping the builder keeps its recaps")
    }

    // ── 4. Plaid-categorised transaction into an empty store ─────────

    func testPlaidCategoryResolvesAfterFirstConnectIntoAnEmptyStore() async throws {
        typealias S = PlaidSamples
        let clock = TestClock(S.now)
        let t = FakePlaidTransport([
            "/item/public_token/exchange": [.http(200, #"{"access_token":"\#(S.accessToken)","item_id":"\#(S.itemId)"}"#)],
            "/accounts/get": [.http(200, S.accounts)],
            "/transactions/sync": [.http(200, S.sync(added: [
                S.txn("lunch", amount: 18.4, date: "2025-12-02", name: "SWEETGREEN", category: "FOOD_AND_DRINK"),
                S.txn("bus", amount: 2.75, date: "2025-12-03", name: "MTA", category: "TRANSPORTATION", detailed: "TRANSPORTATION_PUBLIC_TRANSIT"),
            ], next: "c1"))],
        ])
        let connector = PlaidConnector(transport: t, credentials: InMemoryPlaidCredentialStore(keys: S.keys()),
                                       defaults: defaults, clock: { clock.now }, background: { _ in })
        let coordinator = BankRefreshCoordinator(
            connectors: [connector], ledger: liveLedger(now: clock.now),
            store: CoreDataConnectionStore(persistence: persistence), now: { clock.now })
        XCTAssertEqual(try count("CDCategory"), 0)

        let outcome = try await coordinator.connect(setupToken: S.publicToken, provider: .plaid)
        XCTAssertNil(outcome.firstSyncMessage)
        XCTAssertEqual(try count("CDCategory"), DefaultCategories.seed.count + 1)

        // Budgets read the resolved category, so they show where each charge landed.
        let food = DefaultCategories.slug("FOOD_AND_DRINK"), transit = DefaultCategories.slug("TRANSPORTATION")
        let editor = CoreDataLedgerEditor(context: ctx)
        try editor.setBudget(categoryId: food, amount: 200, fixed: nil)
        try editor.setBudget(categoryId: transit, amount: 50, fixed: nil)
        let s = try liveProvider(InMemorySharedLedgerStore()).buildSummary(asOf: clock.now)

        let recent = Dictionary(uniqueKeysWithValues: s.recent.map { ($0.id, $0) })
        XCTAssertEqual(recent["plaid:lunch"]?.category, food)
        XCTAssertEqual(recent["plaid:bus"]?.category, transit)
        let spent = Dictionary(uniqueKeysWithValues: s.budgets.map { ($0.category, $0.spentCents) })
        XCTAssertEqual(spent, [food: 1_840, transit: 275])
        XCTAssertEqual(s.categories?.first { $0.id == food }?.group, "spending")

        // A second sync never re-seeds or duplicates.
        XCTAssertEqual(try DefaultCategorySeeding.seedIfEmpty(in: persistence.container), 0)
        XCTAssertEqual(try count("CDCategory"), DefaultCategories.seed.count + 1)
    }
}
