import Foundation

/// Recurring-stream arithmetic and triage: a port of web/lib/recurring.ts.
///
/// Pure, over plain values, so the normalisation factors, the overdue boundary
/// and the label fallback are testable without a store. Both provider-supplied
/// streams and the ones `RecurringDetector` finds go through these.
enum RecurringMath {
    /// The fields of a stream these helpers read — web `RecurringRow`.
    struct Row: Equatable {
        var id: String
        var direction: String?
        var description: String?
        var merchantName: String?
        var userLabel: String?
        var frequency: String?
        var averageAmount: Double?
        var predictedNextDate: String?
    }

    /// Payments per month for each frequency (web `PER_MONTH`). Weekly and
    /// biweekly use 52/12 and 26/12, not 4 and 2. UNKNOWN is deliberately
    /// absent, and so is QUARTERLY: the web has no factor for it, so a
    /// detected quarterly stream counts as irregular there and here alike.
    static let perMonth: [String: Double] = [
        "WEEKLY": 52.0 / 12.0,
        "BIWEEKLY": 26.0 / 12.0,
        "SEMI_MONTHLY": 2,
        "MONTHLY": 1,
        "ANNUALLY": 1.0 / 12.0,
    ]

    /// What a stream costs per month, or nil when its frequency can't be
    /// normalised — an irregular stream is unknown, not free.
    static func monthlyEquivalent(frequency: String?, averageAmount: Double?) -> Double? {
        guard let f = frequency, let factor = perMonth[f] else { return nil }
        return abs(averageAmount ?? 0) * factor
    }

    struct MonthlyTotal: Equatable {
        /// Sum of the normalisable streams.
        var total: Double
        /// Streams whose frequency has no monthly equivalent, and so aren't in it.
        var irregular: Int
    }

    static func monthlyCommitment(_ rows: [Row]) -> MonthlyTotal {
        var out = MonthlyTotal(total: 0, irregular: 0)
        for r in rows {
            if let m = monthlyEquivalent(frequency: r.frequency, averageAmount: r.averageAmount) { out.total += m } else { out.irregular += 1 }
        }
        return out
    }

    struct DueSplit: Equatable {
        /// Predicted date has passed with no matching charge seen.
        var overdue: [Row] = []
        /// Due within `soonDays`.
        var soon: [Row] = []
        /// Everything else, including streams with no prediction at all.
        var later: [Row] = []
    }

    /// Split streams by where their predicted date falls relative to today
    /// (web `splitByDue`). "Overdue" means unconfirmed, not missed.
    static func splitByDue(_ rows: [Row], today: String, soonDays: Int = 7) -> DueSplit {
        let horizon = RecurringDates.addDays(today, soonDays) ?? today
        var split = DueSplit()
        for r in rows {
            guard let due = r.predictedNextDate else { split.later.append(r); continue }
            if due < today { split.overdue.append(r) } else if due <= horizon { split.soon.append(r) } else { split.later.append(r) }
        }
        // JS sort is stable; keep input order on ties.
        func byDate(_ xs: [Row]) -> [Row] {
            xs.enumerated().sorted { a, b in
                let l = a.element.predictedNextDate ?? "9999", r = b.element.predictedNextDate ?? "9999"
                return l != r ? l < r : a.offset < b.offset
            }.map(\.element)
        }
        split.overdue = byDate(split.overdue)
        split.soon = byDate(split.soon)
        split.later = byDate(split.later)
        return split
    }

    /// Whole days a predicted date is past `today`. Zero when it isn't.
    static func daysLate(_ predicted: String?, today: String) -> Int {
        guard let predicted, predicted < today, let d = RecurringDates.diff(predicted, today) else { return 0 }
        return d
    }

    /// The name to show for a stream (web `streamLabel`): the user's label,
    /// else the merchant, else the cleaned descriptor flagged as needing a name.
    static func streamLabel(userLabel: String?, merchantName: String?, description: String?) -> (name: String, needsName: Bool) {
        func trimmed(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
        if let label = trimmed(userLabel) { return (label, false) }
        if let merchant = trimmed(merchantName) { return (merchant, false) }
        if let d = trimmed(description) { return (cleanDescriptor(d), true) }
        return ("Unnamed stream", true)
    }

    /// web/lib/display-names.ts `cleanDescriptor`: a specific grammar when one
    /// matches (TransactionNames.parseDescriptor), else the generic pass —
    /// confirmation numbers, masked account digits and rail codes stripped,
    /// then soft title case.
    static func cleanDescriptor(_ raw: String) -> String {
        let parsed = TransactionNames.parseDescriptor(raw)
        if parsed.matched { return parsed.name }
        let input = parsed.name // already squashed
        if input.isEmpty { return input }
        var out = TransactionNames.replace(input, #"\b(?:conf|confirmation)#?\s*[:#]?\s*\S+"#, "", caseInsensitive: true)
        out = TransactionNames.replace(out, #"\bX{3,}[\dX]*\b"#, "", caseInsensitive: true)
        out = TransactionNames.replace(trimJunk(out), #"\b(?:WEB|PPD|CCD|TEL|ARC|POS|RECURRING|PMT INFO:.*)$"#, "",
                                       caseInsensitive: true, global: false)
        out = trimJunk(out)
        let titled = TransactionNames.softTitleCase(out)
        return titled.isEmpty ? input : titled
    }

    private static func trimJunk(_ s: String) -> String {
        let squashed = TransactionNames.replace(s, #"\s+"#, " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return TransactionNames.replace(squashed, #"^[\s;:,·\-–—]+|[\s;:,·\-–—]+$"#, "")
    }
}

/// Day-label arithmetic on "YYYY-MM-DD" strings, in the proleptic Gregorian
/// calendar with no time zone (the labels are calendar days, not instants).
enum RecurringDates {
    /// Days since 1970-01-01.
    static func ordinal(_ day: String) -> Int? {
        WebCompat.parseDay(day).map { WebCompat.daysFromCivil($0.0, $0.1, $0.2) }
    }

    /// Inverse of `ordinal` (H. Hinnant's civil_from_days).
    static func label(_ z0: Int) -> String {
        let z = z0 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func addDays(_ day: String, _ n: Int) -> String? { ordinal(day).map { label($0 + n) } }

    /// Whole days from `a` to `b` (positive when `b` is later).
    static func diff(_ a: String, _ b: String) -> Int? {
        guard let x = ordinal(a), let y = ordinal(b) else { return nil }
        return y - x
    }

    static func daysInMonth(_ year: Int, _ month: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    /// The day `months` after `day`'s month, on `anchorDay` clamped to that
    /// month's length (so a 31st biller lands on Feb 28, then Mar 31).
    static func addMonths(_ day: String, _ months: Int, anchorDay: Int) -> String? {
        guard let (y, m, _) = WebCompat.parseDay(day) else { return nil }
        let total = (y * 12 + (m - 1)) + months
        let ny = total / 12, nm = total % 12 + 1
        let d = min(max(anchorDay, 1), daysInMonth(ny, nm))
        return String(format: "%04d-%02d-%02d", ny, nm, d)
    }
}
