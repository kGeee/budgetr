import CoreData
import Foundation

// Shared expenses in the on-device Summary (standalone mode): people and their
// balances, the bills split with them, and the inflows that look like
// paybacks — the same three blocks a Mac publishes, from the device-local
// `SharedLedgerState` plus the Core Data ledger.
//
// Ports web/lib/sharing.ts (`getPeopleBalances`, `getSharedExpenses`,
// `suggestSettlements`), the read-model.ts mapping, and build-summary.ts's
// sorting and caps. Kept apart from SummaryBuilder.swift so the parity-pinned
// builder is untouched: `StandaloneSummaryProvider` wraps any builder and
// fills these fields in afterwards.

extension SummaryBuilder {
    enum SharedLimits {
        static let maxPeople = 32
        static let maxShared = 40
        static let maxSettleSuggestions = 10
        /// read-model.ts: `getSharedExpenses({ limit: 40 })`, `suggestSettlements(10)`.
        static let sharedQueryLimit = 40
        static let suggestQueryLimit = 10
        /// sharing.ts: candidate inflows considered.
        static let inflowWindow = 400
        static let confidenceFloor = 2
    }

    /// sharing.ts `PersonBalance`.
    struct PersonBalance: Equatable {
        var id: String
        var name: String
        var handle: String?
        var color: String?
        var archived: Bool
        var owed: Double
        var settled: Double
        /// owed − settled, to the cent. Positive = they owe you.
        var balance: Double
        var expenseCount: Int
    }

    /// sharing.ts `getPeopleBalances`: every person (archived too), archived
    /// last, then by name ignoring case.
    static func peopleBalances(_ state: SharedLedgerState) -> [PersonBalance] {
        var owed: [String: Double] = [:], count: [String: Int] = [:], settled: [String: Double] = [:]
        for e in state.expenses {
            for s in e.shares {
                owed[s.personId, default: 0] += abs(s.amount)
                count[s.personId, default: 0] += 1
            }
        }
        for s in state.settlements { settled[s.personId, default: 0] += s.amount }
        return state.people
            .sorted { a, b in
                if a.archived != b.archived { return !a.archived }
                return a.name.lowercased() < b.name.lowercased()
            }
            .map { p in
                let o = owed[p.id] ?? 0, s = settled[p.id] ?? 0
                return PersonBalance(id: p.id, name: p.name, handle: p.handle, color: p.color, archived: p.archived,
                                     owed: o, settled: s, balance: StandaloneOpApplier.round2(o - s),
                                     expenseCount: count[p.id] ?? 0)
            }
    }

    /// read-model.ts people → build-summary.ts (|cents| desc, then id; ≤ 32).
    static func summaryPeople(_ state: SharedLedgerState) -> [Summary.Person] {
        let visible = peopleBalances(state).filter { !$0.archived || abs($0.balance) > 0.005 }
        let people: [Summary.Person] = visible.map(summaryPerson)
        let sorted = people.sorted { l, r in
            let a = abs(l.cents), b = abs(r.cents)
            return a != b ? a > b : l.id < r.id
        }
        return Array(sorted.prefix(SharedLimits.maxPeople))
    }

    private static func summaryPerson(_ p: PersonBalance) -> Summary.Person {
        let handle = p.handle?.trimmingCharacters(in: .whitespacesAndNewlines)
        let color: String? = (p.color?.isEmpty ?? true) ? nil : p.color
        return Summary.Person(id: p.id, name: p.name, color: color,
                              cents: WebCompat.cents(p.balance), openCount: max(0, p.expenseCount),
                              lastSettledAt: nil, handle: (handle?.isEmpty ?? true) ? nil : handle)
    }

    /// sharing.ts `getSharedExpenses({limit: 40})` → read-model.ts → build-summary.ts.
    /// An expense whose transaction is gone drops (the web's JOIN); so does a
    /// share whose person is gone.
    static func summaryShared(_ state: SharedLedgerState, ledger: SummaryLedger) -> [Summary.SharedExpense] {
        let txns = Dictionary(ledger.transactions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let names = Dictionary(state.people.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        // ORDER BY t.date DESC, se.rowid DESC
        let rows = state.expenses.enumerated()
            .compactMap { i, e in txns[e.transactionId].map { (i, e, $0) } }
            .sorted { l, r in l.2.date != r.2.date ? l.2.date > r.2.date : l.0 > r.0 }
            .prefix(SharedLimits.sharedQueryLimit)
        return rows
            .compactMap { _, e, t -> Summary.SharedExpense? in
                guard let ts = WebCompat.dayToUnix(t.date) else { return nil }
                return Summary.SharedExpense(
                    id: e.id, txnId: e.transactionId, ts: ts,
                    merchant: TransactionNames.clean(name: t.merchantName ?? t.name, merchantName: nil),
                    cents: WebCompat.cents(abs(t.amount)), myCents: WebCompat.cents(abs(e.myShare)),
                    shares: e.shares.filter { names[$0.personId] != nil }
                        .map { .init(personId: $0.personId, cents: WebCompat.cents(abs($0.amount))) },
                    itemized: e.itemsJson != nil,
                    note: nil)
            }
            .sorted { $0.ts != $1.ts ? $0.ts > $1.ts : $0.id < $1.id }
            .prefix(SharedLimits.maxShared)
            .map { $0 }
    }

    /// sharing.ts `SettlementSuggestion`, before the wire mapping.
    struct SettleCandidate: Equatable {
        var txnId: String
        var date: String
        var amount: Double
        var personId: String
        var reason: String
        var score: Int
    }

    private static let settlementRail = try! NSRegularExpression(
        pattern: #"venmo|zelle|cash\s?app|apple\s?cash|paypal|square cash"#, options: [.caseInsensitive])

    /// sharing.ts `nameTokens`.
    static func nameTokens(_ name: String) -> [String] {
        name.lowercased()
            .split(whereSeparator: { !(("a"..."z").contains($0) || ("0"..."9").contains($0)) })
            .map(String.init)
            .filter { $0.count >= 3 }
    }

    /// sharing.ts `suggestSettlements(limit)`: payment-rail inflows not yet
    /// recorded, matched or dismissed, scored against everyone who owes you.
    static func suggestSettlements(_ state: SharedLedgerState, ledger: SummaryLedger,
                                   limit: Int = SharedLimits.suggestQueryLimit) -> [SettleCandidate] {
        let balances = peopleBalances(state).filter { $0.balance > 0.01 }
        guard !balances.isEmpty else { return [] }

        let settledTxns = Set(state.settlements.compactMap(\.transactionId))
        var matched = Set<String>()
        for m in ledger.matches where m.status == "confirmed" {
            if let a = m.txnA { matched.insert(a) }
            if let b = m.txnB { matched.insert(b) }
        }
        let dismissed = Set(ledger.dismissed.filter { $0.snoozeUntil == nil }.map(\.alertKey))
        let inflows = ledger.transactions
            .filter { $0.amount < 0 && !$0.pending && !settledTxns.contains($0.id) && !matched.contains($0.id)
                && !dismissed.contains("settle:\($0.id)") }
            .sorted { $0.date != $1.date ? $0.date > $1.date : $0.id > $1.id }
            .prefix(SharedLimits.inflowWindow)

        let dates = Dictionary(ledger.transactions.map { ($0.id, $0.date) }, uniquingKeysWith: { a, _ in a })
        var shareAmounts: [String: [Double]] = [:], shareDates: [String: [String]] = [:]
        for e in state.expenses {
            guard let d = dates[e.transactionId] else { continue }
            for s in e.shares {
                shareAmounts[s.personId, default: []].append(abs(s.amount))
                shareDates[s.personId, default: []].append(d)
            }
        }

        var out: [SettleCandidate] = []
        for txn in inflows {
            let haystack = "\(txn.name) \(txn.merchantName ?? "")"
            let range = NSRange(location: 0, length: (haystack as NSString).length)
            guard settlementRail.firstMatch(in: haystack, range: range) != nil else { continue }
            let lower = haystack.lowercased()
            let paid = abs(txn.amount)

            var best: SettleCandidate?
            for person in balances {
                var reasons: [String] = []
                var score = 0
                let tokens = nameTokens(person.name)
                if !tokens.isEmpty && tokens.contains(where: { lower.contains($0) }) {
                    score += 3
                    reasons.append("\(person.name) is named on the payment")
                }
                if let raw = person.handle {
                    let handle = raw.lowercased().hasPrefix("@") ? String(raw.lowercased().dropFirst()) : raw.lowercased()
                    if handle.count >= 3 && lower.contains(handle) {
                        score += 3
                        reasons.append("matches handle \(raw)")
                    }
                }
                if (shareAmounts[person.id] ?? []).contains(where: { abs($0 - paid) < 0.01 }) {
                    score += 3
                    reasons.append("exactly matches a share they owe")
                } else if paid <= person.balance + 0.01 {
                    score += 1
                    reasons.append("fits within their outstanding balance")
                }
                if (shareDates[person.id] ?? []).contains(where: { $0 <= txn.date }) { score += 1 }

                if score > (best?.score ?? 0) {
                    best = SettleCandidate(txnId: txn.id, date: txn.date, amount: paid, personId: person.id,
                                           reason: reasons.joined(separator: " · "), score: score)
                }
            }
            if let best, best.score >= SharedLimits.confidenceFloor { out.append(best) }
            if out.count >= limit { break }
        }
        return out.sorted { $0.score != $1.score ? $0.score > $1.score : $0.date > $1.date }
    }

    /// read-model.ts settleSuggestions → build-summary.ts (ts desc, txnId; ≤ 10).
    static func summarySettleSuggestions(_ state: SharedLedgerState, ledger: SummaryLedger) -> [Summary.SettleSuggestion] {
        suggestSettlements(state, ledger: ledger)
            .compactMap { sg -> Summary.SettleSuggestion? in
                guard let ts = WebCompat.dayToUnix(sg.date) else { return nil }
                return .init(txnId: sg.txnId, personId: sg.personId, ts: ts, cents: WebCompat.cents(sg.amount), detail: sg.reason)
            }
            .sorted { $0.ts != $1.ts ? $0.ts > $1.ts : $0.txnId < $1.txnId }
            .prefix(SharedLimits.maxSettleSuggestions)
            .map { $0 }
    }

    /// build-summary.ts: `appliedOpIds.slice(-MAX_APPLIED_OP_IDS)`.
    static func summaryAppliedOpIds(_ state: SharedLedgerState) -> [String] {
        Array(state.appliedOpIds.suffix(Limits.maxAppliedOpIds))
    }

    /// Fills the shared blocks and applied-op ids into a summary built from
    /// the same ledger.
    static func withShared(_ summary: Summary, state: SharedLedgerState, ledger: SummaryLedger) -> Summary {
        var s = summary
        s.appliedOpIds = summaryAppliedOpIds(state)
        s.people = summaryPeople(state)
        s.shared = summaryShared(state, ledger: ledger)
        s.settleSuggestions = summarySettleSuggestions(state, ledger: ledger)
        return s
    }
}

/// The standalone `SummaryProviding`: the registered builder's summary with
/// shared expenses and applied-op ids filled in. With nothing shared it adds
/// only the applied ids and skips the second ledger read.
final class StandaloneSummaryProvider: SummaryProviding {
    let base: SummaryProviding
    private let context: NSManagedObjectContext
    private let store: SharedLedgerStoring

    init(base: SummaryProviding, context: NSManagedObjectContext, store: SharedLedgerStoring) {
        self.base = base
        self.context = context
        self.store = store
    }

    func buildSummary(asOf: Date) throws -> Summary {
        var summary = try base.buildSummary(asOf: asOf)
        let state = store.load()
        guard !state.isEmpty else {
            summary.appliedOpIds = SummaryBuilder.summaryAppliedOpIds(state)
            return summary
        }
        var ledger = SummaryLedger()
        var readError: Error?
        context.performAndWait {
            do { ledger = try SummaryLedger.read(from: context) } catch { readError = error }
        }
        if let readError { throw readError }
        return SummaryBuilder.withShared(summary, state: state, ledger: ledger)
    }
}
