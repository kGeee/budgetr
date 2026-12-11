import CoreData
import Foundation

/// Fills in categories after a bank sync, cheapest first:
///
/// 1. **User rules** on the transactions this sync added: the rule's category
///    becomes the user override (`userCategory`), as if the user had picked it.
///    Only new transactions — a rule never revisits one it has seen, so a later
///    edit on any transaction always wins. Rules beat the bank's category: they
///    are what the user asked for.
/// 2. **Estimates** (`CategoryEstimator.estimateLocally`: bundled table, then
///    the on-device result cache) for every transaction with no user category
///    AND no provider category — SimpleFIN's, in practice, since it supplies
///    none.
/// 3. **Remote lookup**, only when the user opted in and a server is
///    configured, for what's still unknown: off the calling thread, in batches,
///    never blocking or failing the sync (`categoriseRemotely`).
///
/// **How an estimate reaches the Summary without a model change**: it is
/// written into the transaction's provider-category field
/// (`CDTransaction.category`, the Plaid primary the Summary maps through
/// `CDCategory.plaidPrimary`). Only an empty field is ever written — never a
/// provider's value, never over a user override — and ledger sync only sets
/// that field when it inserts a row, so later syncs keep it. The estimate is
/// also recorded in the rule store (`CategoryRuleState.estimates`), which is
/// how the app tells it apart from a bank's category and shows it as
/// "Suggested". Confirming it sets the user override, which wins from then on.
///
/// Estimates below `minimumConfidence` are not applied.
final class AutoCategoriser {
    /// Bundled table hits (0.95 exact, 0.85 prefix) pass; a remote or cached
    /// answer needs the server to be at least this sure.
    static let minimumConfidence = 0.8
    /// Payee keys per remote request (the server's per-request cap).
    static let remoteBatchSize = CategoryLookupWire.maxPayeesPerRequest

    struct Outcome: Equatable {
        /// New transactions a user rule categorised.
        var ruleApplied = 0
        /// Transactions given a local estimate.
        var estimated = 0
        /// Distinct payees still unknown, for the remote step (empty when it's off).
        var remoteCandidates: [PayeeQuery] = []
    }

    private let container: NSPersistentContainer
    let store: CategoryRuleStoring
    let estimator: CategoryEstimator
    /// Called (on a background thread) after the remote step changed anything,
    /// so the app can rebuild its summary.
    var onBackgroundChange: (@Sendable () -> Void)?

    /// - Parameter estimator: consulted for steps 2 and 3. Rules are applied in
    ///   step 1 by category id, so pass one without user rules (the default
    ///   `CategoryEstimator.live()`), or a rule would also surface as an
    ///   estimate on transactions the user chose to leave alone.
    init(container: NSPersistentContainer, store: CategoryRuleStoring, estimator: CategoryEstimator) {
        self.container = container
        self.store = store
        self.estimator = estimator
    }

    // ── Steps 1 + 2 (synchronous, local) ──────────────────────────────

    /// Applies rules to `newTransactionIds` and local estimates to every
    /// eligible transaction, in one save. Idempotent.
    @discardableResult
    func categoriseLocally(newTransactionIds: Set<String>) throws -> Outcome {
        let rules = store.load().rules
        let ctx = makeContext()
        var outcome = Outcome()
        var estimates: [String: EstimatedCategory] = [:]
        var failure: Error?

        ctx.performAndWait {
            do {
                let categories = try EditFetch.all(CDCategory.self, in: ctx)
                let byId = Dictionary(categories.compactMap { c in c.id.map { ($0, c) } }, uniquingKeysWith: { a, _ in a })
                let primaries = try CategoryLearning.categoryForPrimary(in: ctx)
                let matcher = UserRuleMatcher(rules: rules)

                // 1. Rules, new transactions only.
                if !rules.isEmpty, !newTransactionIds.isEmpty {
                    let fresh = try LedgerFetch.all(CDTransaction.self, "CDTransaction", ids: Array(newTransactionIds), in: ctx)
                    for t in fresh where t.userCategory == nil {
                        let q = PayeeQuery(name: t.name ?? "", merchantName: t.merchantName)
                        guard let rule = matcher.rule(for: q), let category = byId[rule.categoryId] else { continue }
                        t.userCategory = category
                        outcome.ruleApplied += 1
                    }
                }

                // 2. Local estimates for whatever has no category at all.
                var unknown: [PayeeQuery: Bool] = [:]
                for t in try Self.uncategorised(in: ctx) {
                    let q = PayeeQuery(name: t.name ?? "", merchantName: t.merchantName)
                    if let e = estimator.estimateLocally(q), e.confidence >= Self.minimumConfidence,
                       primaries[e.categoryKey] != nil, let id = t.id {
                        t.category = e.categoryKey
                        estimates[id] = EstimatedCategory(categoryKey: e.categoryKey, confidence: e.confidence, source: e.source)
                        outcome.estimated += 1
                    } else if q.key != nil, !q.isPersonToPerson {
                        unknown[q] = true
                    }
                }
                if estimator.isRemoteLookupEnabled {
                    outcome.remoteCandidates = unknown.keys.sorted { ($0.name, $0.merchantName ?? "") < ($1.name, $1.merchantName ?? "") }
                }

                // The markers go first: a marker without its category is inert
                // (`CategoryLearning.estimate` checks both), the reverse would
                // pass an estimate off as the bank's.
                if !estimates.isEmpty { try store.update { s in s.estimates.merge(estimates) { _, new in new } } }
                if ctx.hasChanges { try ctx.save() }
            } catch {
                ctx.rollback()
                failure = error
            }
        }
        if let failure { throw failure }
        return outcome
    }

    // ── Step 3 (async, remote) ────────────────────────────────────────

    /// Asks the server about `queries` in batches and applies confident
    /// answers to transactions that are still uncategorised. Does nothing when
    /// the remote lookup is off. Returns how many transactions changed.
    @discardableResult
    func categoriseRemotely(_ queries: [PayeeQuery]) async -> Int {
        guard estimator.isRemoteLookupEnabled, !queries.isEmpty else { return 0 }
        // Batch by payee key so each request carries up to remoteBatchSize keys.
        var byKey: [String: [PayeeQuery]] = [:]
        for q in queries where !q.isPersonToPerson { if let k = q.key { byKey[k, default: []].append(q) } }
        let keys = byKey.keys.sorted()
        var changed = 0
        var start = 0
        while start < keys.count {
            let batch = keys[start..<min(start + Self.remoteBatchSize, keys.count)].flatMap { byKey[$0] ?? [] }
            start += Self.remoteBatchSize
            let answers = await estimator.estimate(batch)
            let byPayee = answers.filter { $0.value.confidence >= Self.minimumConfidence }
            if !byPayee.isEmpty { changed += (try? applyEstimates(byPayee)) ?? 0 }
        }
        if changed > 0 { onBackgroundChange?() }
        return changed
    }

    /// Writes estimates onto transactions with those payees that still have no
    /// category of any kind.
    private func applyEstimates(_ answers: [PayeeQuery: CategoryEstimate]) throws -> Int {
        let ctx = makeContext()
        var count = 0
        var failure: Error?
        ctx.performAndWait {
            do {
                let primaries = try CategoryLearning.categoryForPrimary(in: ctx)
                var marks: [String: EstimatedCategory] = [:]
                for t in try Self.uncategorised(in: ctx) {
                    let q = PayeeQuery(name: t.name ?? "", merchantName: t.merchantName)
                    guard let e = answers[q], primaries[e.categoryKey] != nil, let id = t.id else { continue }
                    t.category = e.categoryKey
                    marks[id] = EstimatedCategory(categoryKey: e.categoryKey, confidence: e.confidence, source: e.source)
                    count += 1
                }
                if !marks.isEmpty { try store.update { s in s.estimates.merge(marks) { _, new in new } } }
                if ctx.hasChanges { try ctx.save() }
            } catch {
                ctx.rollback()
                failure = error
            }
        }
        if let failure { throw failure }
        return count
    }

    // ── Both ──────────────────────────────────────────────────────────

    /// Steps 1–2 now, step 3 on a detached utility task. Never throws: a
    /// failure here must not fail the sync that landed the data.
    func run(newTransactionIds: Set<String>) {
        guard let outcome = try? categoriseLocally(newTransactionIds: newTransactionIds),
              !outcome.remoteCandidates.isEmpty else { return }
        let queries = outcome.remoteCandidates
        Task.detached(priority: .utility) { [self] in
            await categoriseRemotely(queries)
        }
    }

    // ── Helpers ───────────────────────────────────────────────────────

    private func makeContext() -> NSManagedObjectContext {
        let ctx = container.newBackgroundContext()
        ctx.mergePolicy = NSMergeByPropertyObjectTrumpMergePolicy
        ctx.transactionAuthor = "auto-categoriser"
        return ctx
    }

    /// No user category, no provider category, not split.
    static func uncategorised(in ctx: NSManagedObjectContext) throws -> [CDTransaction] {
        let request = NSFetchRequest<CDTransaction>(entityName: "CDTransaction")
        request.predicate = NSPredicate(format: "userCategory == nil AND (category == nil OR category == '') AND splits.@count == 0")
        request.returnsObjectsAsFaults = false
        return try ctx.fetch(request)
    }
}

/// Runs the `AutoCategoriser` after every successful ledger write — wrap it
/// outside `CategorySeedingLedger` so the default categories exist first.
/// Transactions the snapshot brought that weren't in the store before are the
/// "new" ones rules apply to. Categorising never fails the sync.
final class AutoCategorisingLedger: LedgerSyncing {
    private let base: LedgerSyncing
    private let container: NSPersistentContainer
    let categoriser: AutoCategoriser

    init(_ base: LedgerSyncing, container: NSPersistentContainer, categoriser: AutoCategoriser) {
        self.base = base
        self.container = container
        self.categoriser = categoriser
    }

    func apply(_ snapshot: BankSnapshot, connectionId: String) throws -> LedgerSyncResult {
        let incoming = Set(snapshot.accounts.flatMap { $0.transactions.map(\.id) }.filter { !$0.isEmpty })
        let existing = (try? existingIds(incoming)) ?? incoming
        let result = try base.apply(snapshot, connectionId: connectionId)
        categoriser.run(newTransactionIds: incoming.subtracting(existing))
        return result
    }

    private func existingIds(_ ids: Set<String>) throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let ctx = container.newBackgroundContext()
        var out = Set<String>()
        var failure: Error?
        ctx.performAndWait {
            do {
                out = Set(try LedgerFetch.all(CDTransaction.self, "CDTransaction", ids: Array(ids), in: ctx).compactMap(\.id))
            } catch { failure = error }
        }
        if let failure { throw failure }
        return out
    }
}
