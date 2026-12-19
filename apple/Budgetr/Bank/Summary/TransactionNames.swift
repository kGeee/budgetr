import Foundation

/// The tape's merchant label: a port of web/lib/utils.ts `cleanTransactionName`
/// and the specific grammars of web/lib/display-names.ts `parseDescriptor`.
///
/// Known divergence: JS `\b` / `\s` are ASCII-only, ICU's are Unicode-aware, so
/// a descriptor with non-ASCII letters next to digits may clean differently.
enum TransactionNames {

    static func clean(name: String, merchantName: String?) -> String {
        if let m = merchantName?.trimmingCharacters(in: .whitespacesAndNewlines), !m.isEmpty { return m }

        let parsed = parseDescriptor(name)
        if parsed.matched { return parsed.name }

        // The legacy generic pass runs on the ORIGINAL descriptor, not parsed.name.
        var s = " \(name) "
        s = replace(s, #"\*+"#, " ")
        s = replace(s, #"^\s*(sq|tst|pp|paypal|pypl|sp|pos|cke|ic|ckecom)\b"#, " ", caseInsensitive: true, global: false)
        s = replace(s, #"#?\b\d[\d.\-/]{2,}\b"#, " ")
        s = replace(s, #"\b\d+\b"#, " ")
        s = replace(s, #"\b[A-Z]{2,}\d+[A-Z\d]*\b"#, " ")
        s = replace(s, #"\s{2,}"#, " ")
        s = jsTrim(s)
        if s.isEmpty { return jsTrim(name) }

        s = s.split(separator: " ", omittingEmptySubsequences: false).map { w -> String in
            let word = String(w)
            guard matches(word, #"^[A-Z]{3,}$"#) else { return word }
            return String(word.prefix(1)) + word.dropFirst().lowercased()
        }.joined(separator: " ")
        return s.isEmpty ? jsTrim(name) : s
    }

    // ── parseDescriptor (only the result when a specific rule matched) ──

    struct Parsed { let name: String; let matched: Bool }

    private static let masked = #"\bX{3,}[\dX]*\b"#
    private static let cardPrefix = #"^(?:PURCHASE|PMNT SENT|PMNT RCVD|CHECKCARD|DEBIT CARD|CREDIT CARD)\s+\d{4}\s+"#
    private static let trailingState = #"\s+(?:A[KLRZ]|C[AOT]|D[CE]|FL|GA|HI|I[ADLN]|K[SY]|LA|M[ADEINOST]|N[CDEHJMVY]|O[HKR]|PA|RI|S[CD]|T[NX]|UT|V[AT]|W[AIVY])$"#
    private static let keepUpper: Set<String> = [
        "ACH", "ATM", "IRS", "USA", "US", "LLC", "INC", "CO", "ID", "CHK", "SAV", "POS", "TV", "DVD", "HSA", "IRA",
    ]

    static func parseDescriptor(_ raw: String) -> Parsed {
        let input = squash(raw)
        if input.isEmpty { return Parsed(name: input, matched: false) }

        if let z = groups(input, #"^zelle\s+(?:payment|transfer)\s+(to|from)\s+(.+?)(?:\s+for\s+"([^"]*)")?[\s;,]*(?:conf(?:irmation)?#.*)?$"#, caseInsensitive: true) {
            let who = softTitleCase(trimJunk(z[2] ?? ""))
            let arrow = (z[1] ?? "").lowercased() == "from" ? "←" : "→"
            if let memo = z[3], !memo.isEmpty { return Parsed(name: "Zelle \(arrow) \(who) · \(memo)", matched: true) }
            return Parsed(name: "Zelle \(arrow) \(who)", matched: true)
        }

        if let a = groups(input, #"^(.+?)\s+DES:\s*([^:]*?)(?:\s+(?:ID|INDN|CO ID):.*)?$"#, caseInsensitive: true) {
            let originator = softTitleCase(trimJunk(a[1] ?? ""))
            let entry = trimJunk(replace(a[2] ?? "", #"\b(?:ID|INDN|CO)\b.*$"#, "", caseInsensitive: true, global: false))
            let railOnly = matches(entry, #"^(?:ACH\s*(?:PMT|PAYMENT)?|PAYMENT|PMT|TRANSFER|DEPOSIT)$"#, caseInsensitive: true)
            let meaningful = railOnly ? "" : softTitleCase(entry)
            return Parsed(name: meaningful.isEmpty ? originator : "\(originator) · \(meaningful)", matched: true)
        }

        if let k = groups(input, #"^KEEP\s?THE\s?CHANGE\b.*?\bACCT\s?(\d+)"#, caseInsensitive: true) {
            return Parsed(name: "Keep the Change → \(k[1] ?? "")", matched: true)
        }

        if let t = groups(input, #"^online\s+banking\s+transfer\s+(to|from)\s+(.+?)(?:\s+confirmation#.*)?$"#, caseInsensitive: true) {
            let arrow = (t[1] ?? "").lowercased() == "from" ? "←" : "→"
            return Parsed(name: "Transfer \(arrow) \(softTitleCase(trimJunk(t[2] ?? "")))", matched: true)
        }

        if let atm = groups(input, #"\bATM\b.*?\b(WITHDRWL|WITHDRAWAL|DEPOSIT)\b\s*(.*)$"#, caseInsensitive: true) {
            let kind = matches(atm[1] ?? "", "deposit", caseInsensitive: true) ? "ATM deposit" : "ATM withdrawal"
            let place = trimJunk(replace(atm[2] ?? "", masked, "", caseInsensitive: true))
            return Parsed(name: place.isEmpty ? kind : "\(kind) · \(softTitleCase(place))", matched: true)
        }

        if matches(input, cardPrefix, caseInsensitive: true) {
            var rest = replace(input, cardPrefix, "", caseInsensitive: true, global: false)
            rest = replace(rest, masked, "", caseInsensitive: true)
            rest = replace(trimJunk(rest), #"\bRECURRING\b\s*$"#, "", caseInsensitive: true, global: false)
            rest = replace(trimJunk(rest), trailingState, "", global: false)
            let name = softTitleCase(trimJunk(rest))
            return Parsed(name: name.isEmpty ? input : name, matched: true)
        }

        // The generic pass's output is never used by cleanTransactionName.
        return Parsed(name: input, matched: false)
    }

    static func softTitleCase(_ text: String) -> String {
        guard matches(text, #"^[^a-z]*$"#) else { return text }
        return splitWhitespace(text).map { word -> String in
            let bare = replace(word, #"[^A-Z0-9#]"#, "", caseInsensitive: true)
            if keepUpper.contains(bare) { return word }
            if matches(word, #"\d"#) { return word }
            return mapMatches(word, #"[A-Za-z']+"#) { w in String(w.prefix(1)).uppercased() + w.dropFirst().lowercased() }
        }.joined(separator: " ")
    }

    private static func squash(_ s: String) -> String { jsTrim(replace(s, #"\s+"#, " ")) }

    private static func trimJunk(_ s: String) -> String {
        replace(squash(s), #"^[\s;:,·\-–—]+|[\s;:,·\-–—]+$"#, "")
    }

    // ── Regex plumbing (JS `String.replace` semantics) ───────────────

    private static var cache: [String: NSRegularExpression] = [:]
    private static let lock = NSLock()

    private static func regex(_ pattern: String, _ ci: Bool) -> NSRegularExpression {
        let key = (ci ? "i:" : "s:") + pattern
        lock.lock(); defer { lock.unlock() }
        if let r = cache[key] { return r }
        // Patterns are literals in this file; a bad one is a programming error.
        let r = try! NSRegularExpression(pattern: pattern, options: ci ? [.caseInsensitive] : [])
        cache[key] = r
        return r
    }

    static func replace(_ s: String, _ pattern: String, _ with: String,
                        caseInsensitive: Bool = false, global: Bool = true) -> String {
        let re = regex(pattern, caseInsensitive)
        let ns = s as NSString
        let full = NSRange(location: 0, length: ns.length)
        if global {
            return re.stringByReplacingMatches(in: s, range: full, withTemplate: NSRegularExpression.escapedTemplate(for: with))
        }
        guard let m = re.firstMatch(in: s, range: full) else { return s }
        return ns.replacingCharacters(in: m.range, with: with)
    }

    static func matches(_ s: String, _ pattern: String, caseInsensitive: Bool = false) -> Bool {
        regex(pattern, caseInsensitive).firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
    }

    private static func groups(_ s: String, _ pattern: String, caseInsensitive: Bool = false) -> [String?]? {
        let ns = s as NSString
        guard let m = regex(pattern, caseInsensitive).firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    private static func mapMatches(_ s: String, _ pattern: String, _ f: (String) -> String) -> String {
        let ns = s as NSString
        var out = ""
        var last = 0
        for m in regex(pattern, false).matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            out += f(ns.substring(with: m.range))
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        return out
    }

    /// JS `split(/\s+/)`: a leading separator yields an empty first element.
    private static func splitWhitespace(_ s: String) -> [String] {
        let ns = s as NSString
        var out: [String] = []
        var last = 0
        for m in regex(#"\s+"#, false).matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out.append(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = m.range.location + m.range.length
        }
        out.append(ns.substring(from: last))
        return out
    }

    private static func jsTrim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
}
