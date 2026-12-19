#if DEBUG
import Foundation

/// A believable Summary for working on the paired screens without a Mac on the
/// other end. Debug builds only, and only when launched with
/// `-companion-demo` — it never touches the Keychain or the summary cache, so
/// relaunching without the flag returns the app to whatever it really was.
enum CompanionDemo {
    static var isActive: Bool { ProcessInfo.processInfo.arguments.contains("-companion-demo") }

    static func make(now: Date = Date()) -> Summary {
        var rng = SeededRandom(seed: 42)
        let cal = CompanionModel.utc
        let today = cal.startOfDay(for: now)
        let todaySec = Int(today.timeIntervalSince1970)
        let day = 86_400

        let categories: [Summary.Category] = [
            .init(id: "INCOME", name: "Income", icon: "Wallet", group: "income"),
            .init(id: "FOOD_AND_DRINK", name: "Food & Drink", icon: "UtensilsCrossed", group: "spending"),
            .init(id: "GENERAL_MERCHANDISE", name: "Shopping", icon: "ShoppingBag", group: "spending"),
            .init(id: "TRANSPORTATION", name: "Transportation", icon: "Car", group: "spending"),
            .init(id: "RENT_AND_UTILITIES", name: "Rent & Utilities", icon: "Plug", group: "spending"),
            .init(id: "ENTERTAINMENT", name: "Entertainment", icon: "Clapperboard", group: "spending"),
            .init(id: "PERSONAL_CARE", name: "Personal Care", icon: "Sparkles", group: "spending"),
            .init(id: "TRAVEL", name: "Travel", icon: "Plane", group: "spending"),
            .init(id: "MEDICAL", name: "Medical", icon: "HeartPulse", group: "spending"),
            .init(id: "TRANSFER_OUT", name: "Transfer Out", icon: "ArrowUpRight", group: "transfer"),
            .init(id: "TRANSFER_IN", name: "Transfer In", icon: "ArrowDownLeft", group: "transfer"),
            .init(id: "LOAN_PAYMENTS", name: "Loan Payments", icon: "Landmark", group: "transfer"),
            .init(id: "cat_reimbursable", name: "Reimbursable", icon: "Users", group: "transfer"),
        ]

        let merchants: [(String, String, ClosedRange<Int>)] = [
            ("Blue Bottle Coffee", "FOOD_AND_DRINK", 450...1_200),
            ("Whole Foods Market", "FOOD_AND_DRINK", 2_800...14_500),
            ("Sweetgreen", "FOOD_AND_DRINK", 1_400...2_200),
            ("Tartine Bakery", "FOOD_AND_DRINK", 900...2_600),
            ("Amazon", "GENERAL_MERCHANDISE", 1_500...8_900),
            ("Target", "GENERAL_MERCHANDISE", 2_200...9_600),
            ("Uber", "TRANSPORTATION", 1_100...3_800),
            ("Shell", "TRANSPORTATION", 3_800...6_200),
            ("Netflix", "ENTERTAINMENT", 1_549...1_549),
            ("AMC Theatres", "ENTERTAINMENT", 1_800...4_200),
            ("Aesop", "PERSONAL_CARE", 3_500...7_500),
            ("Delta Air Lines", "TRAVEL", 18_000...42_000),
            ("CVS Pharmacy", "MEDICAL", 900...3_400),
        ]

        // Ninety days of spend, a touch heavier at weekends.
        var spendByDay: [Summary.SparkPoint] = []
        for back in stride(from: 90, through: 0, by: -1) {
            let d = todaySec - back * day
            let weekday = cal.component(.weekday, from: Date(timeIntervalSince1970: TimeInterval(d)))
            let weekend = weekday == 1 || weekday == 7
            let quiet = rng.next(100) < 12
            let cents = quiet ? 0 : rng.next(in: weekend ? 6_000...22_000 : 2_000...11_000)
            spendByDay.append(.init(d: d, cents: cents))
        }

        // The recent tape: ~40, newest first.
        var recent: [Summary.Txn] = []
        var t = Int(now.timeIntervalSince1970) - 1_800
        for i in 0..<40 {
            if i == 6 {
                recent.append(.init(id: "pay", ts: t, merchant: "Acme Corp Payroll", cents: 412_500, category: "INCOME", pending: false))
            } else if i == 19 {
                recent.append(.init(id: "rent", ts: t, merchant: "Parkline Apartments", cents: -245_000, category: "RENT_AND_UTILITIES", pending: false))
            } else if i == 10 {
                // A card payment and its card-side twin: money moving, not spent.
                recent.append(.init(id: "amex", ts: t, merchant: "AMERICAN EXPRESS ACH PMT", cents: -642_116, category: "LOAN_PAYMENTS", pending: false))
            } else if i == 11 {
                recent.append(.init(id: "amex-cr", ts: t + 60, merchant: "AUTOPAY PAYMENT - THANK YOU", cents: 642_116, category: "LOAN_PAYMENTS", pending: false))
            } else if i == 4 {
                recent.append(.init(id: "venmo", ts: t, merchant: "Venmo · Maya Chen", cents: 6_450, category: "TRANSFER_IN", pending: false))
            } else if i == 3 {
                // Matches the sample receipt used to try itemized splitting.
                recent.append(.init(id: "tartine", ts: t, merchant: "Tartine Bakery", cents: -6_974, category: "FOOD_AND_DRINK", pending: false))
            } else if i == 8 {
                recent.append(.init(id: "ippudo", ts: t, merchant: "Ippudo", cents: -18_640, category: "FOOD_AND_DRINK", pending: false))
            } else if i == 25 {
                recent.append(.init(id: "pge", ts: t, merchant: "PG&E", cents: -11_842, category: "RENT_AND_UTILITIES", pending: false))
            } else {
                let m = merchants[rng.next(merchants.count)]
                recent.append(.init(id: "t\(i)", ts: t, merchant: m.0, cents: -rng.next(in: m.2), category: m.1, pending: i < 3))
            }
            t -= rng.next(in: 3_000...28_000)
        }

        let month = CompanionModel.Month(now: now)
        let elapsed = Double(month.dayOfMonth) / Double(month.daysInMonth)
        func budget(_ cat: String, _ limit: Int, _ pace: Double) -> Summary.Budget {
            let spent = Int(Double(limit) * elapsed * pace)
            let state = spent > limit ? "over" : pace > 1.08 ? "warn" : "ok"
            return .init(category: cat, spentCents: spent, limitCents: limit, state: state)
        }
        // Rent is a fixed cost: paid in one charge early in the month, so it is
        // shown as paid-or-not and kept out of the pace the rest is held to.
        var rent = Summary.Budget(category: "RENT_AND_UTILITIES", spentCents: 256_842, limitCents: 270_000, state: "warn")
        rent.fixed = true
        let budgets = [
            budget("FOOD_AND_DRINK", 65_000, 1.18),
            budget("GENERAL_MERCHANDISE", 40_000, 0.74),
            budget("TRANSPORTATION", 22_000, 0.92),
            rent,
            budget("ENTERTAINMENT", 12_000, 1.9),
            budget("PERSONAL_CARE", 9_000, 0.4),
        ]

        var netSpark: [Summary.SparkPoint] = []
        var worth = 18_420_000
        for back in stride(from: 60, through: 0, by: -1) {
            worth += rng.next(in: -180_000...240_000)
            netSpark.append(.init(d: todaySec - back * day, cents: worth))
        }
        var invSpark: [Summary.SparkPoint] = []
        var inv = 9_650_000
        for back in stride(from: 60, through: 0, by: -1) {
            inv += rng.next(in: -150_000...190_000)
            invSpark.append(.init(d: todaySec - back * day, cents: inv))
        }

        let positions: [Summary.Position] = [
            .init(symbol: "VTI", cents: 4_182_300, name: "Vanguard Total Stock Market", dayBp: 64, pnlCents: 812_000, qtyLabel: "142", sector: "Index fund"),
            .init(symbol: "AAPL", cents: 1_904_550, name: "Apple Inc.", dayBp: -118, pnlCents: 402_000, qtyLabel: "82", sector: "Technology"),
            .init(symbol: "VXUS", cents: 1_288_000, name: "Vanguard Total International", dayBp: 31, pnlCents: 98_000, qtyLabel: "198", sector: "Index fund"),
            .init(symbol: "NVDA", cents: 1_120_400, name: "NVIDIA Corp.", dayBp: 241, pnlCents: 655_000, qtyLabel: "61", sector: "Technology"),
            .init(symbol: "BND", cents: 760_200, name: "Vanguard Total Bond Market", dayBp: -9, pnlCents: -21_000, qtyLabel: "105", sector: "Bonds"),
            .init(symbol: "JPM", cents: 412_900, name: "JPMorgan Chase & Co.", dayBp: 87, pnlCents: 61_000, qtyLabel: "17", sector: "Financials"),
            .init(symbol: "BTC-USD", cents: 388_000, name: "Bitcoin", dayBp: -312, pnlCents: 140_000, qtyLabel: "0.04", sector: "Crypto"),
        ]
        let sectorTotals = Dictionary(grouping: positions, by: { $0.sector ?? "Other" })
            .map { Summary.Sector(sector: $0.key, cents: $0.value.reduce(0) { $0 + $1.cents }) }
            .sorted { $0.cents > $1.cents }

        var summary = Summary(
            v: SummaryContract.version,
            asOf: Int(now.timeIntervalSince1970) - 240,
            appliedOpIds: [],
            netWorth: .init(cents: worth, spark: netSpark),
            accounts: [
                .init(id: "chk", name: "Everyday Checking", kind: "depository", cents: 842_317),
                .init(id: "sav", name: "High-Yield Savings", kind: "depository", cents: 2_450_000),
                .init(id: "brk", name: "Brokerage", kind: "investment", cents: inv),
                .init(id: "ira", name: "Roth IRA", kind: "investment", cents: 6_120_000),
                .init(id: "cc1", name: "Sapphire Reserve", kind: "credit", cents: -284_190),
                .init(id: "cc2", name: "Apple Card", kind: "credit", cents: -61_204),
                .init(id: "car", name: "Auto Loan", kind: "loan", cents: -1_412_000),
            ],
            budgets: budgets,
            recent: recent,
            positions: positions,
            alerts: [
                .init(id: "a1", kind: "connection", text: "Chase needs you to sign in again — balances haven't updated in 3 days.", ts: todaySec - 3 * day),
            ],
            investments: .init(valueCents: positions.reduce(0) { $0 + $1.cents }, spark: invSpark, sectors: sectorTotals),
            spendByDay: spendByDay,
            categories: categories,
            people: [
                .init(id: "p-maya", name: "Maya Chen", color: "#6FE3A6", cents: 12_840, openCount: 3, lastSettledAt: todaySec - 9 * day, handle: "@maya-chen"),
                .init(id: "p-jordan", name: "Jordan Ali", color: "#7FB2E0", cents: 8_215, openCount: 2, lastSettledAt: nil, handle: "@jordanali"),
                .init(id: "p-sam", name: "Sam Rivera", color: "#E0C36F", cents: -4_200, openCount: 1, lastSettledAt: todaySec - 30 * day, handle: nil),
                .init(id: "p-priya", name: "Priya Patel", color: "#B59CE0", cents: 0, openCount: 0, lastSettledAt: todaySec - 2 * day, handle: "@priya-p"),
            ],
            shared: [
                .init(id: "s1", txnId: "ippudo", ts: todaySec - 1 * day, merchant: "Ippudo", cents: 18_640, myCents: 6_190,
                      shares: [.init(personId: "p-maya", cents: 6_450), .init(personId: "p-jordan", cents: 6_000)], itemized: true, note: "Friday ramen"),
                .init(id: "s2", txnId: "t-airbnb", ts: todaySec - 4 * day, merchant: "Airbnb · Big Sur", cents: 84_000, myCents: 28_000,
                      shares: [.init(personId: "p-maya", cents: 28_000), .init(personId: "p-sam", cents: 28_000)], itemized: false, note: "Cabin weekend"),
                .init(id: "s3", txnId: "t-tickets", ts: todaySec - 6 * day, merchant: "Ticketmaster", cents: 24_630, myCents: 8_210,
                      shares: [.init(personId: "p-jordan", cents: 8_210), .init(personId: "p-maya", cents: 8_210)], itemized: false, note: nil),
                .init(id: "s4", txnId: "t-uber", ts: todaySec - 11 * day, merchant: "Uber", cents: 4_820, myCents: 2_410,
                      shares: [.init(personId: "p-priya", cents: 2_410)], itemized: false, note: nil),
                .init(id: "s5", txnId: "t-groceries", ts: todaySec - 15 * day, merchant: "Whole Foods Market", cents: 12_600, myCents: 4_200,
                      shares: [.init(personId: "p-sam", cents: 4_200), .init(personId: "p-maya", cents: 4_200)], itemized: true, note: "BBQ supplies"),
            ],
            settleSuggestions: [
                .init(txnId: "venmo", personId: "p-maya", ts: todaySec - day / 2, cents: 6_450, detail: "Venmo · matches their Ippudo share"),
            ]
        )
        // The budgeted share of this month's days, scaled to the budgets' own
        // total — the real one leaves unbudgeted categories out.
        let thisMonth = spendByDay.filter { $0.d >= month.startSec }
        let monthTotal = max(1, thisMonth.reduce(0) { $0 + $1.cents })
        let budgeted = budgets.reduce(0) { $0 + $1.spentCents }
        summary.budgetSpendByDay = thisMonth.map { .init(d: $0.d, cents: $0.cents * budgeted / monthTotal) }
        // The demo's tape stands in for the full two-month ledger.
        summary.ledger = summary.recent.filter { $0.ts >= month.prevStartSec }
        // The unit price each share-count position was "valued at", so the demo
        // moves with real quotes the way a synced ledger would.
        summary.positionPx = positions.compactMap { p in
            guard let label = p.qtyLabel, let qty = Double(label.replacingOccurrences(of: ",", with: "")), qty > 0 else { return nil }
            return .init(symbol: p.symbol, micros: Int((Double(p.cents) / 100 / qty * 1_000_000).rounded()))
        }
        // The same days with the fixed budget left out, for the flexible pace line.
        let flexible = budgets.filter { !$0.isFixed }.reduce(0) { $0 + $1.spentCents }
        summary.flexibleSpendByDay = thisMonth.map { .init(d: $0.d, cents: $0.cents * flexible / monthTotal) }
        summary.recaps = recaps(todaySec: todaySec, worth: worth)
        summary.gamma = [gamma(nowSec: Int(Date().timeIntervalSince1970))]
        return summary
    }

    /// An index's nearest expiry mid-session: calls stacked above spot, puts
    /// below, and a net line that dipped under zero before recovering.
    private static func gamma(nowSec: Int) -> Summary.Gamma {
        let asOf = nowSec - nowSec % 300
        let spot = 685_037
        let rows: [Summary.Gamma.Strike] = (0..<25).map { i in
            let strike = 679_000 + i * 500
            let call = strike >= spot
                ? max(40_000_000, 1_250_000_000 - abs(strike - 690_000) / 500 * 190_000_000)
                : 30_000_000 + i * 4_000_000
            let put = strike < spot
                ? -max(40_000_000, 1_100_000_000 - abs(strike - 680_000) / 500 * 170_000_000)
                : -(120_000_000 - min(110_000_000, (i - 12) * 9_000_000))
            return .init(strike: strike, call: call, put: put, net: call + put)
        }
        let session: [Summary.Gamma.Point] = (0..<48).map { i in
            let swing = sin(Double(i) / 7.5) * 900_000_000 + Double(i) * 22_000_000 - 350_000_000
            return .init(t: asOf - (47 - i) * 300, net: Int(swing), spot: spot - 900 + i * 19)
        }
        let call = rows.reduce(0) { $0 + $1.call }
        let put = rows.reduce(0) { $0 + $1.put }
        return .init(
            ticker: "SPX", asOf: asOf, expiries: [isoDay(asOf)], spot: spot,
            call: call, put: put, net: call + put,
            callWall: 690_000, putWall: 680_000, flip: 684_250,
            rows: rows, session: session
        )
    }

    private static func isoDay(_ sec: Int) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "America/New_York")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(sec)))
    }

    /// The year so far and its latest quarter, with every section present.
    private static func recaps(todaySec: Int, worth: Int) -> [Summary.Recap] {
        let cal = CompanionModel.utc
        let day = 86_400
        let today = Date(timeIntervalSince1970: TimeInterval(todaySec))
        let year = cal.component(.year, from: today)
        let month = cal.component(.month, from: today)
        let quarter = (month - 1) / 3 + 1

        func start(_ m: Int) -> Int {
            Int((cal.date(from: DateComponents(year: year, month: m, day: 1)) ?? today).timeIntervalSince1970)
        }
        func months(_ range: ClosedRange<Int>) -> [Summary.Recap.Month] {
            let spent = [612_400, 548_900, 701_250, 590_300, 644_800, 823_100, 575_600, 668_200, 891_600, 602_700, 634_100, 318_400]
            return range.map { m in
                .init(m: String(format: "%04d-%02d", year, m), spentCents: spent[m - 1], earnedCents: m == month ? 412_500 : 825_000)
            }
        }
        func series(from: Int, end: Int, spyEnd: Int) -> [Summary.Recap.ReturnPoint] {
            let n = 36
            return (0..<n).map { i in
                let t = Double(i) / Double(n - 1)
                let wobble = sin(t * 11) * 140 * (1 - t * 0.4)
                return .init(
                    d: from + (todaySec - from) * i / (n - 1),
                    bp: i == 0 ? 0 : Int(t * Double(end) + wobble),
                    spyBp: i == 0 ? 0 : Int(t * Double(spyEnd) + wobble * 0.6)
                )
            }
        }
        func spark(from: Int, startCents: Int) -> [Summary.SparkPoint] {
            let n = 36
            return (0..<n).map { i in
                let t = Double(i) / Double(n - 1)
                return .init(d: from + (todaySec - from) * i / (n - 1),
                             cents: startCents + Int(t * Double(worth - startCents) + sin(t * 9) * 380_000 * (1 - t)))
            }
        }
        func recap(key: String, label: String, kind: String, range: ClosedRange<Int>, prev: String?) -> Summary.Recap {
            let ms = months(range)
            let spent = ms.reduce(0) { $0 + $1.spentCents }
            let earned = ms.reduce(0) { $0 + $1.earnedCents }
            let from = start(range.lowerBound)
            let yearly = kind == "year"
            let startWorth = worth - (yearly ? 7_230_000 : 2_140_000)
            return .init(
                key: key, label: label, kind: kind,
                from: from, to: todaySec, days: (todaySec - from) / day + 1, inProgress: true,
                spentCents: spent, earnedCents: earned,
                txCount: yearly ? 1_284 : 318, accountsCount: 7,
                savingsBp: earned > 0 ? (earned - spent) * 10_000 / earned : nil,
                months: ms,
                biggestDay: .init(d: from + 40 * day, cents: 245_000),
                categories: [
                    .init(name: "Rent & Utilities", cents: spent * 38 / 100, count: nil),
                    .init(name: "Food & Drink", cents: spent * 21 / 100, count: nil),
                    .init(name: "Travel", cents: spent * 14 / 100, count: nil),
                    .init(name: "Shopping", cents: spent * 12 / 100, count: nil),
                    .init(name: "Transportation", cents: spent * 8 / 100, count: nil),
                    .init(name: "Everything else", cents: spent * 7 / 100, count: nil),
                ],
                merchants: [
                    .init(name: "Parkline Apartments", cents: spent * 33 / 100, count: yearly ? 12 : 3),
                    .init(name: "Whole Foods Market", cents: spent * 9 / 100, count: yearly ? 96 : 24),
                    .init(name: "Delta Air Lines", cents: spent * 7 / 100, count: yearly ? 8 : 2),
                    .init(name: "Amazon", cents: spent * 5 / 100, count: yearly ? 71 : 19),
                    .init(name: "Blue Bottle Coffee", cents: spent * 2 / 100, count: yearly ? 142 : 37),
                ],
                change: prev.map {
                    .init(prevLabel: $0, prevCents: spent + 184_000, deltaCents: -184_000, movers: [
                        .init(name: "Travel", cents: -184_000, count: nil),
                        .init(name: "Shopping", cents: 62_000, count: nil),
                        .init(name: "Food & Drink", cents: -41_500, count: nil),
                        .init(name: "Entertainment", cents: 18_200, count: nil),
                    ])
                },
                portfolio: .init(
                    bp: yearly ? 1_840 : 610, spyBp: yearly ? 1_510 : 540,
                    best: .init(symbol: "NVDA", bp: yearly ? 6_420 : 1_910),
                    worst: .init(symbol: "DIS", bp: yearly ? -1_130 : -480),
                    dividendsCents: yearly ? 184_300 : 46_100,
                    optionsClosed: yearly ? 14 : 4, optionsWins: yearly ? 9 : 3,
                    buys: yearly ? 31 : 8, sells: yearly ? 9 : 2,
                    series: series(from: from, end: yearly ? 1_840 : 610, spyEnd: yearly ? 1_510 : 540)
                ),
                netWorth: .init(
                    startCents: startWorth, endCents: worth,
                    spark: spark(from: from, startCents: startWorth),
                    milestone: yearly ? .init(d: from + 200 * day, cents: (worth / 2_500_000) * 2_500_000) : nil
                ),
                persona: yearly
                    ? .init(title: "Index Beater", line: "3.3 points ahead of the S&P 500.")
                    : .init(title: "Steady Compounder", line: "Saved steadily and kept buying.")
            )
        }

        let qStart = (quarter - 1) * 3 + 1
        return [
            recap(key: "\(year)", label: "\(year)", kind: "year", range: 1...month, prev: nil),
            recap(key: "\(year)-Q\(quarter)", label: "Q\(quarter) \(year)", kind: "quarter", range: qStart...month,
                  prev: quarter > 1 ? "Q\(quarter - 1)" : "Q4 \(year - 1)"),
        ]
    }
}

/// Deterministic, so every demo launch draws the same screens.
private struct SeededRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }

    mutating func next(_ upper: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int((state >> 33) % UInt64(max(1, upper)))
    }

    mutating func next(in range: ClosedRange<Int>) -> Int {
        range.lowerBound + next(range.upperBound - range.lowerBound + 1)
    }
}
#endif
