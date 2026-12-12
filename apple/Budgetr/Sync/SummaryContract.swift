import Foundation

// The Summary the Mac publishes to the relay — `packages/core/src/contracts.ts`
// (SUMMARY_VERSION 2), as Codable. The phone is trusted glass, not a
// calculator: it renders what this carries and derives nothing financial from
// it beyond re-slicing (see CompanionModel). Optional fields are optional here
// for the same reason they are there — older writers simply omit them.

enum SummaryContract {
    static let version = 2

    enum Failure: Error, Equatable {
        /// Written by a newer budgetr than this build understands.
        case updateRequired
        /// Failed authentication: wrong key or tampered ciphertext.
        case tampered
        /// Decrypted, but not a summary this build can read.
        case invalid(String)
    }

    /// The relay's envelope (`envelope.ts`).
    struct Envelope: Codable {
        let v: Int
        let alg: String
        let nonce: String
        let ct: String
    }

    private struct VersionProbe: Decodable { let v: Int }

    /// Envelope JSON bytes → a validated summary. Every failure is one of three
    /// states the UI can say plainly; nothing partial is ever returned.
    static func open(_ envelopeJSON: Data, key: [UInt8]) throws -> Summary {
        guard let env = try? JSONDecoder().decode(Envelope.self, from: envelopeJSON) else {
            throw Failure.invalid("not an envelope")
        }
        guard env.v == 1, env.alg == "xsalsa20-poly1305" else { throw Failure.updateRequired }
        guard let nonce = Base64.decode(env.nonce), let boxed = Base64.decode(env.ct) else {
            throw Failure.tampered
        }
        let plaintext: [UInt8]
        do {
            plaintext = try SecretBox.open(boxed, nonce: nonce, key: key)
        } catch {
            throw Failure.tampered
        }
        return try decode(Data(plaintext))
    }

    /// Plain summary JSON → a summary, with the version gate first so a newer
    /// format reads as "update the app" rather than as corruption.
    static func decode(_ json: Data) throws -> Summary {
        guard let probe = try? JSONDecoder().decode(VersionProbe.self, from: json) else {
            throw Failure.invalid("no version")
        }
        if probe.v > version { throw Failure.updateRequired }
        guard probe.v == version else { throw Failure.invalid("unsupported version \(probe.v)") }
        do {
            return try JSONDecoder().decode(Summary.self, from: json)
        } catch {
            throw Failure.invalid(String(describing: error))
        }
    }
}

struct Summary: Codable, Equatable {
    let v: Int
    /// Unix seconds — when the Mac generated it.
    let asOf: Int
    var appliedOpIds: [String]
    var netWorth: NetWorth
    let accounts: [Account]
    let budgets: [Budget]
    /// Most recent first, capped (~40) — a tape, not the ledger.
    let recent: [Txn]
    /// Descending by value.
    var positions: [Position]
    let alerts: [Alert]
    var investments: Investments?
    let spendByDay: [SparkPoint]?
    let categories: [Category]?
    /// Budget month, budgeted categories only — what the desktop's Budgets
    /// pace line plots. Absent from older Macs.
    var budgetSpendByDay: [SparkPoint]? = nil
    /// The same series without fixed budgets — the Mac's "Flexible pace" line.
    /// Present only when at least one budget is marked fixed.
    var flexibleSpendByDay: [SparkPoint]? = nil
    /// The unit price each position was valued at when the Mac published — what
    /// lets the phone move a value with the market until the next sync. Only
    /// positions that are purely units of one quoted symbol are listed.
    var positionPx: [PositionPx]? = nil
    /// Every transaction from the first day of last month on, most recent
    /// first. Absent from a Mac older than 0.17, which sends only `recent`.
    var ledger: [Txn]? = nil

    /// The transactions to show: two full months when the Mac sends them,
    /// otherwise the capped recent tape.
    var tape: [Txn] { ledger ?? recent }
    /// True when `tape` is complete for this month and last, not a sample.
    var hasFullLedger: Bool { ledger != nil }
    // v2 — shared expenses. Absent on installs that have never split a bill.
    var people: [Person]?
    /// Most recent first.
    var shared: [SharedExpense]?
    /// Inflows the Mac thinks are paybacks, pending confirmation there.
    var settleSuggestions: [SettleSuggestion]?
    /// The newest outbox the Mac applies; nil from a Mac that predates the
    /// field, which reads v2 only. Gates what the phone sends (`OutboxContract.partition`).
    var outboxVersion: Int? = nil
    /// Year / quarter recaps, newest first. Every figure is the Mac's; nil from
    /// a Mac that predates the field.
    var recaps: [Recap]? = nil
    /// Dealer gamma for the nearest expiry of the symbols last opened on the
    /// Mac's Gamma desk, newest first. Market-wide figures only; nil from a Mac
    /// that predates the field or never opened the desk.
    var gamma: [Gamma]? = nil

    /// One symbol's nearest-expiry gamma. Prices are cents; gamma figures are
    /// whole dollars of dealer exposure per 1% move (calls +, puts −).
    struct Gamma: Codable, Equatable, Identifiable {
        var id: String { ticker }
        let ticker: String
        /// Unix seconds of the snapshot the Mac read this from.
        let asOf: Int
        /// YYYY-MM-DD.
        let expiries: [String]
        let spot: Int
        let call: Int
        let put: Int
        let net: Int
        let callWall: Int?
        let putWall: Int?
        let flip: Int?
        /// Ascending by strike, centred on spot.
        let rows: [Strike]
        /// Net through the session, ascending.
        let session: [Point]

        struct Strike: Codable, Equatable, Identifiable {
            var id: Int { strike }
            let strike: Int
            let call: Int
            let put: Int
            let net: Int
        }

        struct Point: Codable, Equatable {
            let t: Int
            let net: Int
            let spot: Int
        }

        /// A snapshot older than this is shown as a record, not as the market.
        static let staleAfter = 20 * 60

        func isStale(now: Int) -> Bool { now - asOf > Self.staleAfter }

        /// The largest single call or put figure on the ladder: the bars' scale.
        var peak: Int { rows.map { max(abs($0.call), abs($0.put)) }.max() ?? 0 }

        /// 1_240_000_000 → "$1.24B". Magnitude only; the caller adds a sign.
        static func compact(_ dollars: Int) -> String {
            let v = Double(abs(dollars))
            func fmt(_ x: Double, _ unit: String) -> String {
                let digits = x >= 100 ? 0 : x >= 10 ? 1 : 2
                return "$" + String(format: "%.\(digits)f", x) + unit
            }
            if v >= 1e9 { return fmt(v / 1e9, "B") }
            if v >= 1e6 { return fmt(v / 1e6, "M") }
            if v >= 1e3 { return fmt(v / 1e3, "K") }
            return "$" + String(Int(v))
        }

        /// The ladder's tighter form: "$238M", "$7M", "$1.1B", "$1.74B".
        static func short(_ dollars: Int) -> String {
            let v = Double(abs(dollars))
            if v >= 1e9 {
                var body = String(format: "%.2f", v / 1e9)
                while body.hasSuffix("0") { body.removeLast() }
                if body.hasSuffix(".") { body.removeLast() }
                return "$" + body + "B"
            }
            if v >= 1e6 { return "$" + String(Int((v / 1e6).rounded())) + "M" }
            if v >= 1e3 { return "$" + String(Int((v / 1e3).rounded())) + "K" }
            return "$" + String(Int(v))
        }

        static func signed(_ dollars: Int) -> String {
            (dollars > 0 ? "+" : dollars < 0 ? "−" : "") + compact(dollars)
        }

        /// 685037 → "6,850.37"; a whole-dollar strike drops the cents.
        static func price(_ cents: Int) -> String {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.locale = Locale(identifier: "en_US")
            let whole = cents % 100 == 0
            f.minimumFractionDigits = whole ? 0 : 2
            f.maximumFractionDigits = whole ? 0 : 2
            return f.string(from: NSNumber(value: Double(cents) / 100)) ?? "\(cents / 100)"
        }

        /// How far a level sits from spot: "0.72% above".
        func distance(to level: Int) -> String {
            guard spot > 0, level != spot else { return "at spot" }
            let pct = abs(Double(level - spot)) / Double(spot) * 100
            return String(format: "%.2f%%", pct) + (level > spot ? " above" : " below")
        }
    }

    /// One period "in review". Percentages travel as basis points.
    struct Recap: Codable, Equatable, Identifiable {
        var id: String { key }
        /// "2026" or "2026-Q4".
        let key: String
        let label: String
        /// year | quarter
        let kind: String
        /// The part of the period the ledger covers, unix seconds at 00:00 UTC.
        let from: Int
        let to: Int
        let days: Int
        let inProgress: Bool
        let spentCents: Int
        let earnedCents: Int
        let txCount: Int
        let accountsCount: Int
        /// Share of income kept; nil with no income recorded.
        let savingsBp: Int?
        let months: [Month]
        let biggestDay: SparkPoint?
        /// Descending, the tail folded into one line.
        let categories: [Row]
        let merchants: [Row]
        /// Against the prior period; nil when that period has no spending.
        let change: Change?
        let portfolio: Portfolio?
        let netWorth: Worth?
        let persona: Persona

        struct Month: Codable, Equatable {
            /// "2026-09"
            let m: String
            let spentCents: Int
            let earnedCents: Int
        }

        struct Row: Codable, Equatable {
            let name: String
            /// Signed for movers: positive = spent more.
            let cents: Int
            let count: Int?
        }

        struct Change: Codable, Equatable {
            let prevLabel: String
            let prevCents: Int
            let deltaCents: Int
            let movers: [Row]
        }

        struct Leader: Codable, Equatable {
            let symbol: String
            let bp: Int
        }

        struct ReturnPoint: Codable, Equatable {
            let d: Int
            let bp: Int
            let spyBp: Int?
        }

        struct Portfolio: Codable, Equatable {
            /// Time-weighted return over the window.
            let bp: Int
            /// The S&P 500 over the same dates.
            let spyBp: Int?
            let best: Leader?
            let worst: Leader?
            let dividendsCents: Int
            let optionsClosed: Int
            let optionsWins: Int
            let buys: Int
            let sells: Int
            let series: [ReturnPoint]
        }

        struct Worth: Codable, Equatable {
            let startCents: Int
            let endCents: Int
            let spark: [SparkPoint]
            /// The largest round figure crossed, and the day it happened.
            let milestone: SparkPoint?
        }

        struct Persona: Codable, Equatable {
            let title: String
            let line: String
        }
    }

    struct Person: Codable, Equatable, Identifiable {
        let id: String
        let name: String
        /// Hex, assigned on the Mac, so both apps colour a person alike.
        let color: String?
        /// Net, signed: positive = they owe you. Netted on the Mac.
        let cents: Int
        /// Unsettled bills they're on.
        let openCount: Int
        let lastSettledAt: Int?
        /// Venmo @handle, phone or email, as entered on the Mac.
        let handle: String?
    }

    struct SharedExpense: Codable, Equatable, Identifiable {
        let id: String
        let txnId: String
        let ts: Int
        let merchant: String
        /// The whole bill, positive.
        let cents: Int
        /// Your slice of it.
        let myCents: Int
        let shares: [Share]
        /// Built from a receipt, item by item.
        let itemized: Bool?
        let note: String?

        struct Share: Codable, Equatable {
            let personId: String
            let cents: Int
        }
    }

    struct SettleSuggestion: Codable, Equatable, Identifiable {
        var id: String { "\(txnId)|\(personId)" }
        let txnId: String
        let personId: String
        let ts: Int
        let cents: Int
        /// Pre-rendered on the Mac, e.g. "Venmo · matches their Ippudo share".
        let detail: String
    }

    struct SparkPoint: Codable, Equatable {
        /// Unix seconds at 00:00 UTC of the day.
        let d: Int
        let cents: Int
    }

    struct NetWorth: Codable, Equatable {
        var cents: Int
        let spark: [SparkPoint]
    }

    struct Account: Codable, Equatable, Identifiable {
        let id: String
        let name: String
        /// depository | credit | investment | loan | other
        let kind: String
        /// Signed; liabilities negative.
        let cents: Int
    }

    struct Budget: Codable, Equatable {
        /// Category key, matches `Txn.category`.
        let category: String
        let spentCents: Int
        let limitCents: Int
        /// ok | warn | over — the Mac decides; the phone never recomputes pace.
        let state: String
        /// A fixed cost (rent, a loan): judged as paid-or-not, never on pace.
        /// Sent only when true; absent from a Mac older than 0.15.
        var fixed: Bool? = nil
        var isFixed: Bool { fixed ?? false }
    }

    struct Txn: Codable, Equatable, Identifiable {
        let id: String
        /// Unix seconds.
        let ts: Int
        let merchant: String
        /// Signed; outflow negative.
        let cents: Int
        let category: String
        let pending: Bool
    }

    struct Position: Codable, Equatable {
        let symbol: String
        let cents: Int
        let name: String?
        /// Day move in basis points, signed (+82 = +0.82%).
        let dayBp: Int?
        let pnlCents: Int?
        let qtyLabel: String?
        let sector: String?
    }

    struct PositionPx: Codable, Equatable {
        let symbol: String
        /// Unit price × 1e6.
        let micros: Int
    }

    struct Alert: Codable, Equatable, Identifiable {
        let id: String
        let kind: String
        /// Pre-rendered, human-readable.
        let text: String
        let ts: Int
    }

    struct Investments: Codable, Equatable {
        var valueCents: Int
        let spark: [SparkPoint]
        var sectors: [Sector]
    }

    struct Sector: Codable, Equatable {
        let sector: String
        let cents: Int
    }

    struct Category: Codable, Equatable {
        let id: String
        let name: String
        let icon: String?
        /// income | spending | transfer
        let group: String
    }
}
