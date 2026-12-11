import CoreData
import Foundation

struct StandaloneOpResult: Equatable {
    var mutated = 0
    /// Op ids now recorded as applied (this call only).
    var applied: [String] = []
    /// Op ids that can't apply yet (a missing transaction or person).
    var deferred: [String] = []
}

/// Applies the phone's own outbox ops on device in standalone mode, where no
/// Mac will. Registered as `CompanionStore.standaloneOpApplier`.
protocol StandaloneOpApplying: AnyObject {
    func apply(_ ops: [CompanionOp]) throws -> StandaloneOpResult
}

/// A port of web/lib/companion/ops.ts `applyOps` for `addPerson`, `splitBill`
/// and `recordSettlement`, with the same semantics:
///  - an op id is recorded (and so reported in `Summary.appliedOpIds`) only
///    once its effect is in place — it wrote, or what it asked for is already
///    true (a person who exists, an inflow already recorded as a payback);
///  - an op that can't apply yet is deferred, never an error;
///  - a recorded id is never applied twice (replay-safe);
///  - ops apply in the order the user made them (`ts`).
///
/// People / expenses / settlements go to the `SharedLedgerStoring` (device-
/// local JSON); the reporting overlay — the split rows that move the fronted
/// part of a bill into Reimbursable, and a payback's category — goes to Core
/// Data, where spend is computed. Core Data saves first, then the JSON.
final class StandaloneOpApplier: StandaloneOpApplying {
    private let context: NSManagedObjectContext
    /// Shared with the summary provider; the data eraser resets it in place.
    let store: SharedLedgerStoring

    init(context: NSManagedObjectContext, store: SharedLedgerStoring) {
        self.context = context
        self.store = store
    }

    static func newId(_ prefix: String) -> String { "\(prefix)_\(UUID().uuidString.lowercased().prefix(8))" }

    /// JS `Math.round(x * 100) / 100`.
    static func round2(_ x: Double) -> Double { Double(WebCompat.jsRound(x * 100)) / 100 }

    func apply(_ ops: [CompanionOp]) throws -> StandaloneOpResult {
        var state = store.load()
        var result = StandaloneOpResult()
        var already = Set(state.appliedOpIds)
        var seen = Set<String>()

        var thrown: Error?
        context.performAndWait {
            do {
                for op in Self.inUserOrder(ops) {
                    guard seen.insert(op.id).inserted, !already.contains(op.id) else { continue }
                    if try applyOne(op, &state, &result) {
                        result.applied.append(op.id)
                        already.insert(op.id)
                    } else {
                        result.deferred.append(op.id)
                    }
                }
                if context.hasChanges { try context.save() }
            } catch {
                context.rollback()
                thrown = error
            }
        }
        if let thrown { throw thrown }
        guard !result.applied.isEmpty else { return result }
        state.appliedOpIds = Array((state.appliedOpIds + result.applied).suffix(SharedLedgerState.appliedCap))
        try store.save(state)
        return result
    }

    /// Stable sort by `ts`: the order the user made the edits.
    static func inUserOrder(_ ops: [CompanionOp]) -> [CompanionOp] {
        func ts(_ op: CompanionOp) -> Int {
            switch op {
            case .addPerson(let o): return o.ts
            case .splitBill(let o): return o.ts
            case .recordSettlement(let o): return o.ts
            }
        }
        return ops.enumerated()
            .sorted { l, r in ts(l.element) != ts(r.element) ? ts(l.element) < ts(r.element) : l.offset < r.offset }
            .map(\.element)
    }

    // ── One op (on the context's queue) ──────────────────────────────

    private func applyOne(_ op: CompanionOp, _ state: inout SharedLedgerState, _ result: inout StandaloneOpResult) throws -> Bool {
        switch op {
        case .addPerson(let o): return addPerson(o, &state, &result)
        case .splitBill(let o): return try splitBill(o, &state, &result)
        case .recordSettlement(let o): return try recordSettlement(o, &state, &result)
        }
    }

    private func who(_ id: String, _ state: SharedLedgerState) -> String { state.personAliases[id] ?? id }

    private func personExists(_ id: String, _ state: SharedLedgerState) -> Bool {
        state.people.contains { $0.id == id }
    }

    private func addPerson(_ o: CompanionOp.AddPerson, _ state: inout SharedLedgerState, _ result: inout StandaloneOpResult) -> Bool {
        if personExists(o.personId, state) { return true }
        let name = o.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let handle = o.handle?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Names are unique ignoring case: "maya" is the Maya you already have.
        if let i = state.people.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            state.personAliases[o.personId] = state.people[i].id
            if let handle, !handle.isEmpty, (state.people[i].handle ?? "").isEmpty { state.people[i].handle = handle }
            return true
        }
        state.people.append(.init(id: o.personId, name: name, handle: (handle?.isEmpty ?? true) ? nil : handle,
                                  color: o.color, archived: false, createdAt: o.ts))
        result.mutated += 1
        return true
    }

    private func splitBill(_ o: CompanionOp.SplitBill, _ state: inout SharedLedgerState, _ result: inout StandaloneOpResult) throws -> Bool {
        guard let txn = try EditFetch.first(CDTransaction.self, id: o.txnId, in: context) else { return false }
        // Every person must exist, or the split waits whole.
        let resolved = o.shares.map { (personId: who($0.personId, state), cents: $0.cents) }
        guard resolved.allSatisfy({ personExists($0.personId, state) }) else { return false }

        let reimbursable = try DefaultCategories.ensureReimbursable(in: context)
        let sign: Double = txn.amount < 0 ? -1 : 1
        let shares = resolved.map { (personId: $0.personId, amount: Double($0.cents) / 100 * sign) }
        let owed = shares.reduce(0) { $0 + $1.amount }
        let basis = o.basisCents.map { Double(abs($0)) / 100 * sign } ?? txn.amount
        let myShare = Self.round2(basis - owed)

        state.expenses.removeAll { $0.transactionId == o.txnId }
        for s in (txn.splits as? Set<CDTransactionSplit>) ?? [] { context.delete(s) }

        let note = o.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        state.expenses.append(.init(
            id: Self.newId("shexp"), transactionId: o.txnId, myShare: myShare,
            note: (note?.isEmpty ?? true) ? nil : note, itemsJson: o.itemsJson, createdAt: o.ts,
            shares: shares.map { .init(id: Self.newId("share"), personId: $0.personId, amount: $0.amount) }))

        // The overlay reconciles to the TRANSACTION, never the basis.
        let scale = abs(basis) > 0.004 ? txn.amount / basis : 1
        let myOverlay = Self.round2(myShare * scale)
        let owedOverlay = Self.round2(txn.amount - myOverlay)
        if abs(myOverlay) >= 0.005 {
            addSplit(txn, category: txn.userCategory, amount: myOverlay, note: "Your share")
        }
        addSplit(txn, category: reimbursable, amount: owedOverlay,
                 note: "Owed by \(shares.count) \(shares.count == 1 ? "person" : "people")")
        result.mutated += 1
        return true
    }

    private func addSplit(_ txn: CDTransaction, category: CDCategory?, amount: Double, note: String) {
        let s = CDTransactionSplit(context: context)
        s.id = Self.newId("split")
        s.transaction = txn
        s.category = category
        s.amount = amount
        s.note = note
    }

    private func recordSettlement(_ o: CompanionOp.RecordSettlement, _ state: inout SharedLedgerState, _ result: inout StandaloneOpResult) throws -> Bool {
        let personId = who(o.personId, state)
        guard personExists(personId, state) else { return false }
        // One repayment per inflow.
        if let t = o.txnId, state.settlements.contains(where: { $0.transactionId == t }) { return true }
        let reimbursable = try DefaultCategories.ensureReimbursable(in: context)
        let day = Date(timeIntervalSince1970: TimeInterval(o.ts))
        state.settlements.append(.init(
            id: Self.newId("settle"), personId: personId, transactionId: o.txnId,
            amount: Double(o.cents) / 100, date: Self.utcDay(day), createdAt: o.ts))
        if let t = o.txnId, let txn = try EditFetch.first(CDTransaction.self, id: t, in: context) {
            txn.userCategory = reimbursable
            txn.reviewed = true
        }
        result.mutated += 1
        return true
    }

    static func utcDay(_ d: Date) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
}
