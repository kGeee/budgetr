import Foundation

/// The year / quarter recaps, built on the phone from its own ledger.
///
/// A port of web/lib/companion/recap-summary.ts `loadRecaps` →
/// web/lib/recap.ts `buildRecapData` (and the web/lib/queries/core.ts
/// period queries it calls) → `toRecapSummary` → packages/core
/// build-summary.ts `buildRecap` (the contract bounds and rounding).
///
/// When the web omits them: only its sync engine adds recaps — the plain read
/// model (`buildReadModel` → `buildSummary`, what the parity fixture was made
/// with) carries none, and `buildSummary` drops an empty list. So the builder
/// adds them only when `includeRecaps` is set (the standalone phone, standing
/// in for the engine), and a ledger with nothing to recap gives nil, not [].
///
/// Differences from the Mac, all by construction:
/// - No `portfolio` section: it needs a year of price history (SPY and every
///   held ticker) the phone does not have; the web drops the same card when
///   that fetch fails. The persona therefore never reads a benchmark, options
///   or buys — exactly as on the web without a portfolio.
/// - "Today" is the builder's clock (UTC by default); the web formats the
///   Mac's local date.
/// - With `countUncategorized` on, the heaviest day counts uncategorised money
///   out, matching the builder's own daily-spend series.
extension SummaryBuilder {
    /// @budgetr/core contract bounds.
    enum RecapLimits {
        static let maxRecaps = 6
        static let maxMonths = 12
        static let maxRows = 6
        static let maxPoints = 48
        /// recap.ts: `thin(inside, 120)` for the net-worth series.
        static let netWorthThin = 120
        /// recap.ts: `merchantsAll.slice(0, 5)`, `movers(…, 8)`.
        static let merchants = 5
        static let movers = 8
    }

    /// Opt in to recaps (see the extension's header). Returns `self`.
    @discardableResult
    func includingRecaps(_ on: Bool = true) -> SummaryBuilder {
        includeRecaps = on
        return self
    }
}

extension SummaryBuilder.Queries {
    /// recap-summary.ts `loadRecaps` + build-summary.ts: every period the
    /// picker offers, newest first, at most six; nil when none has anything.
    func recaps() -> [Summary.Recap]? {
        let r = RecapQueries(self)
        let today = clock.today
        let firstDate = r.firstDate
        let out = RecapMath.listPeriods(firstDate: firstDate, today: today)
            .prefix(SummaryBuilder.RecapLimits.maxRecaps)
            .compactMap { r.recap($0, firstDate: firstDate, today: today) }
        return out.isEmpty ? nil : out
    }
}

/// The period-scoped queries of web/lib/queries/core.ts over the plain ledger.
struct RecapQueries {
    struct Row {
        let txnId: String
        let date: String
        let pending: Bool
        let amount: Double
        let categoryId: String?
    }

    struct Totals { var income: Double; var expenses: Double; var net: Double; var txCount: Int }

    let q: SummaryBuilder.Queries
    private let categoriesById: [String: SummaryLedger.Category]
    /// `spend_rows`, carrying the transaction id `COUNT(DISTINCT …)` needs.
    let rows: [Row]

    init(_ q: SummaryBuilder.Queries) {
        self.q = q
        var byId: [String: SummaryLedger.Category] = [:]
        for c in q.ledger.categories where byId[c.id] == nil { byId[c.id] = c }
        categoriesById = byId
        var matched = Set<String>()
        for m in q.ledger.matches where m.status == "confirmed" {
            if let a = m.txnA { matched.insert(a) }
            if let b = m.txnB { matched.insert(b) }
        }
        rows = q.ledger.transactions.flatMap { t -> [Row] in
            if matched.contains(t.id) { return [] }
            if t.splits.isEmpty {
                return [Row(txnId: t.id, date: t.date, pending: t.pending, amount: t.amount, categoryId: q.effectiveCategoryId(t))]
            }
            return t.splits.map { Row(txnId: t.id, date: t.date, pending: t.pending, amount: $0.amount, categoryId: $0.categoryId) }
        }
    }

    /// `settledOnly`.
    private func counts(_ pending: Bool) -> Bool { q.includePending || !pending }

    /// `LEFT JOIN categories cat` — nil for no id or a dangling one.
    private func category(_ id: String?) -> SummaryLedger.Category? { id.flatMap { categoriesById[$0] } }

    /// `cat."group" IS NULL OR cat."group" != 'transfer'`.
    private func notTransfer(_ id: String?) -> Bool { category(id)?.group != "transfer" }

    /// `SELECT MIN(date) FROM transactions`.
    var firstDate: String? {
        q.ledger.transactions.map(\.date).min(by: WebCompat.sqlLess)
    }

    /// `getAccounts().filter(a => !a.excluded).length`.
    var accountsCount: Int { q.ledger.accounts.filter { !$0.excluded }.count }

    /// core.ts `getPeriodTotals`.
    func periodTotals(_ start: String, _ end: String) -> Totals {
        var income = WebCompat.SQLSum(), expenses = WebCompat.SQLSum()
        var txns = Set<String>()
        for r in rows where counts(r.pending) && notTransfer(r.categoryId) && r.date >= start && r.date <= end {
            if r.amount < 0 { income.add(-r.amount) }
            if r.amount > 0 { expenses.add(r.amount); txns.insert(r.txnId) }
        }
        return Totals(income: income.value, expenses: expenses.value, net: income.value - expenses.value, txCount: txns.count)
    }

    struct CategorySpend { let categoryId: String?; let category: String; let total: Double }

    /// core.ts `getCategorySpendForPeriod`: grouped by the joined category's id
    /// (a dangling id folds into uncategorised), `ORDER BY total DESC` with
    /// ties in group order (NULL first, then BINARY).
    func categorySpend(_ start: String, _ end: String) -> [CategorySpend] {
        var sums: [String?: WebCompat.SQLSum] = [:]
        for r in rows where counts(r.pending) && r.amount > 0 && notTransfer(r.categoryId) && r.date >= start && r.date <= end {
            sums[category(r.categoryId)?.id, default: .init()].add(r.amount)
        }
        let grouped = sums.keys.sorted { l, r in
            guard let l else { return r != nil }
            guard let r else { return false }
            return WebCompat.sqlLess(l, r)
        }
        return RecapMath.stableSorted(grouped.map { id in
            CategorySpend(categoryId: id, category: id.flatMap { categoriesById[$0]?.name } ?? "Uncategorized", total: sums[id]!.value)
        }) { $0.total > $1.total }
    }

    /// core.ts `getDailySpendRange`: spending-group categories only (inner
    /// join), plus uncategorised money out when the builder counts it.
    func dailySpendRange(_ start: String, _ end: String) -> [(date: String, spent: Double)] {
        var sums: [String: WebCompat.SQLSum] = [:]
        for r in rows where counts(r.pending) && r.amount > 0 && r.date >= start && r.date <= end {
            if let c = category(r.categoryId) { guard c.group == "spending" else { continue } } else if !q.countUncategorized { continue }
            sums[r.date, default: .init()].add(r.amount)
        }
        return sums.keys.sorted(by: WebCompat.sqlLess).map { ($0, sums[$0]!.value) }
    }

    /// core.ts `getTopMerchantsForPeriod(…, 100_000)`: raw transactions (not
    /// spend rows), grouped by `COALESCE(merchant_name, name)`, then cleaned.
    func topMerchants(_ start: String, _ end: String) -> [RecapMath.VendorTotal] {
        var sums: [String: (sum: WebCompat.SQLSum, count: Int)] = [:]
        for t in q.ledger.transactions where counts(t.pending) && t.amount > 0 && t.date >= start && t.date <= end
            && notTransfer(q.effectiveCategoryId(t)) {
            let vendor = t.merchantName ?? t.name
            var e = sums[vendor] ?? (WebCompat.SQLSum(), 0)
            e.sum.add(t.amount)
            e.count += 1
            sums[vendor] = e
        }
        let grouped = sums.keys.sorted(by: WebCompat.sqlLess)
        return RecapMath.stableSorted(grouped.map { v in
            RecapMath.VendorTotal(vendor: TransactionNames.clean(name: v, merchantName: nil), total: sums[v]!.sum.value, count: sums[v]!.count)
        }) { $0.total > $1.total }
    }

    /// recap.ts `payee`: a Zelle name loses its memo.
    static func payee(_ vendor: String) -> String {
        guard TransactionNames.matches(vendor, #"^Zelle\b"#) else { return vendor }
        return TransactionNames.replace(vendor, #" · .*$"#, "", global: false)
    }

    // ── One period ───────────────────────────────────────────────────

    /// recap.ts `buildRecapData` → recap-summary.ts `toRecapSummary` →
    /// build-summary.ts `buildRecap`. Nil when the period has nothing in it.
    func recap(_ period: RecapMath.Period, firstDate: String?, today: String) -> Summary.Recap? {
        typealias L = SummaryBuilder.RecapLimits
        guard let w = RecapMath.clampWindow(period, firstDate: firstDate, today: today) else { return nil }
        let t = periodTotals(w.from, w.to)
        if t.txCount == 0 && t.income == 0 { return nil }
        let savingsRate: Double? = t.income > 0 ? t.net / t.income : nil

        let cashflow = RecapMath.monthsBetween(period.start, w.to).map { month -> Summary.Recap.Month in
            let b = RecapMath.monthBounds(month)
            if b.end < w.from { return .init(m: month, spentCents: 0, earnedCents: 0) }
            let m = periodTotals(b.start < w.from ? w.from : b.start, b.end > w.to ? w.to : b.end)
            return .init(m: month, spentCents: WebCompat.cents(m.expenses), earnedCents: WebCompat.cents(m.income))
        }

        let rawCategories = categorySpend(w.from, w.to)
        func keyed(_ rows: [CategorySpend]) -> [RecapMath.Keyed] {
            rows.map { .init(key: $0.categoryId ?? $0.category, name: $0.category, total: $0.total) }
        }

        let merchantsAll = RecapMath.mergeVendors(topMerchants(w.from, w.to).map {
            RecapMath.VendorTotal(vendor: Self.payee($0.vendor), total: $0.total, count: $0.count)
        })

        var change: Summary.Recap.Change?
        let prevTotals = periodTotals(period.prevStart, period.prevEnd)
        if prevTotals.expenses > 0, !w.startsLate, let firstDate, firstDate <= period.prevStart {
            let prevEnd = w.inProgress ? (RecurringDates.addDays(period.prevStart, w.days - 1) ?? period.prevEnd) : period.prevEnd
            let cappedEnd = prevEnd > period.prevEnd ? period.prevEnd : prevEnd
            let prevSame = periodTotals(period.prevStart, cappedEnd)
            let movers = RecapMath.movers(keyed(rawCategories), keyed(categorySpend(period.prevStart, cappedEnd)), limit: L.movers)
            change = .init(prevLabel: period.prevLabel,
                           prevCents: WebCompat.cents(prevSame.expenses),
                           deltaCents: WebCompat.cents(t.expenses - prevSame.expenses),
                           movers: movers.prefix(L.maxRows).map { .init(name: $0.name, cents: WebCompat.cents($0.delta), count: nil) })
        }

        var biggestDay: (date: String, spent: Double)?
        for d in dailySpendRange(w.from, w.to) where biggestDay == nil || d.spent > biggestDay!.spent { biggestDay = d }

        let persona = RecapMath.pickPersona(.init(savingsRate: savingsRate, beatBenchmarkBy: nil, optionsClosed: 0, buys: 0))

        return Summary.Recap(
            key: period.key, label: period.label, kind: period.kind.rawValue,
            from: WebCompat.dayToUnix(w.from) ?? 0, to: WebCompat.dayToUnix(w.to) ?? 0,
            days: max(1, w.days), inProgress: w.inProgress,
            spentCents: WebCompat.cents(t.expenses), earnedCents: WebCompat.cents(t.income),
            txCount: t.txCount, accountsCount: accountsCount,
            savingsBp: savingsRate.map { WebCompat.jsRound($0 * 10_000) },
            months: Array(cashflow.suffix(L.maxMonths)),
            biggestDay: biggestDay.flatMap { b in WebCompat.dayToUnix(b.date).map { .init(d: $0, cents: WebCompat.cents(b.spent)) } },
            categories: RecapMath.shareRows(rawCategories.map { ($0.category, $0.total) }).prefix(L.maxRows)
                .map { .init(name: $0.name, cents: WebCompat.cents($0.total), count: nil) },
            merchants: merchantsAll.prefix(L.merchants).prefix(L.maxRows)
                .map { .init(name: $0.vendor, cents: WebCompat.cents($0.total), count: $0.count) },
            change: change,
            portfolio: nil,
            netWorth: netWorth(w),
            persona: .init(title: persona.title, line: persona.reason))
    }

    /// recap.ts `netWorthInWindow` → wire shape.
    func netWorth(_ w: RecapMath.Window) -> Summary.Recap.Worth? {
        let series = SummaryBuilder.Queries.forwardFilledTotals(q.ledger.snapshots).map { RecapMath.DatedValue(date: $0.date, value: $0.total) }
        guard let c = RecapMath.changeBetween(series, w.from, w.to) else { return nil }
        let inside = [RecapMath.DatedValue(date: c.from, value: c.start)] + series.filter { $0.date > c.from && $0.date <= c.to }
        let thinned = RecapMath.thin(inside, SummaryBuilder.RecapLimits.netWorthThin)
        let point = { (date: String, value: Double) -> Summary.SparkPoint? in
            WebCompat.dayToUnix(date).map { .init(d: $0, cents: WebCompat.cents(value)) }
        }
        return .init(startCents: WebCompat.cents(c.start), endCents: WebCompat.cents(c.end),
                     spark: Self.thinTo(thinned, SummaryBuilder.RecapLimits.maxPoints).compactMap { point($0.date, $0.value) },
                     milestone: RecapMath.crossedMilestone(inside).flatMap { point($0.date, $0.amount) })
    }

    /// build-summary.ts `thinTo` (a separate rounding from recap-math `thin`).
    static func thinTo<T>(_ xs: [T], _ max: Int) -> [T] {
        if xs.count <= max { return xs }
        return (0..<max).map { i in xs[WebCompat.jsRound(Double(i * (xs.count - 1)) / Double(max - 1))] }
    }
}
