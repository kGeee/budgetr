import CoreData
import Foundation

/// Seeds the default categories (web CATEGORY_SEED + Reimbursable) into a
/// standalone ledger that has none — once, before anything needs them.
///
/// Category resolution maps a transaction's bank category (Plaid's
/// `personal_finance_category.primary`, the lookup pipeline's estimate) to a
/// `CDCategory` through `CDCategory.plaidPrimary`. With no rows those
/// transactions all land in "Uncategorized", so the rows must exist from the
/// first sync, not from the first time an edit sheet opens.
///
/// Only an empty category table is seeded: a ledger that already has any
/// category (the user's, or the defaults from an earlier run) is left alone,
/// which keeps this idempotent and never resurrects what the user changed.
enum DefaultCategorySeeding {
    /// Seeds when the store has no categories. Returns how many were added.
    /// Safe on any thread: works on its own background context.
    @discardableResult
    static func seedIfEmpty(in container: NSPersistentContainer) throws -> Int {
        let ctx = container.newBackgroundContext()
        ctx.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        var empty = false
        var countError: Error?
        ctx.performAndWait {
            do { empty = try ctx.count(for: NSFetchRequest<CDCategory>(entityName: "CDCategory")) == 0 } catch { countError = error }
        }
        if let countError { throw countError }
        guard empty else { return 0 }
        return try CoreDataLedgerEditor(context: ctx).seedDefaultCategories()
    }

    /// Standalone launch: an install that synced before seeding existed (it
    /// has transactions but no categories) gets the defaults now. An empty
    /// device waits for its first sync (`CategorySeedingLedger`).
    static func seedAtLaunchIfNeeded(in container: NSPersistentContainer) {
        let ctx = container.newBackgroundContext()
        var hasTxns = false
        ctx.performAndWait {
            hasTxns = ((try? ctx.count(for: NSFetchRequest<CDTransaction>(entityName: "CDTransaction"))) ?? 0) > 0
        }
        guard hasTxns else { return }
        _ = try? seedIfEmpty(in: container)
    }
}

/// Wraps the ledger so the default categories exist once a sync has landed
/// (the end of the first connect, in practice). Seeding failure never fails
/// the sync: the data is saved either way.
final class CategorySeedingLedger: LedgerSyncing {
    private let base: LedgerSyncing
    private let container: NSPersistentContainer

    init(_ base: LedgerSyncing, container: NSPersistentContainer) {
        self.base = base
        self.container = container
    }

    convenience init(_ base: LedgerSyncing, persistence: PersistenceController) {
        self.init(base, container: persistence.container)
    }

    func apply(_ snapshot: BankSnapshot, connectionId: String) throws -> LedgerSyncResult {
        let result = try base.apply(snapshot, connectionId: connectionId)
        _ = try? DefaultCategorySeeding.seedIfEmpty(in: container)
        return result
    }
}
