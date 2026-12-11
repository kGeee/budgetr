import Foundation

/// Finds recurring bills, subscriptions and income in a transaction history.
///
/// Plaid supplies recurring streams; SimpleFIN supplies none, so a standalone
/// phone works them out from its own ledger. The web has no detector of its own
/// to port — web/lib/recurring.ts and recurrence.ts only triage and project the
/// streams Plaid hands it — so this produces streams in exactly Plaid's shape
/// (the `recurring_streams` columns: direction, frequency, Plaid-signed
/// average / last amount, last and predicted dates, MATURE / EARLY_DETECTION /
/// TOMBSTONED) for those helpers and the existing screens to consume unchanged.
///
/// ## The rules (`Thresholds`)
/// - Settled transactions only, at least $1.00, grouped by account, direction
///   (money out = outflow, money in = inflow) and normalised merchant name.
/// - Within a merchant, charges are clustered by amount (a step of more than
///   30% starts a new cluster), so two subscriptions at one merchant stay two
///   streams while a price change stays one. A cluster that fits no cadence is
///   retried split by exact amount.
/// - Cadences: weekly (7 ± 2 days), twice a month (two fixed days of the month,
///   10–20 days apart), every two weeks (14 ± 3), monthly (30.4 ± 5), quarterly
///   (91.3 ± 12) and yearly (365.25 ± 20). Every gap must be a whole number of
///   periods within tolerance — at most 2 periods for weekly / biweekly /
///   twice-monthly, 3 for monthly, 1 for quarterly / yearly — at least half of
///   them exactly one period, and skipped periods in total ≤ max(1, n / 4).
///   Only the trailing run after the last gap too long to bridge is measured.
/// - Enough history: at least 55 days (two months) between the first and last
///   charge, and at least 4 weekly, 4 twice-monthly, 3 biweekly, 3 monthly,
///   2 quarterly or 2 yearly occurrences. So a monthly bill appears with its
///   third charge, never before two months of history.
/// - Amounts must be stable-ish: largest ≤ 1.5 × smallest across the run
///   (≤ 1.1 × for twice-monthly, which is a pay pattern).
/// - Predicted amount: the mean of the trailing run within 5% of the latest
///   charge when that run has two or more; the latest charge alone after a
///   clean price step; otherwise the mean of the last six (a variable bill).
/// - Predicted date: the last charge plus one period, on the usual day of the
///   month (month-end billers clamp to the month's last day).
/// - Stopped: when a whole further period has passed beyond the predicted date
///   with no charge, the stream is kept but marked inactive and TOMBSTONED.
enum RecurringDetector {
    enum Frequency: String, CaseIterable {
        case weekly = "WEEKLY"
        case semiMonthly = "SEMI_MONTHLY"
        case biweekly = "BIWEEKLY"
        case monthly = "MONTHLY"
        case quarterly = "QUARTERLY"
        case annually = "ANNUALLY"

        /// Mean length in days.
        var period: Double {
            switch self {
            case .weekly: return 7
            case .semiMonthly: return 365.25 / 24
            case .biweekly: return 14
            case .monthly: return 365.25 / 12
            case .quarterly: return 365.25 / 4
            case .annually: return 365.25
            }
        }

        /// Allowed drift of a one-period gap, in days.
        var tolerance: Double {
            switch self {
            case .weekly: return 2
            case .semiMonthly: return 5
            case .biweekly: return 3
            case .monthly: return 5
            case .quarterly: return 12
            case .annually: return 20
            }
        }

        /// The longest gap, in periods, that still counts as the same stream.
        var maxPeriodsPerGap: Int {
            switch self {
            case .weekly, .semiMonthly, .biweekly: return 2
            case .monthly: return 3
            case .quarterly, .annually: return 1
            }
        }

        var minOccurrences: Int {
            switch self {
            case .weekly, .semiMonthly: return 4
            case .biweekly, .monthly: return 3
            case .quarterly, .annually: return 2
            }
        }

        /// Calendar months per step, for the month-based cadences.
        var months: Int? {
            switch self {
            case .monthly: return 1
            case .quarterly: return 3
            case .annually: return 12
            default: return nil
            }
        }
    }

    enum Thresholds {
        static let minAmount = 1.0
        static let minSpanDays = 55
        static let clusterStep = 1.3
        static let maxSpread = 1.5
        static let semiMonthlySpread = 1.1
        static let sameAmount = 0.05
        static let varyingMeanOf = 6
        /// Most exact prices one amount cluster may hold and still be read as
        /// separate plans. More than this is a shop the user visits often (a
        /// grocery store, a cafe), where any one price recurs by chance.
        static let maxPlansPerCluster = 3
    }

    /// A ledger transaction, as the detector sees it.
    struct Txn: Equatable {
        var id: String
        var accountId: String
        /// Plaid-signed dollars: positive = money out.
        var amount: Double
        /// YYYY-MM-DD.
        var date: String
        var name: String
        var merchantName: String?
        /// Plaid primary category, when the bank supplied one.
        var category: String? = nil
        var pending: Bool = false
        var isoCurrencyCode: String? = nil
    }

    /// A detected stream, in `recurring_streams` shape.
    struct Stream: Equatable {
        var id: String
        var accountId: String
        /// inflow | outflow
        var direction: String
        /// The latest charge's raw descriptor.
        var description: String
        /// The cleaned display name.
        var merchantName: String
        /// The grouping key — stable across refreshes.
        var merchantKey: String
        var category: String?
        var frequency: Frequency
        /// Plaid-signed: outflow positive, inflow negative.
        var averageAmount: Double
        var lastAmount: Double
        var lastDate: String
        var firstDate: String
        var predictedNextDate: String
        var isActive: Bool
        /// MATURE | EARLY_DETECTION | TOMBSTONED
        var status: String
        var occurrences: Int
        var transactionIds: [String]
        var isoCurrencyCode: String?
        /// The cheapest charge in the run, in cents — tells apart two streams
        /// at one merchant in their ids.
        var minCents: Int
    }

    static let idPrefix = "det:"

    // ── Detection ────────────────────────────────────────────────────

    /// Every recurring stream in `txns`, judged as of `today` (YYYY-MM-DD).
    /// Deterministic: the same rows give the same streams in the same order.
    static func detect(_ txns: [Txn], today: String) -> [Stream] {
        struct Key: Hashable { let account: String; let direction: String; let merchant: String }
        var groups: [Key: [Txn]] = [:]
        for t in txns where !t.pending && abs(t.amount) >= Thresholds.minAmount && RecurringDates.ordinal(t.date) != nil {
            let key = merchantKey(name: t.name, merchantName: t.merchantName)
            guard !key.isEmpty else { continue }
            groups[Key(account: t.accountId, direction: t.amount > 0 ? "outflow" : "inflow", merchant: key), default: []].append(t)
        }

        var out: [Stream] = []
        for key in groups.keys.sorted(by: { ($0.account, $0.direction, $0.merchant) < ($1.account, $1.direction, $1.merchant) }) {
            var found: [Stream] = []
            for cluster in clusters(groups[key]!) {
                if let s = fit(cluster, today: today) {
                    found.append(s)
                } else {
                    // Two similar-priced plans at one merchant: try each exact price alone.
                    let byCents = Dictionary(grouping: cluster) { WebCompat.cents(abs($0.amount)) }
                    guard byCents.count > 1, byCents.count <= Thresholds.maxPlansPerCluster else { continue }
                    for cents in byCents.keys.sorted() { if let s = fit(byCents[cents]!, today: today) { found.append(s) } }
                }
            }
            for var s in found {
                let base = "\(idPrefix)\(key.account):\(key.direction):\(key.merchant)"
                s.id = found.count > 1 ? "\(base):\(minCents(s))" : base
                s.merchantKey = key.merchant
                out.append(s)
            }
        }
        return out
    }

    /// Lower-cased letters and spaces of the display name; digits and
    /// punctuation (store numbers, references) dropped.
    static func merchantKey(name: String, merchantName: String?) -> String {
        let display = TransactionNames.clean(name: name, merchantName: merchantName).lowercased()
        let letters = display.unicodeScalars.map { CharacterSet.letters.contains($0) ? Character($0) : " " }
        return String(letters).split(separator: " ").joined(separator: " ")
    }

    /// Amount clusters, each sorted by date then id.
    private static func clusters(_ rows: [Txn]) -> [[Txn]] {
        let byAmount = rows.sorted { abs($0.amount) != abs($1.amount) ? abs($0.amount) < abs($1.amount) : $0.id < $1.id }
        var out: [[Txn]] = []
        for t in byAmount {
            if let prev = out.last?.last, abs(t.amount) <= abs(prev.amount) * Thresholds.clusterStep + 0.005 {
                out[out.count - 1].append(t)
            } else {
                out.append([t])
            }
        }
        return out.map(chronological)
    }

    /// By date then id, one charge per day (a same-day repeat keeps the first).
    private static func chronological(_ rows: [Txn]) -> [Txn] {
        var seen = Set<String>()
        return rows.sorted { $0.date != $1.date ? $0.date < $1.date : $0.id < $1.id }
            .filter { seen.insert($0.date).inserted }
    }

    /// Stable across a price rise: the cheapest charge in the stream's run.
    private static func minCents(_ s: Stream) -> Int { s.minCents }

    /// The first cadence the run fits, as a stream; nil when none does.
    private static func fit(_ rows: [Txn], today: String) -> Stream? {
        let occ = chronological(rows)
        guard occ.count >= 2 else { return nil }
        for f in Frequency.allCases {
            guard let run = trailingRun(occ, f), cadenceHolds(run, f) else { continue }
            return stream(run, f, today: today)
        }
        return nil
    }

    /// Gaps in whole periods, or nil when one fits no whole number of periods.
    private static func periods(_ gap: Int, _ f: Frequency) -> Int? {
        let k = Int((Double(gap) / f.period).rounded())
        guard k >= 1, k <= f.maxPeriodsPerGap else { return nil }
        let slack = f.tolerance + 2 * Double(k - 1)
        return abs(Double(gap) - Double(k) * f.period) <= slack ? k : nil
    }

    /// The charges after the last gap too long to bridge at this cadence.
    private static func trailingRun(_ occ: [Txn], _ f: Frequency) -> [Txn]? {
        let longest = Double(f.maxPeriodsPerGap) * f.period + f.tolerance + 2 * Double(f.maxPeriodsPerGap - 1)
        var start = occ.count - 1
        while start > 0, let gap = RecurringDates.diff(occ[start - 1].date, occ[start].date), Double(gap) <= longest {
            start -= 1
        }
        let run = Array(occ[start...])
        return run.count >= f.minOccurrences ? run : nil
    }

    private static func cadenceHolds(_ run: [Txn], _ f: Frequency) -> Bool {
        guard let span = RecurringDates.diff(run.first!.date, run.last!.date), span >= Thresholds.minSpanDays else { return false }
        var ks: [Int] = []
        for i in 1..<run.count {
            guard let gap = RecurringDates.diff(run[i - 1].date, run[i].date), let k = periods(gap, f) else { return false }
            ks.append(k)
        }
        let ones = ks.filter { $0 == 1 }.count
        let skipped = ks.reduce(0) { $0 + $1 - 1 }
        guard ones * 2 >= ks.count, skipped <= max(1, run.count / 4) else { return false }

        let amounts = run.map { abs($0.amount) }
        guard let lo = amounts.min(), let hi = amounts.max(), hi <= lo * Thresholds.maxSpread + 0.005 else { return false }

        // Twice a month is a pay pattern: the amounts barely move. Two plans at
        // one merchant on two days of the month must not pass for one.
        if f == .semiMonthly { return hi <= lo * Thresholds.semiMonthlySpread + 0.005 && semiMonthlyDays(run) != nil }
        return true
    }

    /// The two days of the month a twice-monthly stream lands on, or nil when
    /// its days don't fall into exactly two tight groups (a biweekly stream
    /// drifts through the month instead). A month-end group reads as 31.
    static func semiMonthlyDays(_ run: [Txn]) -> (Int, Int)? {
        let days = run.compactMap { WebCompat.parseDay($0.date) }.map { $0.2 }.sorted()
        var groups: [[Int]] = []
        for d in days {
            if let last = groups.last?.last, d - last <= 4 { groups[groups.count - 1].append(d) } else { groups.append([d]) }
        }
        guard groups.count == 2, groups.allSatisfy({ $0.last! - $0.first! <= 4 }) else { return nil }
        func anchor(_ g: [Int]) -> Int {
            if g.allSatisfy({ $0 >= 28 }) { return 31 }
            // The most recent day in the group, as charged.
            let recent = run.reversed().compactMap { WebCompat.parseDay($0.date)?.2 }.first { g.contains($0) }
            return recent ?? g.last!
        }
        return (anchor(groups[0]), anchor(groups[1]))
    }

    // ── Shaping the stream ───────────────────────────────────────────

    private static func stream(_ run: [Txn], _ f: Frequency, today: String) -> Stream {
        let last = run.last!
        let sign: Double = last.amount > 0 ? 1 : -1
        let amounts = run.map { abs($0.amount) }
        let next = predictNext(run, f) ?? last.date
        let stopAfter = RecurringDates.addDays(next, Int(f.period.rounded(.up))) ?? next
        let stopped = today > stopAfter
        return Stream(
            id: "", accountId: last.accountId, direction: sign > 0 ? "outflow" : "inflow",
            description: last.name,
            merchantName: TransactionNames.clean(name: last.name, merchantName: last.merchantName),
            merchantKey: "",
            category: run.reversed().compactMap(\.category).first,
            frequency: f,
            averageAmount: sign * predictedAmount(amounts),
            lastAmount: last.amount,
            lastDate: last.date, firstDate: run.first!.date,
            predictedNextDate: next,
            isActive: !stopped,
            status: stopped ? "TOMBSTONED" : run.count < f.minOccurrences + 2 ? "EARLY_DETECTION" : "MATURE",
            occurrences: run.count,
            transactionIds: run.map(\.id),
            isoCurrencyCode: last.isoCurrencyCode,
            minCents: WebCompat.cents(amounts.min() ?? 0))
    }

    /// Positive dollars the next charge should be (see the type's rules).
    static func predictedAmount(_ amounts: [Double]) -> Double {
        guard let latest = amounts.last else { return 0 }
        func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= Thresholds.sameAmount * max(a, b) }
        let run = Array(amounts.reversed().prefix { close($0, latest) })
        if run.count >= 2 { return round2(run.reduce(0, +) / Double(run.count)) }
        let n = amounts.count
        if n >= 3, close(amounts[n - 2], amounts[n - 3]) { return latest } // a clean price step
        let tail = amounts.suffix(Thresholds.varyingMeanOf)
        return round2(tail.reduce(0, +) / Double(tail.count))
    }

    private static func round2(_ x: Double) -> Double { (x * 100).rounded() / 100 }

    /// The date after the run's last charge, one period on.
    static func predictNext(_ run: [Txn], _ f: Frequency) -> String? {
        guard let last = run.last?.date, let lastOrd = RecurringDates.ordinal(last) else { return nil }
        switch f {
        case .weekly: return RecurringDates.label(lastOrd + 7)
        case .biweekly: return RecurringDates.label(lastOrd + 14)
        case .semiMonthly:
            guard let (a, b) = semiMonthlyDays(run), let (y, m, _) = WebCompat.parseDay(last) else { return nil }
            let thisMonth = String(format: "%04d-%02d-01", y, m)
            let candidates = [0, 1, 2].flatMap { step in [a, b].compactMap { RecurringDates.addMonths(thisMonth, step, anchorDay: $0) } }
            return candidates.compactMap { c -> (Int, String)? in RecurringDates.ordinal(c).map { ($0, c) } }
                .filter { $0.0 - lastOrd > 5 }
                .min { $0.0 < $1.0 }?.1
        case .monthly, .quarterly, .annually:
            let step = f.months!
            let recentDays = run.suffix(3).compactMap { WebCompat.parseDay($0.date)?.2 }
            let anchor: Int
            if recentDays.allSatisfy({ $0 >= 28 }) {
                anchor = 31
            } else {
                // The most common recent day; ties go to the latest.
                var counts: [Int: Int] = [:]
                for d in recentDays { counts[d, default: 0] += 1 }
                let best = counts.values.max() ?? 1
                anchor = recentDays.reversed().first { counts[$0] == best } ?? recentDays.last!
            }
            var next = RecurringDates.addMonths(last, step, anchorDay: anchor)
            // Charged early (the 30th for a bill due the 1st): don't predict days later.
            if let n = next, let d = RecurringDates.diff(last, n), Double(d) < f.period / 2 {
                next = RecurringDates.addMonths(last, step * 2, anchorDay: anchor)
            }
            return next
        }
    }
}
