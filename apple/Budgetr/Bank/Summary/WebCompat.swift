import Foundation

/// The small pieces of JavaScript / SQLite behaviour the web summary pipeline
/// leans on, reproduced bit-for-bit so the phone's figures and strings equal
/// the Mac's. Every helper names the web construct it stands in for.
enum WebCompat {

    // ── Numbers ──────────────────────────────────────────────────────

    /// JS `Math.round`: halves round toward +∞ (`Math.round(-2.5) == -2`),
    /// unlike Swift's `.rounded()` which rounds them away from zero.
    static func jsRound(_ x: Double) -> Int {
        guard x.isFinite else { return 0 }
        let f = x.rounded(.down)
        return Int(x - f >= 0.5 ? f + 1 : f)
    }

    /// read-model.ts `cents`: dollars → integer cents, `Math.round(d * 100)`.
    static func cents(_ dollars: Double?) -> Int { jsRound((dollars ?? 0) * 100) }

    /// SQLite's `SUM()` over REAL values. Since 3.43 it accumulates with
    /// Kahan–Babuška–Neumaier compensation (`kahanBabuskaNeumaierStep` in
    /// func.c), so a plain left-to-right `+` can differ in the last bit.
    struct SQLSum {
        private var sum = 0.0
        private var err = 0.0
        mutating func add(_ x: Double) {
            let s = sum + x
            if abs(sum) > abs(x) { err += (sum - s) + x } else { err += (x - s) + sum }
            sum = s
        }
        var value: Double { err.isNaN ? sum : sum + err }
    }

    static func sqlSum<S: Sequence>(_ xs: S) -> Double where S.Element == Double {
        var s = SQLSum()
        for x in xs { s.add(x) }
        return s.value
    }

    /// JS `Number.prototype.toFixed(digits)`: the exact binary value, ties to
    /// the larger magnitude (printf's `%.Nf` ties to even, so it can't be used).
    static func toFixed(_ x: Double, _ digits: Int) -> String {
        guard x.isFinite else { return x.isNaN ? "NaN" : (x < 0 ? "-Infinity" : "Infinity") }
        let negative = x < 0
        // Apple's libc prints the exact decimal expansion; 60 places is far past
        // any digit that can decide a rounding at `digits` ≤ 4.
        let exact = String(format: "%.60f", abs(x))
        let parts = exact.split(separator: ".", maxSplits: 1)
        var intDigits = Array(parts[0])
        let frac = parts.count > 1 ? Array(parts[1]) : []
        var kept = Array(frac.prefix(digits))
        while kept.count < digits { kept.append("0") }
        let next = frac.count > digits ? frac[digits] : "0"
        if next >= "5" {
            var all = intDigits + kept
            var i = all.count - 1
            while i >= 0 {
                if all[i] == "9" { all[i] = "0"; i -= 1 } else {
                    all[i] = Character(String(all[i].wholeNumberValue! + 1)); break
                }
            }
            if i < 0 { all.insert("1", at: 0) }
            intDigits = Array(all.prefix(all.count - digits))
            kept = Array(all.suffix(digits))
        }
        var out = String(intDigits)
        if digits > 0 { out += "." + String(kept) }
        let isZero = out.allSatisfy { $0 == "0" || $0 == "." }
        return (negative && !isZero ? "-" : "") + out
    }

    /// `Intl.NumberFormat("en-US")`-style rendering: ICU formats a double from
    /// its shortest round-trip digits, rounds half-expand, groups thousands.
    static func formatDecimal(_ x: Double, minFraction: Int, maxFraction: Int, grouping: Bool = true) -> String {
        guard x.isFinite else { return "NaN" }
        var value = Decimal(string: "\(abs(x))", locale: Locale(identifier: "en_US_POSIX")) ?? Decimal(abs(x))
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, maxFraction, .plain)
        // Decimal → plain digits without exponent.
        let s = NSDecimalNumber(decimal: rounded).stringValue // e.g. "1234.5"
        let parts = s.split(separator: ".", maxSplits: 1)
        var intPart = String(parts[0])
        var fracPart = parts.count > 1 ? String(parts[1]) : ""
        while fracPart.count > minFraction, fracPart.hasSuffix("0") { fracPart.removeLast() }
        while fracPart.count < minFraction { fracPart.append("0") }
        if grouping, intPart.count > 3 {
            var grouped = ""
            for (i, ch) in intPart.reversed().enumerated() {
                if i > 0, i % 3 == 0 { grouped.append(",") }
                grouped.append(ch)
            }
            intPart = String(grouped.reversed())
        }
        let body = fracPart.isEmpty ? intPart : "\(intPart).\(fracPart)"
        let isZero = rounded == 0
        return (x < 0 && !isZero ? "-" : "") + body
    }

    /// anomalies.ts `fmt`: USD, whole dollars when the amount is whole.
    static func usd(_ n: Double) -> String {
        let whole = n.truncatingRemainder(dividingBy: 1) == 0
        let body = formatDecimal(abs(n), minFraction: whole ? 0 : 2, maxFraction: whole ? 0 : 2)
        return (n < 0 ? "-$" : "$") + body
    }

    /// read-model.ts `qtyLabel`: `toLocaleString("en-US", { maximumFractionDigits: 4 })`.
    static func quantityLabel(_ q: Double) -> String {
        formatDecimal(q, minFraction: 0, maxFraction: 4)
    }

    // ── Strings ──────────────────────────────────────────────────────

    /// JS `a < b` on strings: UTF-16 code-unit order.
    static func jsLess(_ a: String, _ b: String) -> Bool {
        a.utf16.lexicographicallyPrecedes(b.utf16)
    }

    /// SQLite `ORDER BY` under the default BINARY collation: UTF-8 byte order.
    static func sqlLess(_ a: String, _ b: String) -> Bool {
        a.utf8.lexicographicallyPrecedes(b.utf8)
    }

    // ── Days ─────────────────────────────────────────────────────────
    // Every day on the wire is a YYYY-MM-DD label stamped at 00:00 UTC
    // (read-model.ts `dayToUnix`), whatever zone "today" is judged in.

    /// `Math.floor(Date.parse(`${day}T00:00:00Z`) / 1000)`; nil when malformed
    /// (the web would throw on the NaN in buildSummary).
    static func dayToUnix(_ day: String) -> Int? {
        guard let (y, m, d) = parseDay(day) else { return nil }
        return daysFromCivil(y, m, d) * 86_400
    }

    static func parseDay(_ day: String) -> (Int, Int, Int)? {
        let bytes = Array(day.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else { return nil }
        func num(_ r: Range<Int>) -> Int? {
            var v = 0
            for i in r { guard (48...57).contains(bytes[i]) else { return nil }; v = v * 10 + Int(bytes[i] - 48) }
            return v
        }
        guard let y = num(0..<4), let m = num(5..<7), let d = num(8..<10),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        return (y, m, d)
    }

    /// Days since 1970-01-01 for a proleptic-Gregorian date (H. Hinnant).
    static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (m + 9) % 12
        let doy = (153 * mp + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// SQLite `julianday(b) - julianday(a)` for two day labels.
    static func dayDiff(_ a: String, _ b: String) -> Int? {
        guard let ua = dayToUnix(a), let ub = dayToUnix(b) else { return nil }
        return (ub - ua) / 86_400
    }
}

/// "What day / month is it" for the summary: the web judges these in UTC
/// (SQLite's `'now'`, `Date#toISOString`, `Date.UTC`), so production uses UTC
/// too; the zone is injectable for tests and for a future device-zone mode.
struct SummaryClock {
    let now: Date
    let calendar: Calendar

    init(now: Date, timeZone: TimeZone) {
        self.now = now
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        calendar = cal
    }

    var unix: Int { Int(now.timeIntervalSince1970.rounded(.down)) }

    func day(_ date: Date) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// `date('now')`.
    var today: String { day(now) }
    /// `strftime('%Y-%m', 'now')`.
    var month: String { String(today.prefix(7)) }

    /// `date('now', '±N days')`.
    func day(offset days: Int) -> String {
        day(calendar.date(byAdding: .day, value: days, to: now) ?? now)
    }

    /// The first day of the month before this one (the `ledger` window start).
    var firstOfLastMonth: String {
        let c = calendar.dateComponents([.year, .month], from: now)
        var y = c.year ?? 1970, m = (c.month ?? 1) - 1
        if m < 1 { m = 12; y -= 1 }
        return String(format: "%04d-%02d-01", y, m)
    }
}
