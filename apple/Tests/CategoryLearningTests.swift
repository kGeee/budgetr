import CoreData
import XCTest

/// A scripted `CategoryLookupClient` that records every call.
final class RecordingLookupClient: CategoryLookupClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [[String]] = []
    private let answer: @Sendable (String) -> RemoteCategoryResult?

    init(answer: @escaping @Sendable (String) -> RemoteCategoryResult? = { _ in nil }) { self.answer = answer }

    var calls: [[String]] { lock.lock(); defer { lock.unlock() }; return _calls }
    var sentPayees: [String] { calls.flatMap { $0 } }

    func categorize(_ payees: [String]) async -> [String: RemoteCategoryResult] {
        lock.lock(); _calls.append(payees); lock.unlock()
        var out: [String: RemoteCategoryResult] = [:]
        for p in payees { if let a = answer(p) { out[p] = a } }
        return out
    }
}

/// A standalone ledger driven through the real sync stack:
/// AutoCategorisingLedger(CategorySeedingLedger(LedgerSync)) over an in-memory
/// store, with an empty bundled table unless one is given.
final class LearningHarness {
    let persistence = PersistenceController(inMemory: true)
    var ctx: NSManagedObjectContext { persistence.container.viewContext }
    let store = InMemoryCategoryRuleStore()
    let defaults: UserDefaults
    private let suite: String
    let client: RecordingLookupClient?
    let table: BundledMerchantTable
    let categoriser: AutoCategoriser
    let ledger: AutoCategorisingLedger
    let learning: CategoryLearning
    let editor: CoreDataLedgerEditor
    /// 2026-12-10T12:00:00Z.
    let asOf = Date(timeIntervalSince1970: 1_796_904_000)
    private var accountTxns: [BankTransaction] = []

    init(table: [String: String] = [:], client: RecordingLookupClient? = nil, optedIn: Bool = false) {
        suite = "LearningHarness.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        CategoryEstimator.setRemoteLookupOptedIn(optedIn, defaults: defaults)
        self.client = client
        self.table = BundledMerchantTable(entries: table)
        let estimator = CategoryEstimator(table: self.table, cache: InMemoryCategoryResultCache(),
                                          client: client, defaults: defaults, now: { Date(timeIntervalSince1970: 1_796_904_000) })
        categoriser = AutoCategoriser(container: persistence.container, store: store, estimator: estimator)
        ledger = AutoCategorisingLedger(CategorySeedingLedger(LedgerSync(container: persistence.container),
                                                              container: persistence.container),
                                        container: persistence.container, categoriser: categoriser)
        learning = CategoryLearning(context: persistence.container.viewContext, store: store, table: self.table,
                                    now: { Date(timeIntervalSince1970: 1_796_904_000) })
        editor = CoreDataLedgerEditor(context: persistence.container.viewContext)
    }

    deinit { defaults.removePersistentDomain(forName: suite) }

    /// Adds transactions to the account's feed and syncs the whole feed (as a
    /// real provider re-sends its window).
    @discardableResult
    func sync(_ txns: [(id: String, name: String, amount: Double)], date: String = "2026-12-05") throws -> LedgerSyncResult {
        accountTxns += txns.map {
            BankTransaction(id: $0.id, accountId: "acc-chk", amount: $0.amount, date: date, name: $0.name, merchantName: nil, pending: false)
        }
        let account = BankAccount(id: "acc-chk", name: "Checking", type: "depository", currentBalance: 1000,
                                  transactions: accountTxns)
        let snap = BankSnapshot(provider: .simplefin, fetchedAt: asOf,
                                windowStart: asOf.addingTimeInterval(-60 * 86_400), windowEnd: asOf,
                                institutionName: "Test Bank", accounts: [account], messages: [])
        let result = try ledger.apply(snap, connectionId: "sfin_test")
        ctx.refreshAllObjects()
        return result
    }

    func txn(_ id: String) throws -> CDTransaction {
        try XCTUnwrap(EditFetch.first(CDTransaction.self, id: id, in: ctx), id)
    }

    func userCategory(_ id: String) throws -> String? { try txn(id).userCategory?.id }

    func summary() throws -> Summary { try SummaryBuilder(context: ctx).buildSummary(asOf: asOf) }

    func summaryCategory(_ id: String) throws -> String? {
        try summary().tape.first { $0.id == id }?.category
    }
}

final class CategoryLearningTests: XCTestCase {
    static let food = "cat_food_and_drink"
    static let shopping = "cat_general_merchandise"
    static let entertainment = "cat_entertainment"

    private let blueBottles: [(id: String, name: String, amount: Double)] = [
        ("bb1", "SQ *BLUE BOTTLE #123 SF", 6.50),
        ("bb2", "BLUE BOTTLE 0042 OAKLAND CA", 5.25),
        ("bb3", "SQ *BLUE BOTTLE COFFEE", 7.00),
        ("bb4", "Blue Bottle Coffee San Francisco", 4.75),
        ("bb5", "TST* BLUE BOTTLE 88", 6.00),
    ]

    // ── The full story ────────────────────────────────────────────────

    func testFullStoryLearnBackfillAutoApplyAndUserWins() throws {
        let h = LearningHarness()
        try h.sync(blueBottles + [("other", "HARDWARE STORE 12", 40)])
        try h.editor.setBudget(categoryId: Self.food, amount: 100, fixed: nil)

        // Nothing is known: all uncategorised.
        for t in blueBottles { XCTAssertNil(try h.userCategory(t.id)); XCTAssertNil(try h.txn(t.id).category) }
        XCTAssertEqual(try h.summaryCategory("bb1"), "uncategorized")

        // The user puts one in Food & Drink.
        try h.editor.setCategory(transactionId: "bb1", categoryId: Self.food)
        let s = try XCTUnwrap(h.learning.suggestion(afterSetting: Self.food, on: "bb1"))
        XCTAssertEqual(s.payeeKey, "blue bottle")
        XCTAssertEqual(s.displayName, "Blue Bottle")
        XCTAssertEqual(s.otherCount, 4)
        XCTAssertEqual(s.matchingIds, ["bb2", "bb3", "bb4", "bb5"])
        XCTAssertEqual(s.userDecidedCount, 0)
        XCTAssertNil(s.existingRule)
        XCTAssertTrue(s.shouldPrompt)

        // "Yes, and future ones".
        XCTAssertEqual(try h.learning.apply(s, choice: .ruleAndExisting), 4)
        XCTAssertEqual(h.learning.rules().map(\.payeeKey), ["blue bottle"])
        for t in blueBottles { XCTAssertEqual(try h.userCategory(t.id), Self.food, t.id) }
        XCTAssertNil(try h.userCategory("other"))

        // The Summary sees it: the spend lands in Food & Drink.
        let summary = try h.summary()
        for t in blueBottles { XCTAssertEqual(summary.tape.first { $0.id == t.id }?.category, Self.food) }
        let budget = try XCTUnwrap(summary.budgets.first { $0.category == Self.food })
        XCTAssertEqual(budget.spentCents, 2950)

        // A new sync brings a sixth variant: categorised automatically.
        let r = try h.sync([("bb6", "SQ *BLUE BOTTLE #77 NYC", 3.00)], date: "2026-12-08")
        XCTAssertEqual(r.added, 1)
        XCTAssertEqual(try h.userCategory("bb6"), Self.food)
        XCTAssertEqual(try h.summaryCategory("bb6"), Self.food)

        // The user moves that one elsewhere; the next sync leaves it there.
        try h.editor.setCategory(transactionId: "bb6", categoryId: Self.entertainment)
        try h.sync([("x1", "SOMETHING ELSE", 1)], date: "2026-12-09")
        XCTAssertEqual(try h.userCategory("bb6"), Self.entertainment)
        try h.sync([], date: "2026-12-09")
        XCTAssertEqual(try h.userCategory("bb6"), Self.entertainment)
        XCTAssertEqual(try h.summaryCategory("bb6"), Self.entertainment)
    }

    func testOnlyFutureOnesWritesRuleButLeavesExisting() throws {
        let h = LearningHarness()
        try h.sync(blueBottles)
        try h.editor.setCategory(transactionId: "bb1", categoryId: Self.food)
        let s = try XCTUnwrap(h.learning.suggestion(afterSetting: Self.food, on: "bb1"))
        XCTAssertEqual(try h.learning.apply(s, choice: .ruleOnly), 0)
        XCTAssertEqual(h.learning.rules().count, 1)
        for id in ["bb2", "bb3", "bb4", "bb5"] { XCTAssertNil(try h.userCategory(id)) }

        // Existing ones stay alone on the next sync; a new one is categorised.
        try h.sync([("bb6", "BLUE BOTTLE COFFEE #9", 3)], date: "2026-12-08")
        for id in ["bb2", "bb3", "bb4", "bb5"] { XCTAssertNil(try h.userCategory(id)) }
        XCTAssertEqual(try h.userCategory("bb6"), Self.food)
    }

    func testJustThisOneWritesNoRule() throws {
        let h = LearningHarness()
        try h.sync(blueBottles)
        try h.editor.setCategory(transactionId: "bb1", categoryId: Self.food)
        let s = try XCTUnwrap(h.learning.suggestion(afterSetting: Self.food, on: "bb1"))
        XCTAssertEqual(try h.learning.apply(s, choice: .justThisOne), 0)
        XCTAssertTrue(h.learning.rules().isEmpty)
        XCTAssertTrue(h.store.load().rules.isEmpty)
        try h.sync([("bb6", "BLUE BOTTLE COFFEE #9", 3)], date: "2026-12-08")
        XCTAssertNil(try h.userCategory("bb6"))
        for id in ["bb2", "bb3", "bb4", "bb5"] { XCTAssertNil(try h.userCategory(id)) }
    }

    func testUserDecidedOnesAreCountedSeparatelyAndOnlyIncludedOnRequest() throws {
        let h = LearningHarness()
        try h.sync(blueBottles)
        try h.editor.setCategory(transactionId: "bb2", categoryId: Self.shopping)
        try h.editor.setCategory(transactionId: "bb3", categoryId: Self.food)   // already agrees
        try h.editor.setCategory(transactionId: "bb1", categoryId: Self.food)
        let s = try XCTUnwrap(h.learning.suggestion(afterSetting: Self.food, on: "bb1"))
        XCTAssertEqual(s.matchingIds, ["bb4", "bb5"])
        XCTAssertEqual(s.userDecidedIds, ["bb2"])

        XCTAssertEqual(try h.learning.apply(s, choice: .ruleAndExisting), 2)
        XCTAssertEqual(try h.userCategory("bb2"), Self.shopping, "the user's own choice is left alone")

        // Opting in includes it.
        let again = try XCTUnwrap(h.learning.suggestion(afterSetting: Self.food, on: "bb1"))
        XCTAssertEqual(try h.learning.apply(again, choice: .ruleAndExisting, includeUserDecided: true), 1)
        XCTAssertEqual(try h.userCategory("bb2"), Self.food)
    }

    func testNoPromptWhenNothingToTagAndRuleAlreadySaysSo() throws {
        let h = LearningHarness()
        try h.sync(blueBottles)
        try h.editor.setCategory(transactionId: "bb1", categoryId: Self.food)
        let first = try XCTUnwrap(h.learning.suggestion(afterSetting: Self.food, on: "bb1"))
        try h.learning.apply(first, choice: .ruleAndExisting)

        try h.sync([("bb6", "BLUE BOTTLE COFFEE #9", 3)], date: "2026-12-08")
        try h.editor.setCategory(transactionId: "bb6", categoryId: Self.entertainment)
        try h.editor.setCategory(transactionId: "bb6", categoryId: Self.food)
        let s = try XCTUnwrap(h.learning.suggestion(afterSetting: Self.food, on: "bb6"))
        XCTAssertEqual(s.otherCount, 0)
        XCTAssertEqual(s.existingRule?.categoryId, Self.food)
        XCTAssertFalse(s.shouldPrompt)

        // A different category with the same rule key does prompt (to change it).
        let other = try XCTUnwrap(h.learning.suggestion(afterSetting: Self.shopping, on: "bb6"))
        XCTAssertTrue(other.shouldPrompt)
        // No other matches and no rule yet: still prompts (for future ones).
        try h.sync([("solo", "UNIQUE BAKERY", 3)], date: "2026-12-08")
        let solo = try XCTUnwrap(h.learning.suggestion(afterSetting: Self.food, on: "solo"))
        XCTAssertEqual(solo.otherCount, 0)
        XCTAssertTrue(solo.shouldPrompt)
    }

    // ── Rule management ───────────────────────────────────────────────

    func testRuleEditAndDelete() throws {
        let h = LearningHarness()
        try h.sync(blueBottles)
        try h.editor.setCategory(transactionId: "bb1", categoryId: Self.food)
        try h.learning.apply(XCTUnwrap(h.learning.suggestion(afterSetting: Self.food, on: "bb1")), choice: .ruleAndExisting)

        // Edit: future transactions follow the new category, past ones keep theirs.
        try h.learning.changeRule(payeeKey: "blue bottle", to: Self.shopping)
        XCTAssertEqual(h.learning.rules().first?.categoryId, Self.shopping)
        XCTAssertEqual(h.learning.rules().first?.source, .manual)
        XCTAssertEqual(try h.userCategory("bb2"), Self.food)
        try h.sync([("bb6", "BLUE BOTTLE COFFEE #9", 3)], date: "2026-12-08")
        XCTAssertEqual(try h.userCategory("bb6"), Self.shopping)

        // Delete: nothing is un-categorised, and new ones are no longer tagged.
        try h.learning.deleteRule(payeeKey: "blue bottle")
        XCTAssertTrue(h.learning.rules().isEmpty)
        for t in blueBottles { XCTAssertEqual(try h.userCategory(t.id), Self.food) }
        XCTAssertEqual(try h.userCategory("bb6"), Self.shopping)
        try h.sync([("bb7", "BLUE BOTTLE COFFEE #10", 3)], date: "2026-12-09")
        XCTAssertNil(try h.userCategory("bb7"))
    }

    func testApplyReplacesRuleUnderSameKey() throws {
        let h = LearningHarness()
        try h.sync(blueBottles)
        try h.editor.setCategory(transactionId: "bb1", categoryId: Self.food)
        try h.learning.apply(XCTUnwrap(h.learning.suggestion(afterSetting: Self.food, on: "bb1")), choice: .ruleOnly)
        try h.editor.setCategory(transactionId: "bb1", categoryId: Self.shopping)
        try h.learning.apply(XCTUnwrap(h.learning.suggestion(afterSetting: Self.shopping, on: "bb1")), choice: .ruleOnly)
        XCTAssertEqual(h.learning.rules().map(\.categoryId), [Self.shopping])
    }

    func testRuleForUserMadeCategoryAppliesById() throws {
        let h = LearningHarness()
        try h.sync(blueBottles)
        let coffee = try XCTUnwrap(h.editor.createCategory(name: "Coffee", group: "spending"))
        try h.editor.setCategory(transactionId: "bb1", categoryId: coffee)
        try h.learning.apply(XCTUnwrap(h.learning.suggestion(afterSetting: coffee, on: "bb1")), choice: .ruleOnly)
        try h.sync([("bb6", "BLUE BOTTLE COFFEE #9", 3)], date: "2026-12-08")
        XCTAssertEqual(try h.userCategory("bb6"), coffee)
        XCTAssertEqual(try h.summaryCategory("bb6"), coffee)
    }

    // ── Person-to-person safety ───────────────────────────────────────

    func testPersonToPersonRuleNeedsAName() {
        // Specific: a name survives the rail words.
        XCTAssertEqual(CategoryRuleKey.make(name: "Zelle payment to JOHN SMITH Conf# abc123", merchantName: nil),
                       PayeeNormalizer.key(name: "Zelle payment to JOHN SMITH Conf# abc123"))
        XCTAssertNotNil(CategoryRuleKey.make(name: "Zelle payment to JOHN SMITH Conf# abc123", merchantName: nil))
        XCTAssertNotNil(CategoryRuleKey.make(name: "VENMO PAYMENT JANE DOE", merchantName: nil))
        // Blanket: nothing but the rail.
        XCTAssertNil(CategoryRuleKey.make(name: "VENMO", merchantName: nil))
        XCTAssertNil(CategoryRuleKey.make(name: "VENMO PAYMENT 1029384756", merchantName: nil))
        XCTAssertNil(CategoryRuleKey.make(name: "VENMO CASHOUT", merchantName: nil))
        XCTAssertNil(CategoryRuleKey.make(name: "ZELLE TRANSFER", merchantName: nil))
        XCTAssertNil(CategoryRuleKey.make(name: "Cash App", merchantName: nil))
        XCTAssertFalse(CategoryRuleKey.isSpecificPersonToPerson("venmo"))
        XCTAssertFalse(CategoryRuleKey.isSpecificPersonToPerson("zelle to"))
        XCTAssertTrue(CategoryRuleKey.isSpecificPersonToPerson("venmo jane doe"))
    }

    func testPersonToPersonRuleOnlyCoversThatPerson() throws {
        let h = LearningHarness()
        try h.sync([("v1", "VENMO PAYMENT JANE DOE", 20), ("v2", "VENMO PAYMENT JANE DOE", 15),
                    ("v3", "VENMO PAYMENT BOB ROSS", 30), ("v4", "VENMO", 5)])
        try h.editor.setCategory(transactionId: "v1", categoryId: Self.food)
        let s = try XCTUnwrap(h.learning.suggestion(afterSetting: Self.food, on: "v1"))
        XCTAssertTrue(CategoryRuleKey.isSpecificPersonToPerson(s.payeeKey))
        XCTAssertEqual(s.matchingIds, ["v2"])
        try h.learning.apply(s, choice: .ruleAndExisting)
        XCTAssertEqual(try h.userCategory("v2"), Self.food)
        XCTAssertNil(try h.userCategory("v3"))
        XCTAssertNil(try h.userCategory("v4"))

        // A blanket Venmo can't make a rule at all.
        try h.editor.setCategory(transactionId: "v4", categoryId: Self.shopping)
        XCTAssertNil(try h.learning.suggestion(afterSetting: Self.shopping, on: "v4"))
        XCTAssertEqual(h.learning.rules().count, 1)
    }

    func testMerchantRuleNeverReachesPersonToPersonPayee() {
        let rule = CategoryRule(payeeKey: "apple", categoryId: Self.shopping, createdAt: Date(), source: .manual)
        let m = UserRuleMatcher(rules: [rule], categoryKeys: [Self.shopping: "GENERAL_MERCHANDISE"])
        let p2p = PayeeQuery(name: "Apple Cash sent to Sam Lee")
        XCTAssertTrue(p2p.isPersonToPerson)
        XCTAssertNil(m.rule(for: p2p))
        XCTAssertNil(m.categoryKey(for: p2p, key: p2p.key))
        let store = PayeeQuery(name: "APPLE STORE #R123")
        XCTAssertEqual(m.categoryKey(for: store, key: store.key), "GENERAL_MERCHANDISE")
    }

    // ── Matching ──────────────────────────────────────────────────────

    func testMatcherPrefersLongestRuleAndMatchesOnTokenBoundaries() {
        let rules = [
            CategoryRule(payeeKey: "blue", categoryId: "a", createdAt: Date(), source: .manual),
            CategoryRule(payeeKey: "blue bottle", categoryId: "b", createdAt: Date(), source: .manual),
        ]
        let m = UserRuleMatcher(rules: rules)
        XCTAssertEqual(m.rule(forKey: "blue bottle coffee")?.categoryId, "b")
        XCTAssertEqual(m.rule(forKey: "blue apron")?.categoryId, "a")
        XCTAssertNil(m.rule(forKey: "bluebird"))
        XCTAssertNil(m.rule(forKey: nil))
    }

    func testRuleKeyUsesKnownMerchantName() {
        let table = BundledMerchantTable(entries: ["blue bottle": "FOOD_AND_DRINK"])
        XCTAssertEqual(CategoryRuleKey.make(name: "Blue Bottle Coffee Oakland", merchantName: nil, table: table), "blue bottle")
        XCTAssertEqual(CategoryRuleKey.make(name: "Blue Bottle Coffee Oakland", merchantName: nil,
                                            table: BundledMerchantTable(entries: [:])), "blue bottle coffee")
    }

    func testFileStoreRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = FileCategoryRuleStore(directory: dir)
        try a.update { s in
            s.rules.append(CategoryRule(payeeKey: "k", categoryId: "c", createdAt: Date(timeIntervalSince1970: 5), source: .learned))
            s.estimates["t"] = EstimatedCategory(categoryKey: "FOOD_AND_DRINK", confidence: 0.9, source: .bundled)
        }
        let b = FileCategoryRuleStore(directory: dir)
        XCTAssertEqual(b.load(), a.load())
        XCTAssertEqual(b.load().rules.first?.payeeKey, "k")
    }
}
