import CoreData
import XCTest

/// A tiny in-memory ledger for the edit and shared-expense tests: one checking
/// account, a few categories, and transactions dated in December 2026.
final class EditTestLedger {
    let persistence = PersistenceController(inMemory: true)
    var ctx: NSManagedObjectContext { persistence.container.viewContext }
    /// 2026-12-10T12:00:00Z — the budget month is December.
    let asOf = Date(timeIntervalSince1970: 1_796_904_000)

    init() throws {
        let a = CDAccount(context: ctx)
        a.id = "acc-chk"
        a.name = "Checking"
        a.type = "depository"
        a.currentBalance = 1000
        try category("cat_dining", "Dining", group: "spending", sort: 1)
        try category("cat_groceries", "Groceries", group: "spending", sort: 2)
        try category("cat_income", "Income", group: "income", sort: 0)
        try ctx.save()
    }

    @discardableResult
    func category(_ id: String, _ name: String, group: String, sort: Int64, plaid: String? = nil) throws -> CDCategory {
        let c = CDCategory(context: ctx)
        c.id = id
        c.name = name
        c.group = group
        c.sortOrder = sort
        c.plaidPrimary = plaid
        return c
    }

    @discardableResult
    func txn(_ id: String, _ amount: Double, _ date: String = "2026-12-05", name: String = "SHOP",
             category: String? = nil, plaid: String? = nil, pending: Bool = false) throws -> CDTransaction {
        let t = CDTransaction(context: ctx)
        t.id = id
        t.amount = amount
        t.date = date
        t.name = name
        t.pending = pending
        t.category = plaid
        t.account = try fetch(CDAccount.self, "acc-chk")
        if let category { t.userCategory = try fetch(CDCategory.self, category) }
        try ctx.save()
        return t
    }

    func fetch<T: NSManagedObject>(_ type: T.Type, _ id: String) throws -> T {
        try XCTUnwrap(EditFetch.first(type, id: id, in: ctx), id)
    }

    func count(_ entity: String) throws -> Int {
        try ctx.count(for: NSFetchRequest<NSFetchRequestResult>(entityName: entity))
    }

    func summary(store: SharedLedgerStoring? = nil) throws -> Summary {
        let base = SummaryBuilder(context: ctx)
        guard let store else { return try base.buildSummary(asOf: asOf) }
        return try StandaloneSummaryProvider(base: base, context: ctx, store: store).buildSummary(asOf: asOf)
    }
}

final class LedgerEditTests: XCTestCase {
    private var ledger: EditTestLedger!
    private var editor: CoreDataLedgerEditor!

    override func setUpWithError() throws {
        ledger = try EditTestLedger()
        editor = CoreDataLedgerEditor(context: ledger.ctx)
    }

    override func tearDown() {
        LedgerEditHooks.onCategorySet = nil
        super.tearDown()
    }

    // ── Transactions ─────────────────────────────────────────────────

    func testSetCategorySetsClearsAndFiresTheHookOnlyOnChange() throws {
        try ledger.txn("t1", 20)
        var calls: [(String, String?)] = []
        LedgerEditHooks.onCategorySet = { calls.append(($0, $1)) }

        try editor.setCategory(transactionId: "t1", categoryId: "cat_dining")
        XCTAssertEqual(try ledger.fetch(CDTransaction.self, "t1").userCategory?.id, "cat_dining")
        try editor.setCategory(transactionId: "t1", categoryId: "cat_dining")
        XCTAssertEqual(calls.count, 1, "a repeat changes nothing and stays quiet")
        XCTAssertEqual(calls.first?.0, "t1")
        XCTAssertEqual(calls.first?.1, "cat_dining")

        try editor.setCategory(transactionId: "t1", categoryId: nil)
        XCTAssertNil(try ledger.fetch(CDTransaction.self, "t1").userCategory)
        XCTAssertEqual(calls.count, 2)
        XCTAssertNil(calls.last?.1)
        XCTAssertFalse(ledger.ctx.hasChanges, "saved")
    }

    func testSetCategoryRejectsUnknownIds() throws {
        try ledger.txn("t1", 20)
        XCTAssertThrowsError(try editor.setCategory(transactionId: "nope", categoryId: nil))
        XCTAssertThrowsError(try editor.setCategory(transactionId: "t1", categoryId: "cat_nope"))
        XCTAssertNil(try ledger.fetch(CDTransaction.self, "t1").userCategory)
    }

    func testReviewedAndNote() throws {
        try ledger.txn("t1", 20)
        try editor.setReviewed(transactionId: "t1", true)
        try editor.setReviewed(transactionId: "t1", true)
        try editor.setNote(transactionId: "t1", "  team lunch  ")
        var d = try XCTUnwrap(editor.transactionDetail(id: "t1"))
        XCTAssertTrue(d.reviewed)
        XCTAssertEqual(d.note, "team lunch")
        XCTAssertEqual(d.accountName, "Checking")

        try editor.setNote(transactionId: "t1", "   ")
        try editor.setReviewed(transactionId: "t1", false)
        d = try XCTUnwrap(editor.transactionDetail(id: "t1"))
        XCTAssertNil(d.note, "blank clears")
        XCTAssertFalse(d.reviewed)
        XCTAssertNil(try editor.transactionDetail(id: "missing"))
    }

    func testAccountExcludedDropsItFromTheSummary() throws {
        try editor.setAccountExcluded(accountId: "acc-chk", true)
        XCTAssertTrue(try ledger.fetch(CDAccount.self, "acc-chk").excluded)
        XCTAssertTrue(try ledger.summary().accounts.isEmpty)
        try editor.setAccountExcluded(accountId: "acc-chk", false)
        XCTAssertEqual(try ledger.summary().accounts.map(\.id), ["acc-chk"])
    }

    // ── Categories ───────────────────────────────────────────────────

    func testCreateCategoryIsIdempotentByName() throws {
        let id = try XCTUnwrap(editor.createCategory(name: "  Coffee ", group: "spending"))
        XCTAssertTrue(id.hasPrefix("cat_user_"))
        let c = try ledger.fetch(CDCategory.self, id)
        XCTAssertEqual(c.name, "Coffee")
        XCTAssertEqual(c.sortOrder, 3, "after the highest sort order")
        XCTAssertEqual(c.group, "spending")

        XCTAssertEqual(try editor.createCategory(name: "coffee", group: "spending"), id)
        XCTAssertEqual(try ledger.count("CDCategory"), 4)
        XCTAssertNil(try editor.createCategory(name: "   ", group: "spending"))

        try editor.setCategoryArchived(id: id, true)
        XCTAssertEqual(try editor.createCategory(name: "Coffee", group: "spending"), id, "re-adding restores it")
        XCTAssertFalse(c.archived)
    }

    func testRenameAndArchive() throws {
        try editor.renameCategory(id: "cat_dining", name: " Eating out ")
        try editor.renameCategory(id: "cat_dining", name: "  ")
        XCTAssertEqual(try ledger.fetch(CDCategory.self, "cat_dining").name, "Eating out")

        try editor.setCategoryArchived(id: "cat_dining", true)
        let s = try ledger.summary()
        XCTAssertFalse((s.categories ?? []).contains { $0.id == "cat_dining" }, "archived leaves the picker")
        let rows = try editor.categoryRows()
        XCTAssertEqual(rows.last?.id, "cat_dining", "archived sorts last")
        XCTAssertEqual(rows.first?.id, "cat_income", "income first")

        try editor.setCategoryArchived(id: "cat_dining", false)
        XCTAssertTrue((try ledger.summary().categories ?? []).contains { $0.id == "cat_dining" && $0.name == "Eating out" })
        XCTAssertThrowsError(try editor.renameCategory(id: "missing", name: "x"))
    }

    func testSeedDefaultCategoriesInsertsOnlyWhatIsMissing() throws {
        try ledger.category("cat_mine", "My food", group: "spending", sort: 9, plaid: "FOOD_AND_DRINK")
        try ledger.ctx.save()
        XCTAssertEqual(try editor.seedDefaultCategories(), 15, "16 seeds less FOOD_AND_DRINK (mapped) and cat_income (id taken), + Reimbursable")
        XCTAssertEqual(try editor.seedDefaultCategories(), 0)
        XCTAssertNil(try EditFetch.first(CDCategory.self, id: "cat_food_and_drink", in: ledger.ctx), "existing mapping kept")
        let r = try ledger.fetch(CDCategory.self, "cat_reimbursable")
        XCTAssertEqual(r.group, "transfer")
    }

    // ── Budgets ──────────────────────────────────────────────────────

    func testBudgetSetUpdateFixedAndClear() throws {
        try editor.setBudgetFixed(categoryId: "cat_dining", true)
        XCTAssertNil(try ledger.fetch(CDCategory.self, "cat_dining").budget, "fixed alone is a no-op")

        try editor.setBudget(categoryId: "cat_dining", amount: 400, fixed: nil)
        try editor.setBudget(categoryId: "cat_dining", amount: 400, fixed: nil)
        var b = try XCTUnwrap(ledger.fetch(CDCategory.self, "cat_dining").budget)
        XCTAssertEqual(b.id, "bud_cat_dining")
        XCTAssertEqual(b.amount, 400)
        XCTAssertFalse(b.fixed)
        XCTAssertEqual(try ledger.count("CDBudget"), 1)

        try editor.setBudgetFixed(categoryId: "cat_dining", true)
        try editor.setBudget(categoryId: "cat_dining", amount: 450, fixed: nil)
        b = try XCTUnwrap(ledger.fetch(CDCategory.self, "cat_dining").budget)
        XCTAssertEqual(b.amount, 450)
        XCTAssertTrue(b.fixed, "nil keeps the flag")

        try editor.setBudget(categoryId: "cat_dining", amount: 0, fixed: nil)
        XCTAssertEqual(try ledger.count("CDBudget"), 0, "zero clears, as on the web")
        try editor.setBudget(categoryId: "cat_dining", amount: 100, fixed: false)
        try editor.clearBudget(categoryId: "cat_dining")
        try editor.clearBudget(categoryId: "cat_dining")
        XCTAssertEqual(try ledger.count("CDBudget"), 0)
    }

    // ── The summary follows ──────────────────────────────────────────

    func testBudgetAppearsWithItsSpend() throws {
        try ledger.txn("t1", 30, category: "cat_dining")
        try ledger.txn("t2", 12.5, "2026-12-07", category: "cat_dining")
        XCTAssertTrue(try ledger.summary().budgets.isEmpty)

        try editor.setBudget(categoryId: "cat_dining", amount: 50, fixed: false)
        var s = try ledger.summary()
        XCTAssertEqual(s.budgets.count, 1)
        XCTAssertEqual(s.budgets.first?.category, "cat_dining")
        XCTAssertEqual(s.budgets.first?.spentCents, 4250)
        XCTAssertEqual(s.budgets.first?.limitCents, 5000)
        XCTAssertEqual(s.budgets.first?.state, "warn", "85% or more")
        XCTAssertNil(s.budgets.first?.fixed)
        XCTAssertNil(s.flexibleSpendByDay)

        try editor.setBudgetFixed(categoryId: "cat_dining", true)
        s = try ledger.summary()
        XCTAssertEqual(s.budgets.first?.fixed, true)
        XCTAssertNotNil(s.flexibleSpendByDay, "a fixed budget brings the flexible series")
    }

    func testCategoryOverrideMovesSpend() throws {
        try ledger.txn("t1", 30, category: "cat_dining")
        try editor.setBudget(categoryId: "cat_dining", amount: 100, fixed: nil)
        try editor.setBudget(categoryId: "cat_groceries", amount: 100, fixed: nil)
        var spent = Dictionary(uniqueKeysWithValues: try ledger.summary().budgets.map { ($0.category, $0.spentCents) })
        XCTAssertEqual(spent, ["cat_dining": 3000, "cat_groceries": 0])

        try editor.setCategory(transactionId: "t1", categoryId: "cat_groceries")
        let s = try ledger.summary()
        spent = Dictionary(uniqueKeysWithValues: s.budgets.map { ($0.category, $0.spentCents) })
        XCTAssertEqual(spent, ["cat_dining": 0, "cat_groceries": 3000])
        XCTAssertEqual(s.recent.first { $0.id == "t1" }?.category, "cat_groceries")
    }

    func testClearingTheOverrideFallsBackToTheBankMapping() throws {
        try ledger.category("cat_food", "Food", group: "spending", sort: 5, plaid: "FOOD_AND_DRINK")
        try ledger.txn("t1", 30, plaid: "FOOD_AND_DRINK")
        try editor.setCategory(transactionId: "t1", categoryId: "cat_dining")
        XCTAssertEqual(try ledger.summary().recent.first?.category, "cat_dining")
        try editor.setCategory(transactionId: "t1", categoryId: nil)
        XCTAssertEqual(try ledger.summary().recent.first?.category, "cat_food")
    }
}
