import CoreData
import XCTest

/// Splits, paybacks and people applied on a standalone iPhone, and the shared
/// blocks the on-device summary then carries. Cases mirror
/// web/lib/companion/companion.test.ts and web/lib/sharing.ts.
final class StandaloneSharedTests: XCTestCase {
    private var ledger: EditTestLedger!
    private var store: InMemorySharedLedgerStore!
    private var applier: StandaloneOpApplier!
    private let now = 1_796_904_000

    override func setUpWithError() throws {
        ledger = try EditTestLedger()
        store = InMemorySharedLedgerStore()
        applier = StandaloneOpApplier(context: ledger.ctx, store: store)
    }

    // ── Op builders ──────────────────────────────────────────────────

    private func add(_ opId: String, _ personId: String, _ name: String, handle: String? = nil, ts: Int? = nil) -> CompanionOp {
        .addPerson(.init(id: opId, ts: ts ?? now, personId: personId, name: name, handle: handle, color: nil))
    }

    private func split(_ opId: String, _ txnId: String, _ shares: [(String, Int)], basis: Int? = nil,
                       items: String? = nil, ts: Int? = nil) -> CompanionOp {
        .splitBill(.init(id: opId, ts: ts ?? now, txnId: txnId,
                         shares: shares.map { .init(personId: $0.0, cents: $0.1) }, note: nil,
                         basisCents: basis, itemsJson: items))
    }

    private func settle(_ opId: String, _ personId: String, _ cents: Int, txn: String?, ts: Int? = nil) -> CompanionOp {
        .recordSettlement(.init(id: opId, ts: ts ?? now, personId: personId, cents: cents, txnId: txn))
    }

    private func sharesOn(_ txnId: String) -> [String: Double] {
        let e = store.load().expenses.first { $0.transactionId == txnId }
        return Dictionary(uniqueKeysWithValues: (e?.shares ?? []).map { ($0.personId, $0.amount) })
    }

    private func dinner() throws {
        try ledger.txn("txn-dinner", 83.64, name: "IPPUDO", category: "cat_dining")
        _ = try applier.apply([add("op-eesh", "p-eesh", "Eesh"), add("op-vish", "p-vish", "Vishnu")])
    }

    // ── splitBill ────────────────────────────────────────────────────

    func testSplitRecordsWhoOwesWhatAndParksTheRestOutOfSpending() throws {
        try dinner()
        let res = try applier.apply([split("op-split-1", "txn-dinner", [("p-eesh", 3934), ("p-vish", 1129)],
                                           basis: 9000, items: #"{"v":1}"#)])
        XCTAssertEqual(res, StandaloneOpResult(mutated: 1, applied: ["op-split-1"], deferred: []))
        XCTAssertEqual(sharesOn("txn-dinner"), ["p-eesh": 39.34, "p-vish": 11.29])
        let e = try XCTUnwrap(store.load().expenses.first)
        XCTAssertEqual(e.myShare, 39.37, "your share is against the receipt")
        XCTAssertEqual(e.itemsJson, #"{"v":1}"#)

        // The overlay reconciles to the transaction, not the receipt.
        let splits = (try ledger.fetch(CDTransaction.self, "txn-dinner").splits as? Set<CDTransactionSplit>) ?? []
        XCTAssertEqual(StandaloneOpApplier.round2(splits.reduce(0) { $0 + $1.amount }), 83.64)
        let reimb = try XCTUnwrap(splits.first { $0.category?.id == DefaultCategories.reimbursableId })
        let mine = try XCTUnwrap(splits.first { $0.category?.id == "cat_dining" })
        XCTAssertEqual(mine.amount, 36.59, accuracy: 0.001, "39.37 × 83.64/90")
        XCTAssertEqual(reimb.amount, 47.05, accuracy: 0.001)
        XCTAssertEqual(try ledger.fetch(CDCategory.self, "cat_reimbursable").group, "transfer")
    }

    func testSplitIsReplaySafe() throws {
        try dinner()
        let op = split("op-split-1", "txn-dinner", [("p-eesh", 3934)])
        _ = try applier.apply([op])
        let again = try applier.apply([op, op])
        XCTAssertEqual(again, StandaloneOpResult(), "a redelivered op changes nothing")
        XCTAssertEqual(store.load().expenses.count, 1)
        XCTAssertEqual(try ledger.count("CDTransactionSplit"), 2)
        XCTAssertEqual(store.load().appliedOpIds.filter { $0 == "op-split-1" }.count, 1)
    }

    func testResplittingReplacesTheOldSplit() throws {
        try dinner()
        _ = try applier.apply([split("op-a", "txn-dinner", [("p-eesh", 3934)])])
        _ = try applier.apply([split("op-b", "txn-dinner", [("p-vish", 2000)])])
        XCTAssertEqual(store.load().expenses.count, 1)
        XCTAssertEqual(sharesOn("txn-dinner"), ["p-vish": 20])
        XCTAssertEqual(try ledger.count("CDTransactionSplit"), 2)
    }

    func testSplitWaitsForAnUnknownPersonOrTransaction() throws {
        try dinner()
        let partial = split("op-split-gone", "txn-dinner", [("p-eesh", 100), ("p-deleted", 100)])
        XCTAssertEqual(try applier.apply([partial]), StandaloneOpResult(mutated: 0, applied: [], deferred: ["op-split-gone"]))
        XCTAssertTrue(store.load().expenses.isEmpty, "never stored as a partial split")
        XCTAssertEqual(try ledger.count("CDTransactionSplit"), 0)
        XCTAssertFalse(store.load().appliedOpIds.contains("op-split-gone"))

        let noTxn = split("op-no-txn", "txn-missing", [("p-eesh", 100)])
        XCTAssertEqual(try applier.apply([noTxn]).deferred, ["op-no-txn"])
    }

    func testAHeldSplitAppliesOnceItsPersonExists() throws {
        try ledger.txn("txn-bbq", 80, name: "BBQ", category: "cat_dining")
        let bbq = split("op-split-bbq", "txn-bbq", [("p-phone-jo", 4000)], ts: now + 31)
        XCTAssertEqual(try applier.apply([bbq]).deferred, ["op-split-bbq"])
        // Next attempt carries the addPerson too; ts order puts it first.
        let res = try applier.apply([bbq, add("op-add-jo", "p-phone-jo", "Jo", ts: now + 30)])
        XCTAssertEqual(res.applied, ["op-add-jo", "op-split-bbq"])
        XCTAssertEqual(sharesOn("txn-bbq"), ["p-phone-jo": 40])
    }

    // ── addPerson / recordSettlement ─────────────────────────────────

    func testAddPersonResolvesTheSameNameAndAppliesEditsNamingThePhoneId() throws {
        try ledger.txn("txn-ramen", 50, name: "RAMEN", category: "cat_dining")
        try ledger.txn("txn-venmo-maya", -25, name: "VENMO MAYA")
        _ = try applier.apply([add("op-maya", "p-maya", "Maya")])

        let addAgain = add("op-add-maya", "p-phone-maya", "maya", handle: "@maya-k", ts: now + 10)
        XCTAssertEqual(try applier.apply([addAgain]).applied, ["op-add-maya"])
        XCTAssertEqual(store.load().people.map(\.id), ["p-maya"], "no duplicate person")
        XCTAssertEqual(store.load().people.first?.handle, "@maya-k", "fills a missing handle")

        let res = try applier.apply([
            addAgain,
            split("op-split-ramen", "txn-ramen", [("p-phone-maya", 2500)], ts: now + 11),
            settle("op-settle-maya", "p-phone-maya", 2500, txn: "txn-venmo-maya", ts: now + 12),
        ])
        XCTAssertEqual(res, StandaloneOpResult(mutated: 2, applied: ["op-split-ramen", "op-settle-maya"], deferred: []))
        XCTAssertEqual(sharesOn("txn-ramen"), ["p-maya": 25])
        XCTAssertEqual(store.load().settlements.map(\.personId), ["p-maya"])
        let maya = try XCTUnwrap(ledger.summary(store: store).people?.first { $0.id == "p-maya" })
        XCTAssertEqual(maya.cents, 0, "owed 25, repaid 25")
    }

    func testARepaymentIsRecordedOnceAndLeavesIncome() throws {
        try dinner()
        try ledger.txn("txn-2", -39.34, name: "VENMO EESH")
        _ = try applier.apply([split("op-split-1", "txn-dinner", [("p-eesh", 3934), ("p-vish", 1129)], basis: 9000)])
        XCTAssertEqual(try applier.apply([settle("op-settle-1", "p-eesh", 3934, txn: "txn-2")]).mutated, 1)
        XCTAssertEqual(try applier.apply([settle("op-settle-2", "p-eesh", 3934, txn: "txn-2")]).applied, ["op-settle-2"],
                       "already true, so acknowledged")
        XCTAssertEqual(store.load().settlements.count, 1)
        let t = try ledger.fetch(CDTransaction.self, "txn-2")
        XCTAssertEqual(t.userCategory?.id, DefaultCategories.reimbursableId)
        XCTAssertTrue(t.reviewed)
        XCTAssertEqual(store.load().settlements.first?.date, "2026-12-10")

        let s = try ledger.summary(store: store)
        XCTAssertEqual(s.people?.first { $0.id == "p-eesh" }?.cents, 0, "owed 39.34, repaid 39.34")
        XCTAssertEqual(s.people?.first { $0.id == "p-vish" }?.cents, 1129)
        let bill = try XCTUnwrap(s.shared?.first { $0.txnId == "txn-dinner" })
        XCTAssertEqual(bill.cents, 8364)
        XCTAssertEqual(bill.myCents, 3937)
        XCTAssertEqual(bill.itemized, false)
        XCTAssertEqual(bill.merchant, "Ippudo", "cleaned as the web does")
        XCTAssertEqual(Set(s.appliedOpIds), ["op-eesh", "op-vish", "op-split-1", "op-settle-1", "op-settle-2"])
    }

    func testSettlementForAnUnknownPersonWaits() throws {
        XCTAssertEqual(try applier.apply([settle("op-s", "p-nobody", 100, txn: nil)]).deferred, ["op-s"])
    }

    // ── Spend ────────────────────────────────────────────────────────

    func testSplittingMovesOnlyYourShareIntoTheBudget() throws {
        try ledger.txn("txn-ramen", 50, name: "RAMEN", category: "cat_dining")
        try CoreDataLedgerEditor(context: ledger.ctx).setBudget(categoryId: "cat_dining", amount: 200, fixed: nil)
        XCTAssertEqual(try ledger.summary(store: store).budgets.first?.spentCents, 5000)
        _ = try applier.apply([add("op-maya", "p-maya", "Maya"), split("op-split", "txn-ramen", [("p-maya", 2500)], ts: now + 1)])
        XCTAssertEqual(try ledger.summary(store: store).budgets.first?.spentCents, 2500)
    }

    // ── Balances ─────────────────────────────────────────────────────

    func testBalancesNetOwedAgainstSettledAndOrderByAmount() {
        var state = SharedLedgerState()
        state.people = [
            .init(id: "p-a", name: "Ann", createdAt: 0),
            .init(id: "p-b", name: "bob", createdAt: 0),
            .init(id: "p-z", name: "Zed", archived: true, createdAt: 0),
            .init(id: "p-y", name: "Yan", archived: true, createdAt: 0),
        ]
        state.expenses = [
            .init(id: "e1", transactionId: "t1", myShare: 10, createdAt: 0, shares: [
                .init(id: "s1", personId: "p-a", amount: 10.10), .init(id: "s2", personId: "p-b", amount: 20.20)]),
            .init(id: "e2", transactionId: "t2", myShare: 5, createdAt: 0, shares: [
                .init(id: "s3", personId: "p-a", amount: 5.05), .init(id: "s4", personId: "p-y", amount: 7)]),
        ]
        state.settlements = [.init(id: "x1", personId: "p-a", transactionId: nil, amount: 15.15, date: "2026-12-01", createdAt: 0)]

        let b = Dictionary(uniqueKeysWithValues: SummaryBuilder.peopleBalances(state).map { ($0.id, $0) })
        XCTAssertEqual(b["p-a"]?.balance, 0)
        XCTAssertEqual(b["p-a"]?.expenseCount, 2)
        XCTAssertEqual(b["p-b"]?.balance, 20.2)
        XCTAssertEqual(SummaryBuilder.peopleBalances(state).map(\.id), ["p-a", "p-b", "p-y", "p-z"], "archived last, then name ignoring case")

        let people = SummaryBuilder.summaryPeople(state)
        XCTAssertEqual(people.map(\.id), ["p-b", "p-y", "p-a"], "|cents| desc; archived and square drops")
        XCTAssertEqual(people.map(\.cents), [2020, 700, 0])
    }

    // ── Settle suggestions ───────────────────────────────────────────

    private func suggestionSetup() throws -> SharedLedgerState {
        try ledger.txn("txn-ramen", 50, "2026-12-03", name: "RAMEN", category: "cat_dining")
        _ = try applier.apply([
            add("op-maya", "p-maya", "Maya Kim"),
            add("op-jo", "p-jo", "Jo", handle: "@jo-pays"),
            split("op-split", "txn-ramen", [("p-maya", 2500), ("p-jo", 1000)], ts: now + 1),
        ])
        return store.load()
    }

    private func readLedger() throws -> SummaryLedger {
        var l = SummaryLedger()
        try ledger.ctx.performAndWait { l = try SummaryLedger.read(from: ledger.ctx) }
        return l
    }

    func testSuggestsANamedExactPayback() throws {
        let state = try suggestionSetup()
        try ledger.txn("v1", -25, "2026-12-06", name: "VENMO PAYMENT FROM MAYA KIM")
        let out = SummaryBuilder.suggestSettlements(state, ledger: try readLedger())
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out.first?.personId, "p-maya")
        XCTAssertEqual(out.first?.score, 7, "named 3 + exact 3 + after the bill 1")
        XCTAssertEqual(out.first?.reason, "Maya Kim is named on the payment · exactly matches a share they owe")
    }

    func testHandleMatchesAndPartPaymentsScoreLower() throws {
        let state = try suggestionSetup()
        try ledger.txn("z1", -5, "2026-12-07", name: "ZELLE FROM JO-PAYS")
        let out = SummaryBuilder.suggestSettlements(state, ledger: try readLedger())
        let jo = try XCTUnwrap(out.first)
        XCTAssertEqual(jo.personId, "p-jo")
        // "jo" is too short to count as a name; the handle matches: 3 + fits 1 + date 1.
        XCTAssertEqual(jo.score, 5)
        XCTAssertEqual(jo.reason, "matches handle @jo-pays · fits within their outstanding balance")
    }

    func testSkipsNonRailsSettledMatchedDismissedPendingAndWeakCandidates() throws {
        let state = try suggestionSetup()
        try ledger.txn("payroll", -25, "2026-12-06", name: "ACME PAYROLL MAYA KIM")
        try ledger.txn("pend", -25, "2026-12-06", name: "VENMO MAYA KIM", pending: true)
        try ledger.txn("dismissed", -25, "2026-12-06", name: "VENMO MAYA KIM")
        try ledger.txn("matched", -25, "2026-12-06", name: "VENMO MAYA KIM")
        try ledger.txn("weak", -99, "2026-12-06", name: "VENMO CASHOUT")
        let d = CDDismissedAlert(context: ledger.ctx)
        d.id = "d1"
        d.alertKey = "settle:dismissed"
        let m = CDTransactionMatch(context: ledger.ctx)
        m.id = "m1"
        m.txnAId = "matched"
        m.txnBId = "other"
        m.status = "confirmed"
        try ledger.ctx.save()
        XCTAssertTrue(SummaryBuilder.suggestSettlements(state, ledger: try readLedger()).isEmpty)

        try ledger.txn("v-ok", -25, "2026-12-08", name: "VENMO MAYA KIM")
        _ = try applier.apply([settle("op-s", "p-maya", 2500, txn: "v-ok")])
        XCTAssertTrue(SummaryBuilder.suggestSettlements(store.load(), ledger: try readLedger()).isEmpty,
                      "a recorded payback, and Maya now square")
    }

    func testSummaryCarriesSuggestionsSortedByDate() throws {
        _ = try suggestionSetup()
        try ledger.txn("v-old", -10, "2026-12-04", name: "VENMO MAYA KIM")
        try ledger.txn("v-new", -25, "2026-12-09", name: "VENMO MAYA KIM")
        let s = try ledger.summary(store: store)
        XCTAssertEqual(s.settleSuggestions?.map(\.txnId), ["v-new", "v-old"])
        XCTAssertEqual(s.settleSuggestions?.first?.cents, 2500)
        XCTAssertEqual(s.settleSuggestions?.first?.ts, WebCompat.dayToUnix("2026-12-09"))
    }

    // ── Paired output unchanged ──────────────────────────────────────

    func testTheBuilderAloneStillReportsNothingShared() throws {
        _ = try suggestionSetup()
        let s = try ledger.summary()
        XCTAssertEqual(s.people, [])
        XCTAssertEqual(s.shared, [])
        XCTAssertEqual(s.appliedOpIds, [])
    }

    func testFileStoreRoundTrips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var state = SharedLedgerState()
        state.people = [.init(id: "p", name: "P", createdAt: 1)]
        state.appliedOpIds = ["a"]
        try FileSharedLedgerStore(directory: dir).save(state)
        XCTAssertEqual(FileSharedLedgerStore(directory: dir).load(), state)
    }
}
