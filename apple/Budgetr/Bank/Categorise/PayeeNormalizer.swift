import Foundation

/// A stable lookup key for a transaction's payee.
///
/// The key is what the bundled merchant table, the on-device result cache, the
/// remote lookup and its server cache all agree on, and it is the ONLY text the
/// remote lookup ever sends. It is built in two steps:
///
/// 1. `TransactionNames.clean(name:merchantName:)` — the tape's merchant label
///    (the bank's merchant name when given, else the descriptor grammars and
///    the generic pass: `*` removed, a leading processor code dropped, numbers
///    and reference tokens removed).
/// 2. `normalize(_:)` on the result, applying these rules in order:
///    - lower-case; `·`, `→`, `←` and every other punctuation become spaces,
///      except `'` and `&` which are deleted (`trader joe's` → `trader joes`,
///      `at&t` → `att`);
///    - `www.` and a `.com/.net/.org/.co/.io/.us` suffix on a word are dropped
///      (`amazon.com` → `amazon`);
///    - any token containing a digit is dropped (store numbers, refs, dates —
///      `#123`, `0042`, `2k4xy`);
///    - leading processor / card-rail prefixes are dropped, repeatedly
///      (`sq`, `tst`, `toast`, `pp`, `paypal`, `pypl`, `sp`, `pos`, `py`, `dd`,
///      `ic`, `cke`, `purchase`, `debit`, `checkcard`, `recurring`, …) — as
///      long as something remains after them;
///    - trailing location tokens are dropped, repeatedly: a two-letter US state
///      code, a common city abbreviation (`sf`, `nyc`, …) or a common US city
///      name (`san francisco`, `new york`, …) — again only while at least one
///      token remains;
///    - whitespace collapsed; the result is capped at 80 characters on a token
///      boundary (the server's per-payee limit).
///
/// "SQ *BLUE BOTTLE #123 SF" → `blue bottle`; "Blue Bottle Coffee" →
/// `blue bottle coffee`. The two keys share a token prefix, which is how the
/// bundled table and the cache treat them as the same merchant
/// (`BundledMerchantTable.lookup` matches the longest table entry that is a
/// whole-token prefix of the key).
///
/// Pure and deterministic; a key is never empty (nil instead).
enum PayeeNormalizer {
    static let maxLength = 80

    /// The key for a transaction, or nil when nothing meaningful is left.
    static func key(name: String, merchantName: String? = nil) -> String? {
        let cleaned = TransactionNames.clean(name: name, merchantName: merchantName)
        return normalize(cleaned)
    }

    /// Normalises already-clean payee text (used for table entries and by
    /// `key(name:merchantName:)`). Idempotent: `normalize(normalize(x)!) == normalize(x)`.
    static func normalize(_ text: String) -> String? {
        var s = text.lowercased()
        s = s.replacingOccurrences(of: "www.", with: " ")
        s = TransactionNames.replace(s, #"\.(?:com|net|org|co|io|us)\b"#, " ")
        s = s.replacingOccurrences(of: "'", with: "")
        s = s.replacingOccurrences(of: "\u{2019}", with: "")
        s = s.replacingOccurrences(of: "&", with: "")
        // Everything that isn't a letter or digit separates tokens.
        s = String(s.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })

        var tokens = s.split(separator: " ").map(String.init).filter { tok in
            !tok.contains(where: { $0.isNumber })
        }

        while tokens.count > 1, processorPrefixes.contains(tokens[0]) {
            tokens.removeFirst()
        }
        stripTrailingLocation(&tokens)

        guard !tokens.isEmpty else { return nil }
        var out = ""
        for tok in tokens {
            let next = out.isEmpty ? tok : out + " " + tok
            if next.count > maxLength { break }
            out = next
        }
        if out.isEmpty { out = String(tokens[0].prefix(maxLength)) }
        return out
    }

    /// Whole-token prefixes of a key, longest first: `a b c` → `a b c`, `a b`, `a`.
    static func tokenPrefixes(of key: String) -> [String] {
        let tokens = key.split(separator: " ")
        return (1...max(tokens.count, 1)).reversed().compactMap { n in
            n <= tokens.count ? tokens.prefix(n).joined(separator: " ") : nil
        }
    }

    // ── Rules data ────────────────────────────────────────────────────

    static let processorPrefixes: Set<String> = [
        "sq", "sqc", "tst", "toast", "pp", "paypal", "pypl", "sp", "pos", "py", "dd",
        "ic", "cke", "ckecom", "purchase", "debit", "checkcard", "recurring",
        "pmt", "pymt", "eft", "ppd", "ccd", "pre", "authorized",
    ]

    private static let states: Set<String> = [
        "ak", "al", "ar", "az", "ca", "co", "ct", "dc", "de", "fl", "ga", "hi", "ia", "id",
        "il", "in", "ks", "ky", "la", "ma", "md", "me", "mi", "mn", "mo", "ms", "mt", "nc",
        "nd", "ne", "nh", "nj", "nm", "nv", "ny", "oh", "ok", "or", "pa", "ri", "sc", "sd",
        "tn", "tx", "ut", "va", "vt", "wa", "wi", "wv", "wy", "usa",
    ]

    private static let cityAbbreviations: Set<String> = [
        "sf", "nyc", "atl", "chi", "phx", "sea", "pdx", "bos", "den", "slc", "lv", "sfo", "lax",
    ]

    /// Multi-word city names as token arrays, longest first so "south san
    /// francisco" wins over "san francisco".
    private static let cities: [[String]] = [
        "south san francisco", "san francisco", "new york", "los angeles", "san diego",
        "san jose", "las vegas", "salt lake city", "salt lake", "st louis", "saint louis",
        "kansas city", "oklahoma city", "new orleans", "fort worth", "el paso",
        "chicago", "houston", "phoenix", "philadelphia", "dallas", "austin", "seattle",
        "denver", "boston", "atlanta", "miami", "portland", "detroit", "nashville",
        "brooklyn", "oakland", "berkeley", "sacramento", "minneapolis", "charlotte",
        "orlando", "tampa", "pittsburgh", "cleveland", "baltimore", "columbus",
        "indianapolis", "milwaukee", "raleigh", "honolulu", "manhattan", "queens",
        "washington", "arlington", "cambridge", "pasadena", "irvine", "scottsdale",
        "tucson", "albuquerque", "boulder", "anchorage", "omaha", "richmond",
        "jacksonville", "memphis", "louisville", "cincinnati", "palo alto",
        "mountain view", "santa monica", "san mateo", "redwood city", "sunnyvale",
    ].map { $0.split(separator: " ").map(String.init) }
     .sorted { $0.count > $1.count }

    private static func stripTrailingLocation(_ tokens: inout [String]) {
        var changed = true
        while changed, tokens.count > 1 {
            changed = false
            if let last = tokens.last, states.contains(last) || cityAbbreviations.contains(last) {
                tokens.removeLast(); changed = true; continue
            }
            for city in cities where tokens.count > city.count && Array(tokens.suffix(city.count)) == city {
                tokens.removeLast(city.count); changed = true; break
            }
        }
    }
}
