import Foundation

// Mapping a SimpleFIN /accounts response into `BankSnapshot`. Port of the
// second half of web/lib/integrations/simplefin.ts (syncWindow, fetchDue,
// errorMessages, connectionLabel, toNumber, epochToDate, currencyCode,
// inferAccountType, storedBalance, mapTransaction) plus the account-row part of
// web/lib/simplefin-sync.ts writeAccountSet. Pure: parity-tested against
// Tests/Fixtures/simplefin-expected.json.
//
// The response is read with JSONSerialization rather than Codable because
// servers are loose about types (numbers as strings and vice versa, missing
// fields), and the web reads it just as loosely.

enum SimpleFINMapping {
    static let daySeconds = 86_400
    /// SimpleFIN servers reject a single request spanning more than this.
    static let maxWindowDays = 90
    /// Re-read this much of what the last sync already saw, so late posts land.
    static let overlapDays = 5
    /// Minimum time between two fetches for the same connection.
    static let minFetchIntervalSeconds = 60 * 60

    // ── Window + throttle ──────────────────────────────────────────────────

    /// The [start, end) window for the next /accounts request, unix seconds.
    static func syncWindow(lastFetchedAt: Int?, now: Int) -> (start: Int, end: Int) {
        let end = now + daySeconds
        let earliest = end - maxWindowDays * daySeconds
        guard let last = lastFetchedAt, last <= now else { return (earliest, end) }
        return (max(last - overlapDays * daySeconds, earliest), end)
    }

    /// SimpleFIN Bridge asks for at most this many days in one request (longer
    /// ranges draw a warning and "may be capped").
    static let maxRequestDays = 45

    /// `window` cut into consecutive requests of at most `maxRequestDays`,
    /// oldest first. A first sync (90 days) is two requests; a routine refresh
    /// is one.
    static func requestWindows(_ window: (start: Int, end: Int)) -> [(start: Int, end: Int)] {
        let step = maxRequestDays * daySeconds
        guard window.end - window.start > step else { return [window] }
        var out: [(start: Int, end: Int)] = []
        var from = window.start
        while from < window.end {
            let to = min(from + step, window.end)
            out.append((from, to))
            from = to
        }
        return out
    }

    /// Two answers for adjoining parts of one window, as one snapshot. Balances,
    /// holdings and names come from the later answer; transactions are the
    /// union (the later answer wins a row both carry); messages are kept once.
    static func merge(_ older: BankSnapshot, _ newer: BankSnapshot) -> BankSnapshot {
        var accounts = newer.accounts
        let index = Dictionary(uniqueKeysWithValues: accounts.enumerated().map { ($1.id, $0) })
        for old in older.accounts {
            guard let i = index[old.id] else { accounts.append(old); continue }
            let have = Set(accounts[i].transactions.map(\.id))
            accounts[i].transactions.append(contentsOf: old.transactions.filter { !have.contains($0.id) })
        }
        var messages = older.messages
        for m in newer.messages where !messages.contains(m) { messages.append(m) }
        return BankSnapshot(provider: newer.provider, fetchedAt: newer.fetchedAt,
                            windowStart: min(older.windowStart, newer.windowStart),
                            windowEnd: max(older.windowEnd, newer.windowEnd),
                            institutionName: newer.institutionName, accounts: accounts, messages: messages)
    }

    /// Whether a fetch is allowed now, given the last one.
    static func fetchDue(lastFetchedAt: Int?, now: Int) -> Bool {
        guard let last = lastFetchedAt, last <= now else { return true }
        return now - last >= minFetchIntervalSeconds
    }

    // ── Scalars ────────────────────────────────────────────────────────────

    /// Parse a SimpleFIN numeric value (JSON number or numeric string, commas
    /// allowed). Nil when absent or unreadable — JS `toNumber`.
    static func toNumber(_ value: Any?) -> Double? {
        switch value {
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            let d = n.doubleValue
            return d.isFinite ? d : nil
        case let s as String:
            if s.isEmpty { return nil }
            let t = s.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            if t.isEmpty { return 0 } // JS Number("  ") === 0
            guard let d = Double(t), d.isFinite else { return nil }
            return d
        default:
            return nil
        }
    }

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    /// Unix seconds → "YYYY-MM-DD" (UTC).
    static func epochToDate(_ seconds: Double) -> String {
        let c = utc.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: seconds))
        return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
    }

    /// ISO 4217 code, or nil for a custom (URL) currency.
    static func currencyCode(_ currency: Any?) -> String? {
        guard let c = (currency as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              SimpleFINSetup.matches(c, "^[A-Z]{3}$")
        else { return nil }
        return c
    }

    // ── Accounts ───────────────────────────────────────────────────────────

    private static let typeRules: [(pattern: String, type: String, subtype: String?)] = [
        (#"\b(mortgage|heloc)\b"#, "loan", "mortgage"),
        (#"\b(auto loan|car loan|vehicle loan)\b"#, "loan", "auto"),
        (#"\b(student loan)\b"#, "loan", "student"),
        (#"\b(loan|line of credit)\b"#, "loan", nil),
        (#"\b(checking|chequing|debit)\b"#, "depository", "checking"),
        (#"\b(credit card|card|visa|mastercard|amex|american express|discover|sapphire|freedom)\b"#, "credit", "credit card"),
        (#"\b(roth|ira)\b"#, "investment", "ira"),
        (#"\b401\s?\(?k\)?|\b403\s?\(?b\)?"#, "investment", "401k"),
        (#"\b(hsa)\b"#, "investment", "hsa"),
    ]

    /// Infer the Plaid account type from the name (holdings and a negative
    /// balance as tie-breakers) — web `inferAccountType`, rule for rule.
    static func inferAccountType(name: String, balance: Double?, hasHoldings: Bool = false) -> (type: String, subtype: String?) {
        let n = name.lowercased()
        for rule in typeRules where SimpleFINSetup.matches(n, rule.pattern) {
            return (rule.type, rule.subtype)
        }
        if SimpleFINSetup.matches(n, #"\b(brokerage|invest(ment|ing)?|individual|trading|stocks?|crypto)\b"#) || hasHoldings {
            return ("investment", "brokerage")
        }
        if SimpleFINSetup.matches(n, #"\b(savings?|money market|cd|certificate)\b"#) { return ("depository", "savings") }
        if let b = balance, b < 0 { return ("credit", nil) }
        return ("depository", nil)
    }

    /// Plaid-convention stored balance: liabilities flip to the positive amount
    /// owed, assets as-is; no -0.
    static func storedBalance(type: String, balance: Double?) -> Double? {
        guard let balance else { return nil }
        let v = (type == "credit" || type == "loan") ? -balance : balance
        return v == 0 ? 0 : v
    }

    static func accountRowId(_ sfinAccountId: String) -> String { "sfin:\(sfinAccountId)" }
    static func transactionRowId(_ sfinAccountId: String, _ sfinTxId: String) -> String {
        "sfin:\(sfinAccountId):\(sfinTxId)"
    }

    // ── Transactions ───────────────────────────────────────────────────────

    /// One SimpleFIN transaction → `BankTransaction` (nil if unusable) — web
    /// `mapTransaction`. `now` (unix seconds) dates a pending row that has no
    /// `transacted_at`.
    static func mapTransaction(accountId: String, currency: Any?, _ t: [String: Any], now: Double) -> BankTransaction? {
        guard let amount = toNumber(t["amount"]), let txId = idString(t["id"]) else { return nil }
        let posted = toNumber(t["posted"]) ?? 0
        let pending = truthy(t["pending"]) || posted == 0
        let transacted = toNumber(t["transacted_at"]) ?? 0
        let when = posted > 0 ? posted : (transacted > 0 ? transacted : now)
        let description = trimmed(t["description"])
        let payee = trimmed(t["payee"])
        let name = !description.isEmpty ? description : (!payee.isEmpty ? payee : "Transaction")
        let flipped = -amount
        return BankTransaction(
            id: transactionRowId(accountId, txId),
            accountId: accountRowId(accountId),
            amount: flipped == 0 ? 0 : flipped,
            isoCurrencyCode: currencyCode(currency),
            date: epochToDate(when),
            name: name,
            merchantName: payee.isEmpty ? nil : payee,
            pending: pending
        )
    }

    /// Brokerage positions some servers send (not in the v2 spec; the web
    /// ignores them). Best effort: rows without a symbol/id or share count are
    /// skipped.
    static func mapHoldings(accountId: String, accountCurrency: Any?, _ raw: [Any]) -> [BankHolding] {
        raw.compactMap { item -> BankHolding? in
            guard let h = item as? [String: Any], let qty = toNumber(h["shares"]) else { return nil }
            let symbol = trimmed(h["symbol"]).uppercased()
            let securityId: String
            if !symbol.isEmpty { securityId = "sfin:sym:\(symbol)" }
            else if let hid = idString(h["id"]) { securityId = "sfin:hold:\(accountId):\(hid)" }
            else { return nil }
            let value = toNumber(h["market_value"])
            let price = (value != nil && qty != 0) ? value! / qty : nil
            let rowAccount = accountRowId(accountId)
            let name = trimmed(h["description"])
            return BankHolding(
                id: "\(rowAccount):\(securityId)",
                accountId: rowAccount,
                securityId: securityId,
                symbol: symbol.isEmpty ? nil : symbol,
                name: name.isEmpty ? nil : name,
                quantity: qty,
                costBasis: toNumber(h["cost_basis"]),
                price: price,
                value: value,
                isoCurrencyCode: currencyCode(h["currency"]) ?? currencyCode(accountCurrency)
            )
        }
    }

    // ── Errors + label ─────────────────────────────────────────────────────

    /// The messages the server wants shown, verbatim — web `errorMessages`:
    /// v2 `errlist` (prefixed with the bank name when tied to a connection),
    /// else the deprecated v1 `errors` strings. De-duplicated by text, in order.
    static func errorMessages(_ set: [String: Any]) -> [BankProviderMessage] {
        var names: [String: String] = [:]
        for c in (set["connections"] as? [Any]) ?? [] {
            if let c = c as? [String: Any], let id = idString(c["conn_id"]), let name = c["name"] as? String {
                names[id] = name
            }
        }
        var out: [BankProviderMessage] = []
        for e in (set["errlist"] as? [Any]) ?? [] {
            guard let e = e as? [String: Any] else { continue }
            let code = (e["code"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let raw = (e["msg"] as? String) ?? code ?? ""
            let msg = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if msg.isEmpty { continue }
            let bank = idString(e["conn_id"]).flatMap { names[$0] }
            let text = (bank != nil && !bank!.isEmpty && !msg.contains(bank!)) ? "\(bank!): \(msg)" : msg
            out.append(BankProviderMessage(code: code, text: text, accountId: idString(e["account_id"]).map(accountRowId)))
        }
        if out.isEmpty {
            for s in (set["errors"] as? [Any]) ?? [] {
                let t = trimmed(s)
                if !t.isEmpty { out.append(BankProviderMessage(code: nil, text: t)) }
            }
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.text).inserted }
    }

    /// Connection display label — web `connectionLabel`.
    static func connectionLabel(_ set: [String: Any]) -> String {
        var names = ((set["connections"] as? [Any]) ?? []).compactMap { c -> String? in
            let n = trimmed((c as? [String: Any])?["name"])
            return n.isEmpty ? nil : n
        }
        if names.isEmpty {
            for a in (set["accounts"] as? [Any]) ?? [] {
                let n = trimmed(((a as? [String: Any])?["org"] as? [String: Any])?["name"])
                if !n.isEmpty { names.append(n) }
            }
        }
        var seen = Set<String>()
        let unique = names.filter { seen.insert($0).inserted }
        if unique.isEmpty { return "SimpleFIN" }
        if unique.count <= 3 { return unique.joined(separator: ", ") }
        return "\(unique.prefix(2).joined(separator: ", ")) +\(unique.count - 2) more"
    }

    // ── Whole response ─────────────────────────────────────────────────────

    /// A decoded /accounts body → `BankSnapshot`.
    /// - Parameters:
    ///   - window: the window that was requested (unix seconds).
    ///   - fetchedAt: when the response arrived; also the date of a pending row
    ///     with no `transacted_at`.
    /// - Throws: `.badResponse` when there is no `accounts` array.
    static func snapshot(from body: Any, window: (start: Int, end: Int), fetchedAt: Date) throws -> BankSnapshot {
        guard let set = body as? [String: Any], let rawAccounts = set["accounts"] as? [Any] else {
            throw BankSourceError.badResponse
        }
        var connNames: [String: String] = [:]
        for c in (set["connections"] as? [Any]) ?? [] {
            if let c = c as? [String: Any], let id = idString(c["conn_id"]) {
                let n = trimmed(c["name"])
                if !n.isEmpty { connNames[id] = n }
            }
        }
        let now = fetchedAt.timeIntervalSince1970.rounded(.down)

        var accounts: [BankAccount] = []
        for item in rawAccounts {
            guard let a = item as? [String: Any], let sfinId = idString(a["id"]) else { continue }
            let rawName = (a["name"] as? String) ?? ""
            let balance = toNumber(a["balance"])
            let rawHoldings = (a["holdings"] as? [Any]) ?? []
            let (type, subtype) = inferAccountType(name: rawName, balance: balance, hasHoldings: !rawHoldings.isEmpty)
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            let institution = idString(a["conn_id"]).flatMap { connNames[$0] }
                ?? { let o = trimmed((a["org"] as? [String: Any])?["name"]); return o.isEmpty ? nil : o }()
            let balanceDate = toNumber(a["balance-date"]).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
            let transactions = ((a["transactions"] as? [Any]) ?? []).compactMap { t -> BankTransaction? in
                guard let t = t as? [String: Any] else { return nil }
                return mapTransaction(accountId: sfinId, currency: a["currency"], t, now: now)
            }
            accounts.append(BankAccount(
                id: accountRowId(sfinId),
                name: name.isEmpty ? "Account" : name,
                institutionName: institution,
                type: type,
                subtype: subtype,
                currentBalance: storedBalance(type: type, balance: balance),
                availableBalance: storedBalance(type: type, balance: toNumber(a["available-balance"])),
                isoCurrencyCode: currencyCode(a["currency"]),
                balanceDate: balanceDate,
                transactions: transactions,
                holdings: mapHoldings(accountId: sfinId, accountCurrency: a["currency"], rawHoldings)
            ))
        }

        return BankSnapshot(
            provider: .simplefin,
            fetchedAt: fetchedAt,
            windowStart: Date(timeIntervalSince1970: TimeInterval(window.start)),
            windowEnd: Date(timeIntervalSince1970: TimeInterval(window.end)),
            institutionName: connectionLabel(set),
            accounts: accounts,
            messages: errorMessages(set)
        )
    }

    // ── Helpers ────────────────────────────────────────────────────────────

    /// A non-empty id as a string (servers send strings, occasionally numbers).
    static func idString(_ v: Any?) -> String? {
        switch v {
        case let s as String: return s.isEmpty ? nil : s
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() || n.doubleValue == 0 { return nil }
            return n.stringValue
        default: return nil
        }
    }

    private static func trimmed(_ v: Any?) -> String {
        ((v as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// JS truthiness for a decoded JSON value.
    private static func truthy(_ v: Any?) -> Bool {
        switch v {
        case let n as NSNumber: return n.doubleValue != 0
        case let s as String: return !s.isEmpty
        case nil, is NSNull: return false
        default: return true
        }
    }
}
