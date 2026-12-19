import Foundation

/// Port of web/lib/anomalies.ts `detectAnomalies` (spike, duplicate, creep,
/// trial; dismissed / snoozed keys suppressed; most severe first).
///
/// Like the web it reads every transaction — excluded accounts included — and
/// only settled ones, whatever the "count pending" preference says.
enum AnomalyDetector {
    enum Kind: String { case spike, duplicate, creep, trial }
    enum Severity: Int { case high = 0, medium = 1, low = 2 }

    struct Alert: Equatable {
        let key: String
        let kind: Kind
        let severity: Severity
        let title: String
        let detail: String
        /// YYYY-MM-DD, when the alert is about a day.
        let date: String?
    }

    static let spikeFloor = 40.0
    static let duplicateFloor = 15.0
    static let spikeRatio = 3.0
    static let creepRatio = 1.15
    static let trialFloor = 5.0

    static func detect(_ ledger: SummaryLedger, clock: SummaryClock) -> [Alert] {
        let all = spikes(ledger, clock) + duplicates(ledger, clock) + creep(ledger) + trials(ledger, clock)
        let today = clock.today
        let suppressed = Set(ledger.dismissed.filter { $0.snoozeUntil == nil || $0.snoozeUntil! >= today }.map(\.alertKey))
        // JS Array#sort is stable: equal severities keep detector order.
        return all.enumerated()
            .filter { !suppressed.contains($0.element.key) }
            .sorted { ($0.element.severity.rawValue, $0.offset) < ($1.element.severity.rawValue, $1.offset) }
            .map(\.element)
    }

    /// `COALESCE(NULLIF(t.merchant_name, ''), t.name)`.
    static func vendorKey(_ t: SummaryLedger.Transaction) -> String {
        if let m = t.merchantName, !m.isEmpty { return m }
        return t.name
    }

    // ── spike ────────────────────────────────────────────────────────

    static func spikes(_ ledger: SummaryLedger, _ clock: SummaryClock) -> [Alert] {
        let d30 = clock.day(offset: -30), d120 = clock.day(offset: -120)
        struct Acc { var recent = WebCompat.SQLSum(); var base = WebCompat.SQLSum() }
        var byVendor: [String: Acc] = [:]
        var order: [String] = []
        for t in ledger.transactions where !t.pending && t.amount > 0 && t.date >= d120 {
            let k = vendorKey(t)
            if byVendor[k] == nil { byVendor[k] = Acc(); order.append(k) }
            if t.date >= d30 { byVendor[k]!.recent.add(t.amount) } else { byVendor[k]!.base.add(t.amount) }
        }
        let rows: [(vendor: String, recent: Double, baseline: Double)] = order.compactMap { k in
            let a = byVendor[k]!
            let recent = a.recent.value, baseline = a.base.value / 3.0
            guard recent >= spikeFloor, baseline > 0, recent >= baseline * spikeRatio else { return nil }
            return (k, recent, baseline)
        }
        .sorted { $0.recent > $1.recent || ($0.recent == $1.recent && WebCompat.sqlLess($0.vendor, $1.vendor)) }

        let bucket = clock.month
        return rows.map { r in
            let ratio = r.recent / r.baseline
            return Alert(
                key: "spike:\(r.vendor):\(bucket)",
                kind: .spike,
                severity: ratio >= 5 ? .high : .medium,
                title: "\(WebCompat.toFixed(ratio, 1))× your usual at \(r.vendor)",
                detail: "You spent \(WebCompat.usd(r.recent)) in the last 30 days versus a typical \(WebCompat.usd(r.baseline)).",
                date: nil)
        }
    }

    // ── duplicate ────────────────────────────────────────────────────

    static func duplicates(_ ledger: SummaryLedger, _ clock: SummaryClock) -> [Alert] {
        let d90 = clock.day(offset: -90)
        let settled = ledger.transactions.filter { !$0.pending }
        var rows: [(vendor: String, amount: Double, first: String, second: String, txnId: String)] = []
        for a in settled where a.amount > duplicateFloor && a.date >= d90 {
            let va = vendorKey(a)
            for b in settled where WebCompat.sqlLess(a.id, b.id) && b.amount == a.amount && vendorKey(b) == va {
                guard let diff = WebCompat.dayDiff(a.date, b.date), abs(diff) <= 3 else { continue }
                rows.append((va, a.amount, a.date, b.date, b.id))
            }
        }
        rows.sort { $0.second > $1.second }
        return rows.map { r in
            Alert(key: "duplicate:\(r.vendor):\(r.txnId)",
                  kind: .duplicate,
                  severity: r.amount >= 100 ? .high : .medium,
                  title: "Possible duplicate charge at \(r.vendor)",
                  detail: "Two \(WebCompat.usd(r.amount)) charges on \(r.first) and \(r.second).",
                  date: r.second)
        }
    }

    // ── creep + trial (recurring streams) ────────────────────────────

    private static func outflowStreams(_ ledger: SummaryLedger) -> [SummaryLedger.Stream] {
        ledger.streams.filter { $0.isActive && $0.direction == "outflow" }
    }

    /// `COALESCE(NULLIF(r.merchant_name, ''), r.description)`, then `?? "a subscription"`.
    private static func streamName(_ s: SummaryLedger.Stream) -> String {
        if let m = s.merchantName, !m.isEmpty { return m }
        return s.description ?? "a subscription"
    }

    static func creep(_ ledger: SummaryLedger) -> [Alert] {
        outflowStreams(ledger).compactMap { s in
            let last = abs(s.lastAmount ?? 0), avg = abs(s.averageAmount ?? 0)
            guard avg > 0, last > 0, last >= avg * creepRatio, last - avg >= 1 else { return nil }
            let pct = ((last - avg) / avg) * 100
            let name = streamName(s)
            return Alert(key: "creep:\(s.id):\(WebCompat.toFixed(last, 2))",
                         kind: .creep,
                         severity: pct >= 30 ? .high : .medium,
                         title: "\(name) went up \(WebCompat.toFixed(pct, 0))%",
                         detail: "Latest charge \(WebCompat.usd(last)) is above the usual \(WebCompat.usd(avg)).",
                         date: s.lastDate)
        }
    }

    static func trials(_ ledger: SummaryLedger, _ clock: SummaryClock) -> [Alert] {
        let today = clock.today
        let in7 = clock.day(clock.now.addingTimeInterval(7 * 86_400))
        return outflowStreams(ledger).compactMap { s in
            guard let next = s.predictedNextDate, next >= today, next <= in7 else { return nil }
            let last = abs(s.lastAmount ?? 0)
            guard s.status == "EARLY_DETECTION" || last <= trialFloor else { return nil }
            let detail = last <= trialFloor
                ? "A trial (last charge \(WebCompat.usd(last))) is set to convert on \(next)."
                : "Newly detected charge expected on \(next)."
            return Alert(key: "trial:\(s.id):\(next)", kind: .trial, severity: .high,
                         title: "\(streamName(s)) is about to bill", detail: detail, date: next)
        }
    }
}
