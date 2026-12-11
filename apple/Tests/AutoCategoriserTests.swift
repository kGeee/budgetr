import CoreData
import XCTest

final class AutoCategoriserTests: XCTestCase {
    private let food = CategoryLearningTests.food

    // ── Local estimates ───────────────────────────────────────────────

    func testBundledEstimateIsAppliedAsSuggestionAndReachesSummary() throws {
        let h = LearningHarness(table: ["blue bottle": "FOOD_AND_DRINK"])
        try h.sync([("bb1", "SQ *BLUE BOTTLE #123 SF", 6.5), ("u1", "MYSTERY SHOP 9", 3)])

        // Written into the empty provider field, not the user override.
        XCTAssertEqual(try h.txn("bb1").category, "FOOD_AND_DRINK")
        XCTAssertNil(try h.userCategory("bb1"))
        XCTAssertEqual(try h.summaryCategory("bb1"), food)
        // Told apart from a bank's category, and from a user's.
        XCTAssertEqual(h.learning.estimate(for: "bb1")?.source, .bundled)
        XCTAssertEqual(h.learning.suggestedTransactionIds(), ["bb1"])
        XCTAssertNil(try h.txn("u1").category)

        // Confirming makes it the user's decision; it is no longer "Suggested".
        try h.editor.setCategory(transactionId: "bb1", categoryId: food)
        XCTAssertNil(h.learning.estimate(for: "bb1"))
        XCTAssertTrue(h.learning.suggestedTransactionIds().isEmpty)
        try h.learning.pruneEstimates()
        XCTAssertTrue(h.store.load().estimates.isEmpty)
    }

    func testNeverOverwritesProviderOrUserCategory() throws {
        let h = LearningHarness(table: ["blue bottle": "FOOD_AND_DRINK"])
        // A Plaid-like provider category is left alone.
        let ctx = h.persistence.container.viewContext
        try h.sync([("bb1", "BLUE BOTTLE", 5)])
        let t = try h.txn("bb1")
        t.category = "ENTERTAINMENT"
        try ctx.save()
        h.store.reset()
        try h.categoriser.categoriseLocally(newTransactionIds: [])
        ctx.refreshAllObjects()
        XCTAssertEqual(try h.txn("bb1").category, "ENTERTAINMENT")
        XCTAssertNil(h.learning.estimate(for: "bb1"))

        // A user category is left alone too (and the provider field stays empty).
        try h.sync([("bb2", "BLUE BOTTLE COFFEE", 5)], date: "2026-12-06")
        let t2 = try h.txn("bb2")
        t2.category = nil
        t2.userCategory = try XCTUnwrap(EditFetch.first(CDCategory.self, id: CategoryLearningTests.shopping, in: ctx))
        try ctx.save()
        try h.categoriser.categoriseLocally(newTransactionIds: [])
        ctx.refreshAllObjects()
        XCTAssertNil(try h.txn("bb2").category)
        XCTAssertEqual(try h.userCategory("bb2"), CategoryLearningTests.shopping)
    }

    func testConfidenceThresholdBothSides() throws {
        XCTAssertEqual(AutoCategoriser.minimumConfidence, 0.8)
        let below = AutoCategoriser.minimumConfidence - 0.01
        let at = AutoCategoriser.minimumConfidence
        let cache = InMemoryCategoryResultCache([
            "low shop": .init(categoryKey: "GENERAL_MERCHANDISE", confidence: below, storedAt: Date(timeIntervalSince1970: 1_796_900_000)),
            "sure shop": .init(categoryKey: "GENERAL_MERCHANDISE", confidence: at, storedAt: Date(timeIntervalSince1970: 1_796_900_000)),
        ])
        let persistence = PersistenceController(inMemory: true)
        let estimator = CategoryEstimator(table: BundledMerchantTable(entries: [:]), cache: cache, client: nil,
                                          defaults: UserDefaults(suiteName: "thr.\(UUID().uuidString)")!,
                                          now: { Date(timeIntervalSince1970: 1_796_904_000) })
        let store = InMemoryCategoryRuleStore()
        let auto = AutoCategoriser(container: persistence.container, store: store, estimator: estimator)
        let ledger = AutoCategorisingLedger(CategorySeedingLedger(LedgerSync(container: persistence.container),
                                                                  container: persistence.container),
                                            container: persistence.container, categoriser: auto)
        let asOf = Date(timeIntervalSince1970: 1_796_904_000)
        let account = BankAccount(id: "a", name: "A", type: "depository", currentBalance: 1, transactions: [
            BankTransaction(id: "low", accountId: "a", amount: 1, date: "2026-12-05", name: "LOW SHOP", pending: false),
            BankTransaction(id: "sure", accountId: "a", amount: 1, date: "2026-12-05", name: "SURE SHOP", pending: false),
        ])
        _ = try ledger.apply(BankSnapshot(provider: .simplefin, fetchedAt: asOf, windowStart: asOf.addingTimeInterval(-86_400 * 30),
                                          windowEnd: asOf, institutionName: "T", accounts: [account], messages: []),
                             connectionId: "c")
        let ctx = persistence.container.viewContext
        XCTAssertNil(try EditFetch.first(CDTransaction.self, id: "low", in: ctx)?.category)
        XCTAssertEqual(try EditFetch.first(CDTransaction.self, id: "sure", in: ctx)?.category, "GENERAL_MERCHANDISE")
        XCTAssertEqual(Set(store.load().estimates.keys), ["sure"])
    }

    func testIdempotent() throws {
        let h = LearningHarness(table: ["blue bottle": "FOOD_AND_DRINK"])
        try h.sync([("bb1", "BLUE BOTTLE", 5), ("u1", "MYSTERY", 1)])
        let state = h.store.load()
        let again = try h.categoriser.categoriseLocally(newTransactionIds: ["bb1", "u1"])
        XCTAssertEqual(again.estimated, 0)
        XCTAssertEqual(again.ruleApplied, 0)
        XCTAssertEqual(h.store.load(), state)
        XCTAssertFalse(h.persistence.container.viewContext.hasChanges)
        // A repeated sync with the same feed changes nothing either.
        let r = try h.sync([])
        XCTAssertEqual(r.added, 0)
        XCTAssertEqual(h.store.load(), state)
        XCTAssertEqual(try h.txn("bb1").category, "FOOD_AND_DRINK")
    }

    func testRuleBeatsEstimateOnNewTransactions() throws {
        let h = LearningHarness(table: ["blue bottle": "FOOD_AND_DRINK"])
        try h.store.update { s in
            s.rules.append(CategoryRule(payeeKey: "blue bottle", categoryId: CategoryLearningTests.entertainment,
                                        createdAt: Date(), source: .manual))
        }
        try h.sync([("bb1", "BLUE BOTTLE", 5)])
        XCTAssertEqual(try h.userCategory("bb1"), CategoryLearningTests.entertainment)
        XCTAssertNil(try h.txn("bb1").category, "no estimate on a rule-categorised transaction")
        XCTAssertNil(h.learning.estimate(for: "bb1"))
    }

    // ── Remote step ───────────────────────────────────────────────────

    func testOptInOffSendsNothing() async throws {
        let client = RecordingLookupClient { _ in .init(categoryKey: "FOOD_AND_DRINK", confidence: 0.99, source: "model") }
        let h = LearningHarness(client: client, optedIn: false)
        try h.sync([("u1", "MYSTERY CAFE", 4), ("u2", "OTHER PLACE", 2)])
        let outcome = try h.categoriser.categoriseLocally(newTransactionIds: [])
        XCTAssertTrue(outcome.remoteCandidates.isEmpty)
        let changed = await h.categoriser.categoriseRemotely([PayeeQuery(name: "MYSTERY CAFE")])
        XCTAssertEqual(changed, 0)
        try await Task.sleep(nanoseconds: 50_000_000)   // any detached task from sync
        XCTAssertEqual(client.calls.count, 0)
        XCTAssertNil(try h.txn("u1").category)
    }

    func testOptInOnLooksUpOffThreadAndAppliesConfidentAnswers() async throws {
        let client = RecordingLookupClient { payee in
            switch payee {
            case "mystery cafe": return .init(categoryKey: "FOOD_AND_DRINK", confidence: 0.9, source: "model")
            case "vague place": return .init(categoryKey: "TRAVEL", confidence: 0.5, source: "model")
            default: return nil
            }
        }
        let h = LearningHarness(client: client, optedIn: true)
        let changedFlag = expectation(description: "background change")
        h.categoriser.onBackgroundChange = { changedFlag.fulfill() }

        try h.sync([("u1", "MYSTERY CAFE", 4), ("u2", "VAGUE PLACE", 2),
                    ("p1", "VENMO PAYMENT JANE DOE", 20), ("p2", "Zelle payment to JOHN SMITH Conf# abc123", 9)])
        await fulfillment(of: [changedFlag], timeout: 5)
        h.ctx.refreshAllObjects()

        XCTAssertEqual(try h.txn("u1").category, "FOOD_AND_DRINK")
        XCTAssertEqual(h.learning.estimate(for: "u1")?.source, .remote)
        XCTAssertNil(try h.txn("u2").category, "below the threshold")
        // Only merchant keys were sent; never person-to-person payees.
        let sent = client.sentPayees
        XCTAssertEqual(Set(sent), ["mystery cafe", "vague place"])
        XCTAssertFalse(sent.contains { $0.contains("venmo") || $0.contains("zelle") || $0.contains("jane") || $0.contains("john") })
    }

    func testRemoteBatchesBySize() async throws {
        let client = RecordingLookupClient { _ in nil }
        let h = LearningHarness(client: client, optedIn: true)
        let letters = Array("abcdefghijklmnopqrstuvwxyz")
        var names: [String] = []
        for i in 0..<(AutoCategoriser.remoteBatchSize + 5) {
            names.append("SHOP X" + String(letters[i % 26]) + String(letters[i / 26]))
        }
        let queries = names.map { PayeeQuery(name: $0) }
        let keys: [String] = queries.compactMap { (q: PayeeQuery) -> String? in q.key }
        XCTAssertEqual(Set(keys).count, names.count)
        _ = await h.categoriser.categoriseRemotely(queries)
        XCTAssertEqual(client.calls.map(\.count), [AutoCategoriser.remoteBatchSize, 5])
    }

    func testFailedOrUnknownRemoteNeverFailsSync() async throws {
        let client = RecordingLookupClient { _ in nil }
        let h = LearningHarness(client: client, optedIn: true)
        let r = try h.sync([("u1", "MYSTERY CAFE", 4)])
        XCTAssertEqual(r.added, 1)
        XCTAssertNil(try h.txn("u1").category)
    }
}

extension InMemoryCategoryRuleStore {
    func reset() { try? save(.init()) }
}
