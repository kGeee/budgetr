import CoreData
import Foundation

/// Edits the user makes to the on-device ledger in standalone mode — the
/// phone's port of the web's transaction / category / budget actions
/// (web/lib/actions/core.ts).
///
/// Every edit saves before it returns and is idempotent: repeating it with the
/// same arguments leaves the store as it was and writes nothing. Edits touch
/// only user overlays (the category override, reviewed, notes, budgets,
/// categories, the account's excluded flag) — never the provider-owned fields
/// bank sync rewrites, so a later sync keeps them.
///
/// Construction: `CoreDataLedgerEditor(context:)` over the context the summary
/// is read from (the app passes `PersistenceController.shared.container
/// .viewContext`; tests pass an in-memory controller's). The app registers one
/// as `CompanionStore.standaloneLedgerEditor`; screens reach it through
/// `CompanionStore.applyLedgerEdit(_:)`, which rebuilds the summary afterwards.
///
/// Not supported: excluding a single transaction — the Core Data model has no
/// column for it (accounts can be excluded).
protocol LedgerEditing: AnyObject {
    // Transactions
    func transactionDetail(id: String) throws -> LedgerTransactionDetail?
    /// The user's category override; nil clears it (back to the bank's mapping).
    /// Fires `LedgerEditHooks.onCategorySet` when the override changes.
    func setCategory(transactionId: String, categoryId: String?) throws
    func setReviewed(transactionId: String, _ reviewed: Bool) throws
    /// Trimmed; empty or nil clears.
    func setNote(transactionId: String, _ note: String?) throws
    func setAccountExcluded(accountId: String, _ excluded: Bool) throws

    // Categories
    /// Every category, archived ones included, in display order.
    func categoryRows() throws -> [LedgerCategoryRow]
    /// Returns the new (or existing same-named) category's id; nil for a blank name.
    @discardableResult
    func createCategory(name: String, group: String) throws -> String?
    func renameCategory(id: String, name: String) throws
    func setCategoryArchived(id: String, _ archived: Bool) throws
    /// The default taxonomy (web CATEGORY_SEED + Reimbursable), inserting only
    /// what's missing. Returns how many were added.
    @discardableResult
    func seedDefaultCategories() throws -> Int

    // Budgets
    /// Monthly amount in dollars; `amount <= 0` clears the budget (web
    /// `setBudget`). `fixed` nil keeps the current flag.
    func setBudget(categoryId: String, amount: Double, fixed: Bool?) throws
    func clearBudget(categoryId: String) throws
    /// No-op when the category has no budget yet, as on the web.
    func setBudgetFixed(categoryId: String, _ fixed: Bool) throws
}

/// The one hook the learning categoriser (phase 6) plugs into.
enum LedgerEditHooks {
    /// Called after the user changes a transaction's category override and the
    /// change is saved — `categoryId` nil means the override was cleared. Runs
    /// synchronously on the caller's thread (the main thread from the app's
    /// screens); keep it quick or hop off. Not called when the edit changed
    /// nothing, nor for categories assigned by the split / payback flows.
    static var onCategorySet: ((_ transactionId: String, _ categoryId: String?) -> Void)?
}

struct LedgerTransactionDetail: Equatable {
    var id: String
    var name: String
    var merchantName: String?
    var amount: Double
    var date: String
    var pending: Bool
    var userCategoryId: String?
    var reviewed: Bool
    var note: String?
    var accountName: String?
    var hasSplits: Bool
}

struct LedgerCategoryRow: Equatable, Identifiable {
    var id: String
    var name: String
    var icon: String?
    var group: String
    var archived: Bool
    var budgetAmount: Double?
    var budgetFixed: Bool
}

enum LedgerEditError: Error, Equatable {
    case notFound(String)
}

/// The default categories, in the web's order (web/lib/seed-categories-data.ts).
enum DefaultCategories {
    struct Seed { let plaid: String; let name: String; let icon: String; let group: String }

    static let seed: [Seed] = [
        .init(plaid: "INCOME", name: "Income", icon: "Wallet", group: "income"),
        .init(plaid: "TRANSFER_IN", name: "Transfer In", icon: "ArrowDownLeft", group: "transfer"),
        .init(plaid: "TRANSFER_OUT", name: "Transfer Out", icon: "ArrowUpRight", group: "transfer"),
        .init(plaid: "LOAN_PAYMENTS", name: "Loan Payments", icon: "Landmark", group: "transfer"),
        .init(plaid: "BANK_FEES", name: "Bank Fees", icon: "Receipt", group: "spending"),
        .init(plaid: "ENTERTAINMENT", name: "Entertainment", icon: "Clapperboard", group: "spending"),
        .init(plaid: "FOOD_AND_DRINK", name: "Food & Drink", icon: "UtensilsCrossed", group: "spending"),
        .init(plaid: "GENERAL_MERCHANDISE", name: "Shopping", icon: "ShoppingBag", group: "spending"),
        .init(plaid: "HOME_IMPROVEMENT", name: "Home", icon: "Hammer", group: "spending"),
        .init(plaid: "MEDICAL", name: "Medical", icon: "HeartPulse", group: "spending"),
        .init(plaid: "PERSONAL_CARE", name: "Personal Care", icon: "Sparkles", group: "spending"),
        .init(plaid: "GENERAL_SERVICES", name: "Services", icon: "Wrench", group: "spending"),
        .init(plaid: "GOVERNMENT_AND_NON_PROFIT", name: "Government & Charity", icon: "Building2", group: "spending"),
        .init(plaid: "TRANSPORTATION", name: "Transportation", icon: "Car", group: "spending"),
        .init(plaid: "TRAVEL", name: "Travel", icon: "Plane", group: "spending"),
        .init(plaid: "RENT_AND_UTILITIES", name: "Rent & Utilities", icon: "Plug", group: "spending"),
    ]

    /// Money fronted for other people. The transfer group keeps it out of spend
    /// and income; only the split and payback flows assign it.
    static let reimbursableId = "cat_reimbursable"

    static func slug(_ plaid: String) -> String { "cat_" + plaid.lowercased() }

    /// Inserts the Reimbursable category if missing. Call on the context's queue.
    @discardableResult
    static func ensureReimbursable(in ctx: NSManagedObjectContext) throws -> CDCategory {
        if let c = try EditFetch.first(CDCategory.self, id: reimbursableId, in: ctx) { return c }
        let c = CDCategory(context: ctx)
        c.id = reimbursableId
        c.name = "Reimbursable"
        c.icon = "Users"
        c.group = "transfer"
        c.plaidPrimary = nil
        c.sortOrder = Int64(seed.count)
        c.archived = false
        return c
    }
}

/// Fetch-by-business-id helpers. Call on the context's queue.
enum EditFetch {
    static func first<T: NSManagedObject>(_ type: T.Type, id: String, in ctx: NSManagedObjectContext) throws -> T? {
        let req = NSFetchRequest<T>(entityName: String(describing: type))
        req.predicate = NSPredicate(format: "id == %@", id)
        req.fetchLimit = 1
        return try ctx.fetch(req).first
    }

    static func all<T: NSManagedObject>(_ type: T.Type, in ctx: NSManagedObjectContext) throws -> [T] {
        try ctx.fetch(NSFetchRequest<T>(entityName: String(describing: type)))
    }
}

/// `LedgerEditing` over a Core Data context.
final class CoreDataLedgerEditor: LedgerEditing {
    private let context: NSManagedObjectContext

    init(context: NSManagedObjectContext) {
        self.context = context
    }

    convenience init(persistence: PersistenceController) {
        self.init(context: persistence.container.viewContext)
    }

    /// Runs `body` on the context's queue and saves if it changed anything.
    private func write<R>(_ body: (NSManagedObjectContext) throws -> R) throws -> R {
        var result: Result<R, Error>!
        context.performAndWait {
            do {
                let r = try body(context)
                if context.hasChanges { try context.save() }
                result = .success(r)
            } catch {
                context.rollback()
                result = .failure(error)
            }
        }
        return try result.get()
    }

    private func txn(_ id: String, _ ctx: NSManagedObjectContext) throws -> CDTransaction {
        guard let t = try EditFetch.first(CDTransaction.self, id: id, in: ctx) else { throw LedgerEditError.notFound(id) }
        return t
    }

    private func category(_ id: String, _ ctx: NSManagedObjectContext) throws -> CDCategory {
        guard let c = try EditFetch.first(CDCategory.self, id: id, in: ctx) else { throw LedgerEditError.notFound(id) }
        return c
    }

    // ── Transactions ─────────────────────────────────────────────────

    func transactionDetail(id: String) throws -> LedgerTransactionDetail? {
        try write { ctx in
            guard let t = try EditFetch.first(CDTransaction.self, id: id, in: ctx) else { return nil }
            return LedgerTransactionDetail(
                id: id, name: t.name ?? "", merchantName: t.merchantName, amount: t.amount,
                date: t.date ?? "", pending: t.pending, userCategoryId: t.userCategory?.id,
                reviewed: t.reviewed, note: t.notes, accountName: t.account?.name,
                hasSplits: (t.splits?.count ?? 0) > 0)
        }
    }

    func setCategory(transactionId: String, categoryId: String?) throws {
        let changed: Bool = try write { ctx in
            let t = try txn(transactionId, ctx)
            let target = try categoryId.map { try category($0, ctx) }
            if t.userCategory?.id == target?.id { return false }
            t.userCategory = target
            return true
        }
        if changed { LedgerEditHooks.onCategorySet?(transactionId, categoryId) }
    }

    func setReviewed(transactionId: String, _ reviewed: Bool) throws {
        try write { ctx in
            let t = try txn(transactionId, ctx)
            if t.reviewed != reviewed { t.reviewed = reviewed }
        }
    }

    func setNote(transactionId: String, _ note: String?) throws {
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = (trimmed?.isEmpty ?? true) ? nil : trimmed
        try write { ctx in
            let t = try txn(transactionId, ctx)
            if t.notes != value { t.notes = value }
        }
    }

    func setAccountExcluded(accountId: String, _ excluded: Bool) throws {
        try write { ctx in
            guard let a = try EditFetch.first(CDAccount.self, id: accountId, in: ctx) else {
                throw LedgerEditError.notFound(accountId)
            }
            if a.excluded != excluded { a.excluded = excluded }
        }
    }

    // ── Categories ───────────────────────────────────────────────────

    func categoryRows() throws -> [LedgerCategoryRow] {
        try write { ctx in
            func rank(_ g: String?) -> Int { g == "income" ? 0 : g == "spending" ? 1 : 2 }
            var seen = Set<String>()
            return try EditFetch.all(CDCategory.self, in: ctx)
                .filter { c in c.id.map { seen.insert($0).inserted } ?? false }
                .sorted { a, b in
                    if a.archived != b.archived { return !a.archived }
                    if rank(a.group) != rank(b.group) { return rank(a.group) < rank(b.group) }
                    if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
                    return (a.name ?? "") < (b.name ?? "")
                }
                .map { c in
                    LedgerCategoryRow(id: c.id!, name: c.name ?? "", icon: c.icon, group: c.group ?? "spending",
                                      archived: c.archived, budgetAmount: c.budget?.amount,
                                      budgetFixed: c.budget?.fixed ?? false)
                }
        }
    }

    func createCategory(name: String, group: String) throws -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let group = ["income", "spending", "transfer"].contains(group) ? group : "spending"
        return try write { ctx in
            let all = try EditFetch.all(CDCategory.self, in: ctx)
            // Same name (ignoring case) is the same category: creating it again
            // returns it, and brings it back if it was archived.
            if let same = all.first(where: { ($0.name ?? "").caseInsensitiveCompare(trimmed) == .orderedSame }) {
                if same.archived { same.archived = false }
                return same.id
            }
            let c = CDCategory(context: ctx)
            let id = "cat_user_\(UUID().uuidString.lowercased().prefix(8))"
            c.id = id
            c.name = trimmed
            c.group = group
            c.sortOrder = (all.map(\.sortOrder).max() ?? 0) + 1
            c.archived = false
            return id
        }
    }

    func renameCategory(id: String, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try write { ctx in
            let c = try category(id, ctx)
            if c.name != trimmed { c.name = trimmed }
        }
    }

    func setCategoryArchived(id: String, _ archived: Bool) throws {
        try write { ctx in
            let c = try category(id, ctx)
            if c.archived != archived { c.archived = archived }
        }
    }

    func seedDefaultCategories() throws -> Int {
        try write { ctx in
            let all = try EditFetch.all(CDCategory.self, in: ctx)
            let primaries = Set(all.compactMap(\.plaidPrimary))
            let ids = Set(all.compactMap(\.id))
            var inserted = 0
            for (i, s) in DefaultCategories.seed.enumerated() where !primaries.contains(s.plaid) && !ids.contains(DefaultCategories.slug(s.plaid)) {
                let c = CDCategory(context: ctx)
                c.id = DefaultCategories.slug(s.plaid)
                c.name = s.name
                c.icon = s.icon
                c.group = s.group
                c.plaidPrimary = s.plaid
                c.sortOrder = Int64(i)
                c.archived = false
                inserted += 1
            }
            if !ids.contains(DefaultCategories.reimbursableId) {
                try DefaultCategories.ensureReimbursable(in: ctx)
                inserted += 1
            }
            return inserted
        }
    }

    // ── Budgets ──────────────────────────────────────────────────────

    func setBudget(categoryId: String, amount: Double, fixed: Bool?) throws {
        guard amount.isFinite, amount > 0 else { return try clearBudget(categoryId: categoryId) }
        try write { ctx in
            let c = try category(categoryId, ctx)
            let b: CDBudget
            if let existing = c.budget {
                b = existing
            } else {
                b = CDBudget(context: ctx)
                b.id = "bud_\(categoryId)"
                b.category = c
            }
            if b.amount != amount { b.amount = amount }
            if let fixed {
                if b.fixed != fixed { b.fixed = fixed }
                // Switching it off is a decision: stop detecting it as fixed.
                if !fixed, b.fixedAuto { b.fixedAuto = false }
            }
        }
    }

    func clearBudget(categoryId: String) throws {
        try write { ctx in
            let c = try category(categoryId, ctx)
            if let b = c.budget { ctx.delete(b) }
        }
    }

    func setBudgetFixed(categoryId: String, _ fixed: Bool) throws {
        try write { ctx in
            let c = try category(categoryId, ctx)
            guard let b = c.budget else { return }
            if b.fixed != fixed { b.fixed = fixed }
            // Switching it off is a decision: stop detecting it as fixed.
            if !fixed, b.fixedAuto { b.fixedAuto = false }
        }
    }
}
