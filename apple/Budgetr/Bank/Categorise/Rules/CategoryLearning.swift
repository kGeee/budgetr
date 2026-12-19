import CoreData
import Foundation

/// What to offer after the user puts a transaction in a category: "Tag the 7
/// other Blue Bottle transactions as Food & Drink too?"
struct CategorySuggestion: Equatable {
    let transactionId: String
    /// The key the rule would be made under (`CategoryRuleKey`).
    let payeeKey: String
    /// "Blue Bottle".
    let displayName: String
    let categoryId: String
    /// Other transactions with this payee that the user has NOT categorised
    /// themselves and that aren't already settled in `categoryId`:
    /// uncategorised, estimated ("Suggested"), or put elsewhere by the bank.
    let matchingIds: [String]
    /// Other transactions with this payee that the user explicitly put in a
    /// different category. Left alone unless they opt in.
    let userDecidedIds: [String]
    /// The rule already saved under `payeeKey`, if any.
    let existingRule: CategoryRule?

    var otherCount: Int { matchingIds.count }
    var userDecidedCount: Int { userDecidedIds.count }

    /// Nothing to ask when there is nothing to tag and the rule already says so.
    var shouldPrompt: Bool { !(matchingIds.isEmpty && existingRule?.categoryId == categoryId) }

    func rule(at date: Date, source: CategoryRule.Source = .learned) -> CategoryRule {
        CategoryRule(payeeKey: payeeKey, categoryId: categoryId, createdAt: date, source: source)
    }
}

/// The three answers to the prompt.
enum CategoryLearningChoice: Equatable {
    /// Save the rule and tag the matching existing transactions.
    case ruleAndExisting
    /// Save the rule; existing transactions stay as they are.
    case ruleOnly
    /// No rule, nothing else changes.
    case justThisOne
}

/// The categoriser that learns from the user (standalone mode).
///
/// Rules live in a `CategoryRuleStoring` (device-local JSON). Assigning a
/// rule's category writes the transaction's user override
/// (`CDTransaction.userCategory`) — the rule is the user's decision, made once
/// for many transactions — so it reaches the Summary the same way a manual
/// pick does. Estimates are different; see `AutoCategoriser`.
///
/// Construction: over the context the screens edit through (the app's view
/// context; tests an in-memory controller's). Every Core Data call runs inside
/// `performAndWait` on that context.
final class CategoryLearning {
    private let context: NSManagedObjectContext
    let store: CategoryRuleStoring
    private let table: BundledMerchantTable
    private let now: () -> Date

    init(context: NSManagedObjectContext, store: CategoryRuleStoring,
         table: BundledMerchantTable = .shared, now: @escaping () -> Date = Date.init) {
        self.context = context
        self.store = store
        self.table = table
        self.now = now
    }

    // ── The prompt ────────────────────────────────────────────────────

    /// What to offer after the user set `categoryId` on `transactionId`.
    /// nil when no rule can be made for its payee (no meaningful name, or a
    /// person-to-person payee that names nobody) or the transaction is gone.
    func suggestion(afterSetting categoryId: String, on transactionId: String) throws -> CategorySuggestion? {
        try read { ctx in
            guard let t = try EditFetch.first(CDTransaction.self, id: transactionId, in: ctx),
                  let ownKey = CategoryRuleKey.make(name: t.name ?? "", merchantName: t.merchantName, table: table)
            else { return nil }
            // A saved rule that already covers this payee is the one to keep or
            // change, rather than a second, narrower rule beside it.
            let saved = store.load().rules
            let covering = UserRuleMatcher(rules: saved).rule(for: PayeeQuery(name: t.name ?? "", merchantName: t.merchantName))
            let ruleKey = covering?.payeeKey ?? ownKey
            let rule = CategoryRule(payeeKey: ruleKey, categoryId: categoryId, createdAt: now(), source: .learned)
            let split = try candidates(for: rule, in: ctx, excluding: transactionId)
            return CategorySuggestion(
                transactionId: transactionId, payeeKey: ruleKey, displayName: CategoryRuleKey.displayName(ruleKey),
                categoryId: categoryId,
                matchingIds: split.matching.compactMap(\.id).sorted(),
                userDecidedIds: split.userDecided.compactMap(\.id).sorted(),
                existingRule: saved.first { $0.payeeKey == ruleKey })
        }
    }

    /// Acts on the user's answer. Returns how many existing transactions were
    /// re-categorised.
    @discardableResult
    func apply(_ suggestion: CategorySuggestion, choice: CategoryLearningChoice, includeUserDecided: Bool = false) throws -> Int {
        switch choice {
        case .justThisOne: return 0
        case .ruleOnly: return try apply(suggestion.rule(at: now()), toExisting: false)
        case .ruleAndExisting:
            return try apply(suggestion.rule(at: now()), toExisting: true, includeUserDecided: includeUserDecided)
        }
    }

    /// Saves `rule` (replacing any rule under the same key) and, when
    /// `toExisting`, sets its category on every matching transaction the user
    /// hasn't categorised themselves — plus, with `includeUserDecided`, the
    /// ones they put elsewhere — in one save. Returns how many changed.
    @discardableResult
    func apply(_ rule: CategoryRule, toExisting: Bool, includeUserDecided: Bool = false) throws -> Int {
        guard !rule.payeeKey.isEmpty else { return 0 }
        try store.update { s in
            s.rules.removeAll { $0.payeeKey == rule.payeeKey }
            s.rules.append(rule)
        }
        guard toExisting else { return 0 }
        let changedIds: [String] = try write { ctx in
            guard let category = try EditFetch.first(CDCategory.self, id: rule.categoryId, in: ctx) else {
                throw LedgerEditError.notFound(rule.categoryId)
            }
            let split = try candidates(for: rule, in: ctx, excluding: nil)
            let targets = split.matching + (includeUserDecided ? split.userDecided : [])
            for t in targets where t.userCategory?.objectID != category.objectID { t.userCategory = category }
            return targets.compactMap(\.id)
        }
        try forgetEstimates(changedIds)
        return changedIds.count
    }

    // ── Rule management ───────────────────────────────────────────────

    /// Newest first.
    func rules() -> [CategoryRule] { store.load().rules.reversed() }

    /// Points a rule at another category. Past transactions keep what they have.
    func changeRule(payeeKey: String, to categoryId: String) throws {
        try store.update { s in
            guard let i = s.rules.firstIndex(where: { $0.payeeKey == payeeKey }) else { return }
            s.rules[i].categoryId = categoryId
            s.rules[i].source = .manual
        }
    }

    /// Removes a rule. Transactions it already categorised keep their category.
    func deleteRule(payeeKey: String) throws {
        try store.update { s in s.rules.removeAll { $0.payeeKey == payeeKey } }
    }

    // ── Estimates ("Suggested") ───────────────────────────────────────

    /// The estimate behind a transaction's category, while it is still only an
    /// estimate: no user category, and the provider-category field still holds
    /// what the auto-categoriser wrote. nil once the user confirms or changes it.
    func estimate(for transactionId: String) -> EstimatedCategory? {
        guard let e = store.load().estimates[transactionId] else { return nil }
        let live: Bool = (try? read { ctx in
            guard let t = try EditFetch.first(CDTransaction.self, id: transactionId, in: ctx) else { return false }
            return t.userCategory == nil && t.category == e.categoryKey
        }) ?? false
        return live ? e : nil
    }

    /// Every transaction whose category is still only an estimate.
    func suggestedTransactionIds() -> Set<String> {
        let estimates = store.load().estimates
        guard !estimates.isEmpty else { return [] }
        return (try? read { ctx in
            let rows = try LedgerFetch.all(CDTransaction.self, "CDTransaction", ids: Array(estimates.keys), in: ctx)
            return Set(rows.compactMap { t -> String? in
                guard let id = t.id, t.userCategory == nil, t.category == estimates[id]?.categoryKey else { return nil }
                return id
            })
        }) ?? []
    }

    /// Drops "Suggested" markers that no longer describe their transaction.
    func pruneEstimates() throws {
        let live = suggestedTransactionIds()
        try store.update { s in s.estimates = s.estimates.filter { live.contains($0.key) } }
    }

    private func forgetEstimates(_ ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try store.update { s in for id in ids { s.estimates[id] = nil } }
    }

    // ── Matching ──────────────────────────────────────────────────────

    private struct Candidates {
        var matching: [CDTransaction] = []
        var userDecided: [CDTransaction] = []
    }

    /// Transactions `rule` covers, split by whether the user categorised them.
    /// Ones already settled in the rule's category (by the user, the bank or an
    /// earlier rule) are in neither list; estimated ones always count, since a
    /// suggestion isn't settled.
    private func candidates(for rule: CategoryRule, in ctx: NSManagedObjectContext, excluding: String?) throws -> Candidates {
        let matcher = UserRuleMatcher(rules: [rule])
        let primaries = try CategoryLearning.categoryForPrimary(in: ctx)
        let estimates = store.load().estimates
        var keyCache: [String: Bool] = [:]
        var out = Candidates()
        let request = NSFetchRequest<CDTransaction>(entityName: "CDTransaction")
        request.returnsObjectsAsFaults = false
        for t in try ctx.fetch(request) {
            guard let id = t.id, id != excluding else { continue }
            let name = t.name ?? "", merchant = t.merchantName
            let cacheKey = name + "\u{1F}" + (merchant ?? "")
            let covered = keyCache[cacheKey] ?? {
                let hit = matcher.rule(for: PayeeQuery(name: name, merchantName: merchant)) != nil
                keyCache[cacheKey] = hit
                return hit
            }()
            guard covered else { continue }
            if let user = t.userCategory?.id {
                if user != rule.categoryId { out.userDecided.append(t) }
                continue
            }
            let estimated = estimates[id].map { $0.categoryKey == t.category } ?? false
            let effective = t.category.flatMap { primaries[$0] }
            if estimated || effective != rule.categoryId { out.matching.append(t) }
        }
        return out
    }

    /// `plaidPrimary` → category id, the lowest id winning as in SummaryBuilder.
    static func categoryForPrimary(in ctx: NSManagedObjectContext) throws -> [String: String] {
        var out: [String: String] = [:]
        for c in try EditFetch.all(CDCategory.self, in: ctx) {
            guard let p = c.plaidPrimary, let id = c.id else { continue }
            if let existing = out[p], existing <= id { continue }
            out[p] = id
        }
        return out
    }

    // ── Context plumbing ──────────────────────────────────────────────

    private func read<R>(_ body: (NSManagedObjectContext) throws -> R) throws -> R {
        var result: Result<R, Error>!
        context.performAndWait { result = Result { try body(context) } }
        return try result.get()
    }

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
}
