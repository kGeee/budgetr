import CoreData
import Foundation

/// Builds the phone's `Summary` from the on-device Core Data ledger — the same
/// figures a Mac would publish from the same rows.
///
/// A line-for-line port of web/lib/companion/read-model.ts `buildReadModel`
/// (and the web/lib/queries/core.ts queries it calls) followed by
/// packages/core/src/build-summary.ts `buildSummary`. Parity is pinned by
/// apple/Tests/Fixtures/ledger.json → summary.json, which the web's real
/// pipeline produced (SummaryBuilderParityTests).
///
/// Time zone: the web judges "today", the budget month, the 30/92/120-day
/// windows and the `ledger` window in UTC (SQLite's `'now'`, `toISOString`,
/// `Date.UTC`), and stamps every day at 00:00 UTC. Production therefore uses
/// UTC too, so a phone and a Mac agree on which month a budget is in. The zone
/// is injectable; day stamps on the wire stay UTC whatever it is.
///
/// Produced elsewhere: recaps here only when `includeRecaps` is set
/// (SummaryBuilder+Recap.swift; the standalone phone turns it on); appliedOpIds,
/// people, shared and settleSuggestions are left empty by this builder and
/// filled in by `StandaloneSummaryProvider` (SummaryBuilder+Shared.swift),
/// which wraps it in standalone mode.
///
/// Not produced on the phone (yet): receipt scans (nil), manual and
/// imported-trade holdings (not in the Core Data model), live prices for
/// off-Plaid positions, and option strategies (the Swift `Summary` has no
/// field for them).
final class SummaryBuilder: SummaryProviding {
    /// `@budgetr/core` contract constants.
    enum Limits {
        static let summaryVersion = SummaryContract.version
        static let outboxVersion = 3
        static let maxAppliedOpIds = 200
        static let maxRecentTxns = 40
        static let maxLedgerTxns = 1200
        static let maxSparkPoints = 92
        static let maxSectorSlices = 10
        static let maxCategories = 96
        /// read-model.ts: `getRecentTransactions(40)`, `getDailySpend(92)`.
        static let recentQueryLimit = 40
        static let dailySpendDays = 92
    }

    private let context: NSManagedObjectContext
    private let timeZone: TimeZone
    private let includePending: Bool
    private let countUncategorized: Bool
    /// Add year / quarter recaps, as the web's sync engine does (SummaryBuilder+Recap).
    var includeRecaps = false

    /// - Parameters:
    ///   - context: read on its own queue (`performAndWait`), so the view
    ///     context or a background context both work.
    ///   - timeZone: the zone "today" is judged in. UTC to match the web; the
    ///     standalone app passes the phone's own zone.
    ///   - includePending: the web's "count pending transactions" preference
    ///     (off by default there, and the phone has no setting for it yet).
    ///   - countUncategorized: count money out with no category as spending
    ///     in the daily-spend series. Off matches the web exactly (Plaid always
    ///     supplies a category there). The standalone phone turns it on,
    ///     because SimpleFIN supplies none and spend would otherwise read $0
    ///     until every transaction is tagged. Budgets are unaffected.
    init(context: NSManagedObjectContext, timeZone: TimeZone = TimeZone(identifier: "UTC")!,
         includePending: Bool = false, countUncategorized: Bool = false) {
        self.context = context
        self.timeZone = timeZone
        self.includePending = includePending
        self.countUncategorized = countUncategorized
    }

    convenience init(persistence: PersistenceController, timeZone: TimeZone = TimeZone(identifier: "UTC")!,
                     countUncategorized: Bool = false) {
        self.init(context: persistence.container.viewContext, timeZone: timeZone, countUncategorized: countUncategorized)
    }

    func buildSummary(asOf: Date) throws -> Summary {
        var ledger = SummaryLedger()
        var readError: Error?
        context.performAndWait {
            do { ledger = try SummaryLedger.read(from: context) } catch { readError = error }
        }
        if let readError { throw readError }
        return Self.build(ledger, clock: SummaryClock(now: asOf, timeZone: timeZone),
                          includePending: includePending, countUncategorized: countUncategorized, includeRecaps: includeRecaps)
    }

    // ── The pure part ────────────────────────────────────────────────

    static func build(_ ledger: SummaryLedger, clock: SummaryClock, includePending: Bool = false,
                      countUncategorized: Bool = false, includeRecaps: Bool = false) -> Summary {
        let q = Queries(ledger: ledger, clock: clock, includePending: includePending, countUncategorized: countUncategorized)
        let positions = q.positions()

        let budgets = q.budgets()
        let hasFixed = budgets.contains { $0.isFixed }

        return Summary(
            v: Limits.summaryVersion,
            asOf: clock.unix,
            appliedOpIds: [],
            netWorth: .init(cents: WebCompat.cents(q.netWorthDollars()), spark: spark(q.netWorthSeries())),
            accounts: q.accounts(),
            budgets: budgets,
            recent: q.recent(),
            positions: positions.rows,
            alerts: q.alerts(),
            investments: q.investments(),
            spendByDay: spark(q.dailySpend().map { (WebCompat.dayToUnix($0.date), WebCompat.cents($0.spent)) }),
            categories: q.categories(),
            budgetSpendByDay: spark(q.budgetSpendByDay().map { (WebCompat.dayToUnix($0.date), WebCompat.cents($0.spent)) }),
            flexibleSpendByDay: hasFixed
                ? spark(q.flexibleSpendByDay().map { (WebCompat.dayToUnix($0.date), WebCompat.cents($0.spent)) })
                : nil,
            positionPx: positions.px.isEmpty ? nil : positions.px,
            ledger: q.ledgerTape(),
            people: [],
            shared: [],
            settleSuggestions: [],
            outboxVersion: Limits.outboxVersion,
            recaps: includeRecaps ? q.recaps() : nil)
    }

    /// build-summary.ts `buildSpark`: ascending, one point per day (last
    /// write wins), the newest `MAX_SPARK_POINTS`. Undated rows are dropped.
    static func spark(_ raw: [(Int?, Int)]) -> [Summary.SparkPoint] {
        var byDay: [Int: Int] = [:]
        for (d, c) in raw { if let d { byDay[d] = c } }
        return byDay.keys.sorted().suffix(Limits.maxSparkPoints).map { Summary.SparkPoint(d: $0, cents: byDay[$0]!) }
    }

    /// build-summary.ts `computeBudgetState`.
    static func budgetState(spentCents: Int, limitCents: Int) -> String {
        if limitCents <= 0 { return spentCents > 0 ? "over" : "ok" }
        if spentCents > limitCents { return "over" }
        if spentCents * 100 >= limitCents * 85 { return "warn" }
        return "ok"
    }
}

// ── The web queries, over the plain ledger ───────────────────────────

extension SummaryBuilder {
    struct Queries {
        let ledger: SummaryLedger
        let clock: SummaryClock
        let includePending: Bool
        let countUncategorized: Bool

        private let categoriesById: [String: SummaryLedger.Category]
        private let categoryForPrimary: [String: String]
        private let matched: Set<String>

        init(ledger: SummaryLedger, clock: SummaryClock, includePending: Bool, countUncategorized: Bool = false) {
            self.ledger = ledger
            self.clock = clock
            self.includePending = includePending
            self.countUncategorized = countUncategorized
            var byId: [String: SummaryLedger.Category] = [:]
            var byPrimary: [String: String] = [:]
            for c in ledger.categories {
                byId[c.id] = c
                // `(SELECT c.id FROM categories c WHERE c.plaid_primary = t.category)`
                // takes SQLite's first row; with no rowid here, the lowest id wins.
                if let p = c.plaidPrimary, byPrimary[p] == nil { byPrimary[p] = c.id }
            }
            categoriesById = byId
            categoryForPrimary = byPrimary
            var m = Set<String>()
            for x in ledger.matches where x.status == "confirmed" {
                if let a = x.txnA { m.insert(a) }
                if let b = x.txnB { m.insert(b) }
            }
            matched = m
            spendRows = Self.makeSpendRows(ledger, matched: m, effective: { t in
                if let u = t.userCategoryId { return u }
                return t.plaidCategory.flatMap { byPrimary[$0] }
            })
            let settledMonths = ledger.transactions.filter { !$0.pending }.map { String($0.date.prefix(7)) }
            budgetMonth = settledMonths.contains(clock.month) ? clock.month : (settledMonths.max() ?? clock.month)
        }

        /// core.ts `effectiveCatId`: the user's override, else the category
        /// mapped to the Plaid primary.
        func effectiveCategoryId(_ t: SummaryLedger.Transaction) -> String? {
            if let u = t.userCategoryId { return u }
            return t.plaidCategory.flatMap { categoryForPrimary[$0] }
        }

        /// `settledOnly`.
        private func counts(_ pending: Bool) -> Bool { includePending || !pending }

        // ── spend_rows ───────────────────────────────────────────────

        struct SpendRow { let date: String; let pending: Bool; let amount: Double; let categoryId: String? }

        /// core.ts `spendRowsCte`: unsplit transactions at their effective
        /// category, split ones once per split; confirmed match legs dropped.
        /// No account filter — excluded accounts' spend counts, as on the web.
        let spendRows: [SpendRow]

        /// core.ts `getBudgetMonth`: this month if it has a settled
        /// transaction, else the latest month that does (always settled-only).
        let budgetMonth: String

        private static func makeSpendRows(_ ledger: SummaryLedger, matched: Set<String>,
                                          effective: (SummaryLedger.Transaction) -> String?) -> [SpendRow] {
            ledger.transactions.flatMap { t -> [SpendRow] in
                if matched.contains(t.id) { return [] }
                if t.splits.isEmpty {
                    return [SpendRow(date: t.date, pending: t.pending, amount: t.amount, categoryId: effective(t))]
                }
                return t.splits.map { SpendRow(date: t.date, pending: t.pending, amount: $0.amount, categoryId: $0.categoryId) }
            }
        }

        /// Positive counted spend rows, summed per key in first-seen order.
        private func sumBy<K: Hashable>(_ rows: [SpendRow], key: (SpendRow) -> K?) -> [(K, Double)] {
            var sums: [K: WebCompat.SQLSum] = [:]
            var order: [K] = []
            for r in rows where counts(r.pending) && r.amount > 0 {
                guard let k = key(r) else { continue }
                if sums[k] == nil { sums[k] = WebCompat.SQLSum(); order.append(k) }
                sums[k]!.add(r.amount)
            }
            return order.map { ($0, sums[$0]!.value) }
        }

        // ── Net worth & accounts ─────────────────────────────────────

        /// core.ts `getNetWorth`: SUM per type, liabilities are credit + loan.
        func netWorthDollars() -> Double {
            var byType: [String?: WebCompat.SQLSum] = [:]
            for a in ledger.accounts where !a.excluded {
                guard let b = a.currentBalance else { byType[a.type, default: .init()].add(0); continue }
                byType[a.type, default: .init()].add(b)
            }
            var assets = 0.0, liabilities = 0.0
            // GROUP BY type yields types in BINARY order (NULL first).
            let types = byType.keys.sorted { l, r in
                guard let l else { return r != nil }
                guard let r else { return false }
                return WebCompat.sqlLess(l, r)
            }
            for t in types {
                let total = byType[t]!.value
                if t == "credit" || t == "loan" { liabilities += total } else { assets += total }
            }
            return assets - liabilities
        }

        /// core.ts `getNetWorthSeries` → `forwardFilledTotals` over EVERY
        /// snapshot — excluded accounts included, as on the web.
        func netWorthSeries() -> [(Int?, Int)] {
            Self.forwardFilledTotals(ledger.snapshots).map { (WebCompat.dayToUnix($0.date), WebCompat.cents($0.total)) }
        }

        /// lib/snapshot-series.ts `forwardFilledTotals`.
        static func forwardFilledTotals(_ rows: [SummaryLedger.Snapshot]) -> [(date: String, total: Double)] {
            var lastDate: [String: String] = [:]
            var byDate: [String: [SummaryLedger.Snapshot]] = [:]
            for r in rows {
                if let prev = lastDate[r.accountId], prev >= r.date {} else { lastDate[r.accountId] = r.date }
                byDate[r.date, default: []].append(r)
            }
            // A JS Map: insertion-ordered, a re-set keeps its slot, a delete frees it.
            var order: [String] = []
            var current: [String: Double] = [:]
            var out: [(String, Double)] = []
            for date in byDate.keys.sorted(by: WebCompat.jsLess) {
                for r in byDate[date]! {
                    if current[r.accountId] == nil { order.append(r.accountId) }
                    current[r.accountId] = r.balance
                }
                var total = 0.0
                for id in order {
                    total += current[id]!
                    if lastDate[id] == date { current[id] = nil }
                }
                order.removeAll { current[$0] == nil }
                out.append((date, total))
            }
            return out
        }

        /// read-model.ts accounts → build-summary.ts (sorted by id).
        func accounts() -> [Summary.Account] {
            let kinds: Set<String> = ["depository", "credit", "investment", "loan"]
            return ledger.accounts.filter { !$0.excluded }
                .map { a -> Summary.Account in
                    let type = a.type ?? ""
                    let kind = kinds.contains(type) ? type : "other"
                    let sign = (type == "credit" || type == "loan") ? -1 : 1
                    return .init(id: a.id, name: a.name, kind: kind, cents: sign * WebCompat.cents(a.currentBalance))
                }
                .sorted { WebCompat.jsLess($0.id, $1.id) }
        }

        // ── Budgets ──────────────────────────────────────────────────

        /// Active spending categories, the rows `getBudgetsWithSpend` /
        /// `getEnvelopeBudgets` iterate.
        private var spendingCategories: [SummaryLedger.Category] {
            ledger.categories.filter { !$0.archived && $0.group == "spending" }
        }

        /// `getEnvelopeBudgets().filter(b => b.fixed)` — a fixed flag counts
        /// whenever a budget row exists, even a zero one. A budget still on
        /// automatic is also fixed when its spend keeps landing in one charge
        /// (`detectFixedBudgets`): settled rows from the three complete months
        /// before the budget month.
        private var fixedIds: Set<String> {
            var ids = Set(spendingCategories.filter { $0.budgetAmount != nil && $0.budgetFixed }.map(\.id))
            var limits: [String: Double] = [:]
            for c in spendingCategories where !c.budgetFixed && c.budgetFixedAuto {
                if let amount = c.budgetAmount, amount > 0 { limits[c.id] = amount }
            }
            let charges = spendRows.compactMap { r -> FixedBills.Charge? in
                guard counts(r.pending), r.amount > 0, let id = r.categoryId else { return nil }
                return FixedBills.Charge(categoryId: id, date: r.date, amount: r.amount)
            }
            ids.formUnion(FixedBills.detect(limits: limits, charges: charges, month: budgetMonth))
            return ids
        }

        /// `getBudgetsWithSpend().filter(budget > 0)` → buildSummary budgets.
        /// Spend counts only positive, settled rows: a refund does not net off.
        func budgets() -> [Summary.Budget] {
            let month = budgetMonth
            let spent = Dictionary(uniqueKeysWithValues: sumBy(spendRows.filter { String($0.date.prefix(7)) == month }) { $0.categoryId })
            let fixed = fixedIds
            return spendingCategories
                .compactMap { c -> Summary.Budget? in
                    guard let amount = c.budgetAmount, amount > 0 else { return nil }
                    let spentCents = WebCompat.cents(spent[c.id] ?? 0)
                    let limitCents = WebCompat.cents(amount)
                    return .init(category: c.id, spentCents: spentCents, limitCents: limitCents,
                                 state: SummaryBuilder.budgetState(spentCents: spentCents, limitCents: limitCents),
                                 fixed: fixed.contains(c.id) ? true : nil)
                }
                .sorted { WebCompat.jsLess($0.category, $1.category) }
        }

        /// Budget-month rows whose category is a spending category with a
        /// budget row (`JOIN budgets` — a zero budget still joins).
        private func budgetedMonthRows() -> [SpendRow] {
            let month = budgetMonth
            return spendRows.filter { r in
                guard String(r.date.prefix(7)) == month, let id = r.categoryId, let c = categoriesById[id] else { return false }
                return c.group == "spending" && c.budgetAmount != nil
            }
        }

        /// core.ts `getBudgetSpendByDay`.
        func budgetSpendByDay() -> [(date: String, spent: Double)] {
            sumBy(budgetedMonthRows()) { $0.date }.sorted { WebCompat.sqlLess($0.0, $1.0) }.map { ($0.0, $0.1) }
        }

        /// read-model.ts flexibleByDay: `getBudgetSpendByCategoryDay` minus
        /// fixed categories, summed per day in JS (plain `+`).
        func flexibleSpendByDay() -> [(date: String, spent: Double)] {
            let fixed = fixedIds
            struct Key: Hashable { let cat: String; let date: String }
            let perCatDay = sumBy(budgetedMonthRows()) { r in r.categoryId.map { Key(cat: $0, date: r.date) } }
                .sorted { WebCompat.sqlLess($0.0.date, $1.0.date) }
            var byDay: [String: Double] = [:]
            var order: [String] = []
            for (k, spent) in perCatDay where !fixed.contains(k.cat) {
                if byDay[k.date] == nil { order.append(k.date) }
                byDay[k.date, default: 0] += spent
            }
            return order.sorted(by: WebCompat.jsLess).map { ($0, byDay[$0]!) }
        }

        /// core.ts `getDailySpend(92)`: spending-group categories (archived
        /// ones too), the last 92 days, not limited to budgeted categories.
        func dailySpend() -> [(date: String, spent: Double)] {
            let from = clock.day(offset: -Limits.dailySpendDays)
            let rows = spendRows.filter { r in
                guard r.date >= from else { return false }
                // No category (or a dangling id, which reads as uncategorized).
                guard let c = r.categoryId.flatMap({ categoriesById[$0] }) else { return countUncategorized }
                return c.group == "spending"
            }
            return sumBy(rows) { $0.date }.sorted { WebCompat.sqlLess($0.0, $1.0) }.map { ($0.0, $0.1) }
        }

        // ── Transactions ─────────────────────────────────────────────

        /// core.ts `selectTransactions` order: `t.date DESC, t.id DESC`.
        private func sqlOrdered(_ rows: [SummaryLedger.Transaction]) -> [SummaryLedger.Transaction] {
            rows.sorted { a, b in
                if a.date != b.date { return WebCompat.sqlLess(b.date, a.date) }
                return WebCompat.sqlLess(b.id, a.id)
            }
        }

        private func toTxn(_ t: SummaryLedger.Transaction) -> Summary.Txn? {
            guard let ts = WebCompat.dayToUnix(t.date) else { return nil }
            // `LEFT JOIN categories cat ON cat.id = effectiveCatId` — a dangling
            // id reads as uncategorized.
            let cat = effectiveCategoryId(t).flatMap { categoriesById[$0] }?.id ?? "uncategorized"
            return .init(id: t.id, ts: ts,
                         merchant: TransactionNames.clean(name: t.name, merchantName: t.merchantName),
                         cents: -WebCompat.cents(t.amount), category: cat, pending: t.pending)
        }

        /// build-summary.ts order: `ts DESC`, then id ascending.
        private func wireOrdered(_ txns: [Summary.Txn]) -> [Summary.Txn] {
            txns.sorted { a, b in a.ts != b.ts ? a.ts > b.ts : WebCompat.jsLess(a.id, b.id) }
        }

        /// `getRecentTransactions(40)` — every account, excluded ones included.
        func recent() -> [Summary.Txn] {
            let rows = sqlOrdered(ledger.transactions).prefix(Limits.recentQueryLimit).compactMap(toTxn)
            return Array(wireOrdered(rows).prefix(Limits.maxRecentTxns))
        }

        /// `searchTransactions({ dateFrom: first of last month }, MAX_LEDGER_TXNS)`.
        func ledgerTape() -> [Summary.Txn] {
            let from = clock.firstOfLastMonth
            let rows = sqlOrdered(ledger.transactions.filter { $0.date >= from }).prefix(Limits.maxLedgerTxns).compactMap(toTxn)
            return Array(wireOrdered(rows).prefix(Limits.maxLedgerTxns))
        }

        // ── Categories & alerts ──────────────────────────────────────

        /// core.ts `getCategories`: active ones, income → spending → other,
        /// then sort order, then name.
        func categories() -> [Summary.Category] {
            func rank(_ g: String?) -> Int { g == "income" ? 0 : g == "spending" ? 1 : 2 }
            return ledger.categories.filter { !$0.archived }
                .sorted { a, b in
                    if rank(a.group) != rank(b.group) { return rank(a.group) < rank(b.group) }
                    if a.sortOrder != b.sortOrder { return a.sortOrder < b.sortOrder }
                    return WebCompat.sqlLess(a.name, b.name)
                }
                .prefix(Limits.maxCategories)
                .map { c in
                    let group = (c.group == "income" || c.group == "transfer") ? c.group! : "spending"
                    let icon = (c.icon?.isEmpty ?? true) ? nil : c.icon
                    return .init(id: c.id, name: c.name, icon: icon, group: group)
                }
        }

        /// read-model.ts alerts → build-summary.ts (ts DESC, id ascending;
        /// stable, so ties keep the severity order detectAnomalies gave).
        func alerts() -> [Summary.Alert] {
            AnomalyDetector.detect(ledger, clock: clock).enumerated()
                .map { i, a -> (Int, Summary.Alert) in
                    let ts = a.date.flatMap(WebCompat.dayToUnix) ?? clock.unix
                    return (i, .init(id: a.key, kind: a.kind == .spike ? "large_move" : "other",
                                     text: a.detail.isEmpty ? a.title : "\(a.title) — \(a.detail)", ts: ts))
                }
                .sorted { l, r in
                    if l.1.ts != r.1.ts { return l.1.ts > r.1.ts }
                    if l.1.id != r.1.id { return WebCompat.jsLess(l.1.id, r.1.id) }
                    return l.0 < r.0
                }
                .map(\.1)
        }

        // ── Investments ──────────────────────────────────────────────

        /// core.ts `getHoldings`: holdings in non-excluded accounts (a holding
        /// with no account drops too), largest institution value first.
        private var visibleHoldings: [SummaryLedger.Holding] {
            let visible = Set(ledger.accounts.filter { !$0.excluded }.map(\.id))
            return ledger.holdings
                .filter { $0.accountId.map(visible.contains) ?? false }
                .enumerated()
                .sorted { l, r in
                    // ORDER BY institution_value DESC: NULLs last.
                    switch (l.element.value, r.element.value) {
                    case let (a?, b?): return a != b ? a > b : l.offset < r.offset
                    case (.some, nil): return true
                    case (nil, .some): return false
                    default: return l.offset < r.offset
                    }
                }
                .map(\.element)
        }

        /// core.ts `sectorKeyFor`.
        static func sectorKey(_ ticker: String?, _ id: String) -> String {
            if let t = ticker, !t.isEmpty { return "sym:\(t.uppercased())" }
            return "man:\(id)"
        }

        /// lib/options.ts `parseOccSymbol` — just the underlying.
        static func occUnderlying(_ symbol: String?) -> String? {
            guard let s = symbol?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !s.isEmpty,
                  let m = try? NSRegularExpression(pattern: #"^([A-Z]+)(\d{2})(\d{2})(\d{2})([CP])(\d{8})$"#)
                    .firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length))
            else { return nil }
            return (s as NSString).substring(with: m.range(at: 1))
        }

        /// read-model.ts positions + positionPx → build-summary.ts.
        func positions() -> (rows: [Summary.Position], px: [Summary.PositionPx]) {
            final class Acc {
                var cents = 0, name: String?, qty: Double?, pnl = 0.0, costed = true
                var dayNow = 0.0, dayClose = 0.0, sector: String?, units = true
            }
            var order: [String] = []
            var bySymbol: [String: Acc] = [:]
            for h in visibleHoldings {
                guard let value = h.value, value != 0 else { continue }
                let underlying = Self.occUnderlying(h.ticker)
                let symbol = underlying ?? h.ticker ?? h.securityName ?? "OTHER"
                let a: Acc
                if let x = bySymbol[symbol] { a = x } else { a = Acc(); bySymbol[symbol] = a; order.append(symbol) }
                a.cents += WebCompat.cents(value)
                if underlying != nil {
                    a.qty = nil
                    a.units = false
                } else {
                    if h.quantity == nil || h.ticker == nil || h.ticker == "" { a.units = false }
                    if a.name == nil { a.name = h.securityName }
                    if let q = h.quantity { a.qty = (a.qty ?? 0) + q }
                    if let p = h.price, let c = h.closePrice, let q = h.quantity {
                        a.dayNow += q * p
                        a.dayClose += q * c
                    }
                }
                if let basis = h.costBasis { a.pnl += value - basis } else { a.costed = false }
                if a.sector == nil { a.sector = ledger.sectors[Self.sectorKey(underlying ?? h.ticker, h.id)] }
            }

            let rows = order.map { symbol -> Summary.Position in
                let a = bySymbol[symbol]!
                return .init(symbol: symbol, cents: a.cents,
                             name: (a.name?.isEmpty ?? true) ? nil : a.name,
                             dayBp: a.dayClose > 0 ? WebCompat.jsRound(((a.dayNow - a.dayClose) / a.dayClose) * 10_000) : nil,
                             pnlCents: a.costed ? WebCompat.cents(a.pnl) : nil,
                             qtyLabel: a.qty.map(WebCompat.quantityLabel),
                             sector: (a.sector?.isEmpty ?? true) ? nil : a.sector)
            }
            .sorted { $0.cents != $1.cents ? $0.cents > $1.cents : WebCompat.jsLess($0.symbol, $1.symbol) }

            let px = order.compactMap { symbol -> Summary.PositionPx? in
                let a = bySymbol[symbol]!
                guard a.units, let q = a.qty, q > 0, a.cents > 0 else { return nil }
                let micros = WebCompat.jsRound((Double(a.cents) / 100 / q) * 1_000_000)
                return micros >= 1 ? .init(symbol: symbol, micros: micros) : nil
            }
            .sorted { WebCompat.jsLess($0.symbol, $1.symbol) }
            return (rows, px)
        }

        /// read-model.ts `buildInvestmentsModel` → build-summary.ts
        /// `buildInvestments` (strategies are not in the Swift contract).
        /// The spark reads every `investment`-type snapshot, excluded
        /// accounts' included, exactly like the web's raw SQL.
        func investments() -> Summary.Investments {
            var valueCents = 0
            var bySector: [String: Int] = [:]
            for h in visibleHoldings {
                guard let value = h.value, value != 0 else { continue }
                let c = WebCompat.cents(value)
                valueCents += c
                let key = Self.sectorKey(Self.occUnderlying(h.ticker) ?? h.ticker, h.id)
                bySector[ledger.sectors[key] ?? "Unclassified", default: 0] += c
            }
            let sorted = bySector.map { Summary.Sector(sector: $0.key, cents: $0.value) }
                .sorted { $0.cents != $1.cents ? $0.cents > $1.cents : WebCompat.jsLess($0.sector, $1.sector) }
            let kept = sorted.prefix(Limits.maxSectorSlices - 1)
            let rest = sorted.dropFirst(Limits.maxSectorSlices - 1)
            let sectors = rest.count > 1
                ? Array(kept) + [.init(sector: "Other", cents: rest.reduce(0) { $0 + $1.cents })]
                : Array(sorted.prefix(Limits.maxSectorSlices))

            let series = Self.forwardFilledTotals(ledger.snapshots.filter { $0.type == "investment" })
                .map { (WebCompat.dayToUnix($0.date), WebCompat.cents($0.total)) }
            return .init(valueCents: valueCents, spark: SummaryBuilder.spark(series), sectors: sectors)
        }
    }
}
