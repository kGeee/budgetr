import Foundation

/// Recap arithmetic — a line-for-line port of web/lib/recap-math.ts, the pure
/// half of the year / quarter "in review" story. `SummaryBuilder+Recap` feeds
/// it from the ledger the way web/lib/recap.ts feeds it from the query layer.
enum RecapMath {
    enum Kind: String { case year, quarter }

    struct Period: Equatable {
        /// "2026" for a year, "2026-Q4" for a quarter.
        var key: String
        var kind: Kind
        var year: Int
        var quarter: Int?
        /// "2026" or "Q4 2026".
        var label: String
        /// Inclusive calendar bounds, YYYY-MM-DD.
        var start: String
        var end: String
        var prevKey: String
        var prevLabel: String
        var prevStart: String
        var prevEnd: String
    }

    private static func pad(_ n: Int) -> String { n < 10 ? "0\(n)" : "\(n)" }

    /// Last day of a 1-based month.
    static func monthEnd(_ year: Int, _ month: Int) -> String {
        "\(year)-\(pad(month))-\(pad(RecurringDates.daysInMonth(year, month)))"
    }

    private static func quarterBounds(_ year: Int, _ quarter: Int) -> (start: String, end: String) {
        let first = (quarter - 1) * 3 + 1
        return ("\(year)-\(pad(first))-01", monthEnd(year, first + 2))
    }

    /// Parse "2026" or "2026-Q4" (case-insensitive). Nil for anything else.
    static func parseKey(_ raw: String?) -> Period? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = Array(s.utf8)
        func digit(_ c: UInt8) -> Bool { (48...57).contains(c) }
        guard b.count == 4 || b.count == 7, b[0..<4].allSatisfy(digit) else { return nil }
        let year = Int(String(s.prefix(4)))!
        var quarter: Int?
        if b.count == 7 {
            guard b[4] == 45, b[5] == 81 || b[5] == 113, (49...52).contains(b[6]) else { return nil }
            quarter = Int(b[6] - 48)
        }
        guard year >= 1970, year <= 2200 else { return nil }

        guard let quarter else {
            return Period(key: "\(year)", kind: .year, year: year, quarter: nil, label: "\(year)",
                          start: "\(year)-01-01", end: "\(year)-12-31",
                          prevKey: "\(year - 1)", prevLabel: "\(year - 1)",
                          prevStart: "\(year - 1)-01-01", prevEnd: "\(year - 1)-12-31")
        }
        let prevYear = quarter == 1 ? year - 1 : year
        let prevQuarter = quarter == 1 ? 4 : quarter - 1
        let cur = quarterBounds(year, quarter)
        let prev = quarterBounds(prevYear, prevQuarter)
        return Period(key: "\(year)-Q\(quarter)", kind: .quarter, year: year, quarter: quarter,
                      label: "Q\(quarter) \(year)", start: cur.start, end: cur.end,
                      prevKey: "\(prevYear)-Q\(prevQuarter)",
                      prevLabel: prevYear == year ? "Q\(prevQuarter)" : "Q\(prevQuarter) \(prevYear)",
                      prevStart: prev.start, prevEnd: prev.end)
    }

    /// The recap a bare /recap opens on: the calendar year `today` falls in.
    static func defaultKey(today: String) -> String { String(today.prefix(4)) }

    /// Every year and quarter that overlaps the ledger, newest first, each year
    /// ahead of its own quarters.
    static func listPeriods(firstDate: String?, today: String) -> [Period] {
        guard let firstDate, firstDate <= today,
              let firstYear = Int(firstDate.prefix(4)), let lastYear = Int(today.prefix(4)), firstYear <= lastYear
        else { return [] }
        var out: [Period] = []
        for year in stride(from: lastYear, through: firstYear, by: -1) {
            out.append(parseKey("\(year)")!)
            for q in stride(from: 4, through: 1, by: -1) {
                let p = parseKey("\(year)-Q\(q)")!
                if p.end >= firstDate && p.start <= today { out.append(p) }
            }
        }
        return out
    }

    struct Window: Equatable {
        var from: String
        var to: String
        var days: Int
        var startsLate: Bool
        var inProgress: Bool
    }

    /// Whole days from `a` to `b`, inclusive of both.
    static func daysInclusive(_ a: String, _ b: String) -> Int {
        (RecurringDates.diff(a, b) ?? 0) + 1
    }

    /// Clamp a period to what can honestly be reported: not before the first
    /// transaction, not after today. Nil when the two don't overlap.
    static func clampWindow(start: String, end: String, firstDate: String?, today: String) -> Window? {
        guard let firstDate else { return nil }
        let from = firstDate > start ? firstDate : start
        let to = today < end ? today : end
        if from > to { return nil }
        return Window(from: from, to: to, days: daysInclusive(from, to), startsLate: firstDate > start, inProgress: today < end)
    }

    static func clampWindow(_ p: Period, firstDate: String?, today: String) -> Window? {
        clampWindow(start: p.start, end: p.end, firstDate: firstDate, today: today)
    }

    /// The 'YYYY-MM' months a window touches, oldest first.
    static func monthsBetween(_ from: String, _ to: String) -> [String] {
        guard var y = Int(from.prefix(4)), var m = Int(from.dropFirst(5).prefix(2)) else { return [] }
        let last = String(to.prefix(7))
        var out: [String] = []
        while true {
            let key = "\(y)-\(pad(m))"
            if key > last { break }
            out.append(key)
            m += 1
            if m > 12 { m = 1; y += 1 }
        }
        return out
    }

    /// Inclusive date bounds of a 'YYYY-MM' month.
    static func monthBounds(_ month: String) -> (start: String, end: String) {
        let y = Int(month.prefix(4)) ?? 1970, m = Int(month.dropFirst(5).prefix(2)) ?? 1
        return ("\(month)-01", monthEnd(y, m))
    }

    struct DatedValue: Equatable {
        var date: String
        var value: Double
    }

    /// Last value on or before `date` in a date-sorted series, else nil.
    static func valueAt(_ sorted: [DatedValue], _ date: String) -> Double? {
        var v: Double?
        for p in sorted {
            if p.date <= date { v = p.value } else { break }
        }
        return v
    }

    struct SeriesChange: Equatable {
        var from: String
        var to: String
        var start: Double
        var end: Double
        var delta: Double
        /// Percent change, or nil when the starting value is not positive.
        var pct: Double?
    }

    /// Change in a series across [from, to] (web `changeBetween`).
    static func changeBetween(_ series: [DatedValue], _ from: String, _ to: String) -> SeriesChange? {
        let sorted = stableSorted(series) { $0.date < $1.date }
        let inRange = sorted.filter { $0.date <= to }
        guard let last = inRange.last else { return nil }

        var startDate = from
        var start = valueAt(sorted, from)
        if start == nil {
            guard let first = inRange.first(where: { $0.date >= from }) else { return nil }
            startDate = first.date
            start = first.value
        }
        if last.date <= startDate { return nil }
        let s = start!
        let delta = last.value - s
        return SeriesChange(from: startDate, to: last.date, start: s, end: last.value, delta: delta,
                            pct: s > 0 ? (delta / s) * 100 : nil)
    }

    /// Evenly thin a series to at most `max` points, always keeping both ends.
    static func thin<T>(_ series: [T], _ max: Int) -> [T] {
        if series.count <= max || max < 2 { return series }
        let step = Double(series.count - 1) / Double(max - 1)
        return (0..<max).map { series[WebCompat.jsRound(Double($0) * step)] }
    }

    /// The largest round figure a rising series crossed, and the first date it
    /// sat at or above it.
    static func crossedMilestone(_ series: [DatedValue]) -> (amount: Double, date: String)? {
        guard series.count >= 2 else { return nil }
        let start = series.first!.value
        let end = series.last!.value
        if end <= 0 || end <= start { return nil }
        let step: Double = end >= 1_000_000 ? 250_000 : end >= 200_000 ? 50_000 : end >= 50_000 ? 25_000 : end >= 10_000 ? 5_000 : 1_000
        let amount = (end / step).rounded(.down) * step
        if amount <= 0 || start >= amount { return nil }
        guard let hit = series.first(where: { $0.value >= amount }) else { return nil }
        return (amount, hit.date)
    }

    struct ShareRow: Equatable {
        var name: String
        var total: Double
        var pct: Double
    }

    /// Top categories by spend with their share; the tail past `max` folds into
    /// one "Everything else" line.
    static func shareRows(_ rows: [(name: String, total: Double)], max: Int = 6) -> [ShareRow] {
        let positive = stableSorted(rows.filter { $0.total > 0 }) { $0.total > $1.total }
        let sum = positive.reduce(0.0) { $0 + $1.total }
        if sum <= 0 { return [] }
        let head = Array(positive.prefix(max))
        let rest = positive.dropFirst(max).reduce(0.0) { $0 + $1.total }
        let all = rest > 0 ? head + [(name: "Everything else", total: rest)] : head
        return all.map { ShareRow(name: $0.name, total: $0.total, pct: ($0.total / sum) * 100) }
    }

    struct MonthSpend: Equatable {
        var month: String
        var spent: Double
    }

    /// Highest and lowest month among those with any spend.
    static func monthExtremes(_ months: [MonthSpend]) -> (biggest: MonthSpend?, lightest: MonthSpend?) {
        let active = months.filter { $0.spent > 0 }
        guard var biggest = active.first else { return (nil, nil) }
        var lightest = biggest
        for m in active.dropFirst() {
            if m.spent > biggest.spent { biggest = m }
            if m.spent < lightest.spent { lightest = m }
        }
        return (biggest, lightest.month == biggest.month ? nil : lightest)
    }

    struct Mover: Equatable {
        var name: String
        var current: Double
        var prev: Double
        var delta: Double
    }

    struct Keyed: Equatable {
        var key: String
        var name: String
        var total: Double
    }

    /// Biggest category swings against the prior period, either direction.
    static func movers(_ current: [Keyed], _ prev: [Keyed], limit: Int = 5) -> [Mover] {
        var prevByKey: [String: Keyed] = [:]
        for p in prev { prevByKey[p.key] = p } // a JS Map: the last write wins
        var seen = Set<String>()
        var out: [Mover] = []
        for c in current {
            seen.insert(c.key)
            let before = prevByKey[c.key]?.total ?? 0
            out.append(Mover(name: c.name, current: c.total, prev: before, delta: c.total - before))
        }
        for p in prev where !seen.contains(p.key) {
            out.append(Mover(name: p.name, current: 0, prev: p.total, delta: -p.total))
        }
        return Array(stableSorted(out.filter { abs($0.delta) >= 0.5 }) { abs($0.delta) > abs($1.delta) }.prefix(limit))
    }

    struct PersonaInput {
        var savingsRate: Double?
        var beatBenchmarkBy: Double?
        var optionsClosed: Int
        var buys: Int
    }

    struct Persona: Equatable {
        var title: String
        var reason: String
    }

    /// One label for the period, picked from what stood out most.
    static func pickPersona(_ p: PersonaInput) -> Persona {
        if p.optionsClosed >= 20 {
            return Persona(title: "Desk Trader", reason: "\(p.optionsClosed) option positions opened and closed.")
        }
        if let beat = p.beatBenchmarkBy, beat >= 3 {
            return Persona(title: "Index Beater",
                           reason: "Your portfolio finished \(WebCompat.toFixed(beat, 1)) points ahead of the S&P 500.")
        }
        if let rate = p.savingsRate, rate >= 0.3, p.buys > 0 {
            return Persona(title: "Steady Compounder", reason: "You kept \(WebCompat.jsRound(rate * 100))% of what came in and kept buying.")
        }
        if let rate = p.savingsRate, rate >= 0.15 {
            return Persona(title: "Quiet Saver", reason: "You kept \(WebCompat.jsRound(rate * 100))% of what came in.")
        }
        if let rate = p.savingsRate, rate < 0 {
            return Persona(title: "Experience Collector", reason: "More went out than came in. Hopefully it was worth it.")
        }
        return Persona(title: "Even Keel", reason: "Money in and money out stayed close to level.")
    }

    struct VendorTotal: Equatable {
        var vendor: String
        var total: Double
        var count: Int
    }

    /// Fold rows that share a display name into one, sorted by total.
    static func mergeVendors(_ rows: [VendorTotal]) -> [VendorTotal] {
        var byName: [String: Int] = [:]
        var out: [VendorTotal] = []
        for r in rows {
            let key = r.vendor.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let i = byName[key] {
                out[i].total += r.total
                out[i].count += r.count
            } else {
                byName[key] = out.count
                out.append(r)
            }
        }
        return stableSorted(out) { $0.total > $1.total }
    }

    /// JS `Array#sort` is stable; keep input order on ties.
    static func stableSorted<T>(_ xs: [T], by less: (T, T) -> Bool) -> [T] {
        xs.enumerated().sorted { a, b in
            if less(a.element, b.element) { return true }
            if less(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }
}
