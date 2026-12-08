import SwiftUI

// The recap — a year or quarter "in review", told as a deck of story cards.
// Port of the web's phone deck (web/components/recap/recap-story.tsx). Every
// figure arrives finished in `Summary.Recap`; nothing here is computed beyond
// formatting and the share bars' widths.

// ── Formatting ───────────────────────────────────────────────────────

enum RecapFormat {
    static func money(_ cents: Int) -> String { abs(cents).dollars.moneyWhole() }

    static func signedMoney(_ cents: Int) -> String {
        (cents > 0 ? "+" : cents < 0 ? "−" : "") + money(cents)
    }

    /// Basis points as a percentage: 504 → "+5.0%".
    static func pct(_ bp: Int, signed: Bool = true) -> String {
        let body = (Double(abs(bp)) / 100).formatted(.number.precision(.fractionLength(1))) + "%"
        if bp < 0 { return "−" + body }
        return signed && bp > 0 ? "+" + body : body
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.timeZone = CompanionModel.utc.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }

    /// `Sep 2`, in UTC like the Mac's day stamps.
    static func day(_ ts: Int) -> String {
        formatter("MMM d").string(from: Date(timeIntervalSince1970: TimeInterval(ts)))
    }

    /// "2026-09" → "September" (or "Sep").
    static func month(_ key: String, short: Bool = false) -> String {
        guard let d = formatter("yyyy-MM").date(from: key) else { return key }
        return formatter(short ? "MMM" : "LLLL").string(from: d)
    }

    static func count(_ n: Int, _ noun: String) -> String {
        "\(n.formatted()) \(noun)\(n == 1 ? "" : "s")"
    }

    /// The receipt's lines, which are also the text that gets shared.
    static func receipt(_ r: Summary.Recap) -> [(label: String, value: String)] {
        var rows: [(String, String)] = [
            ("Spent", money(r.spentCents)),
            ("Earned", money(r.earnedCents)),
        ]
        if let s = r.savingsBp { rows.append(("Income kept", pct(s, signed: false))) }
        if let top = r.categories.first { rows.append(("Top category", top.name)) }
        if let top = r.merchants.first { rows.append(("Top payee", top.name)) }
        if let p = r.portfolio {
            rows.append(("Portfolio", pct(p.bp)))
            if let spy = p.spyBp { rows.append(("S&P 500", pct(spy))) }
        }
        if let n = r.netWorth { rows.append(("Net worth", signedMoney(n.endCents - n.startCents))) }
        return rows
    }

    static func shareText(_ r: Summary.Recap) -> String {
        let lines = receipt(r).map { "\($0.label): \($0.value)" }
        return (["My \(r.label) recap — \(r.persona.title)"] + lines + ["from budgetr"]).joined(separator: "\n")
    }
}

// ── Grounds ──────────────────────────────────────────────────────────

/// A card's colour world: what it sits on and what reads on top of it.
private struct Ground {
    let fill: Color
    let text: Color
    let soft: Color
    let accent: Color

    static let ink = Ground(fill: T.ink, text: T.paper, soft: T.muted, accent: T.jade)
    static let panel = Ground(fill: T.panel, text: T.paper, soft: T.muted, accent: T.brass)
    static let jade = Ground(fill: T.jade, text: T.onJade, soft: T.onJade.opacity(0.66), accent: T.onJade)
    static let brass = Ground(fill: T.brass, text: T.onBrass, soft: T.onBrass.opacity(0.66), accent: T.onBrass)
    static let paper = Ground(fill: T.paper, text: T.ink, soft: T.ink.opacity(0.58), accent: T.ink)
}

private struct RecapCard<Content: View>: View {
    let ground: Ground
    let eyebrow: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(eyebrow.uppercased())
                .font(F.mono(10.5))
                .tracking(1.6)
                .foregroundStyle(ground.soft)
            content
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(ground.fill)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(T.line.opacity(0.7), lineWidth: 1))
    }
}

/// The headline figure of a card, shrinking before it ever wraps.
private struct BigFigure: View {
    let text: String
    let color: Color
    var size: CGFloat = 64

    var body: some View {
        Text(text)
            .font(F.displayBold(size))
            .foregroundStyle(color)
            .lineLimit(1)
            .minimumScaleFactor(0.45)
    }
}

private struct Fact: View {
    let label: String
    let value: String
    let ground: Ground
    var tint: Color?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label.uppercased()).font(F.mono(9.5)).tracking(1).foregroundStyle(ground.soft)
            Text(value)
                .font(F.semibold(16))
                .foregroundStyle(tint ?? ground.text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// One or two series on a shared scale, with a zero line when it's in range.
private struct RecapLines: View {
    let primary: [Double]
    var secondary: [Double] = []
    let color: Color
    var secondaryColor: Color = T.muted
    var showsZero = false

    var body: some View {
        Canvas { ctx, size in
            let all = primary + secondary + (showsZero ? [0] : [])
            guard primary.count > 1, let lo = all.min(), let hi = all.max() else { return }
            let span = max(hi - lo, 0.0001)
            func path(_ values: [Double]) -> Path {
                var p = Path()
                for (i, v) in values.enumerated() {
                    let pt = CGPoint(
                        x: size.width * CGFloat(i) / CGFloat(max(1, values.count - 1)),
                        y: 3 + (size.height - 6) * CGFloat(1 - (v - lo) / span)
                    )
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                return p
            }
            if showsZero {
                let y = 3 + (size.height - 6) * CGFloat(1 - (0 - lo) / span)
                var zero = Path()
                zero.move(to: CGPoint(x: 0, y: y))
                zero.addLine(to: CGPoint(x: size.width, y: y))
                ctx.stroke(zero, with: .color(secondaryColor.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }
            if secondary.count > 1 {
                ctx.stroke(path(secondary), with: .color(secondaryColor), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            ctx.stroke(path(primary), with: .color(color), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
        }
        .accessibilityHidden(true)
    }
}

// ── Cards ────────────────────────────────────────────────────────────

private struct CoverCard: View {
    let r: Summary.Recap

    var body: some View {
        let g = Ground.ink
        RecapCard(ground: g, eyebrow: r.kind == "year" ? "Year in review" : "Quarter in review") {
            Spacer(minLength: 0)
            BigFigure(text: r.label, color: g.text, size: 104)
            Text(r.kind == "year" ? "the year, by the ledger." : "the quarter, by the ledger.")
                .font(F.display(22))
                .foregroundStyle(g.accent)
            Text("Covers \(RecapFormat.day(r.from)) to \(RecapFormat.day(r.to))\(r.inProgress ? ", so far" : ""). \(RecapFormat.count(r.txCount, "purchase")) across \(RecapFormat.count(r.accountsCount, "account")).")
                .font(F.body(13.5))
                .foregroundStyle(g.soft)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 12) {
                Fact(label: "Spent", value: RecapFormat.money(r.spentCents), ground: g)
                Fact(label: "Earned", value: RecapFormat.money(r.earnedCents), ground: g)
                if let s = r.savingsBp {
                    Fact(label: "Kept", value: RecapFormat.pct(s, signed: false), ground: g, tint: s >= 0 ? T.jade : T.coral)
                }
            }
            .padding(.top, 10)
        }
        .overlay(alignment: .topTrailing) {
            ZStack {
                ForEach(0..<4, id: \.self) { i in
                    Circle()
                        .stroke(i == 1 ? T.jade.opacity(0.45) : T.line, lineWidth: 1)
                        .frame(width: CGFloat(120 + i * 90), height: CGFloat(120 + i * 90))
                }
            }
            .offset(x: 150, y: -170)
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}

private struct SpendingCard: View {
    let r: Summary.Recap

    var body: some View {
        let g = Ground.jade
        let active = r.months.filter { $0.spentCents > 0 }
        let biggest = active.max { $0.spentCents < $1.spentCents }
        let lightest = active.min { $0.spentCents < $1.spentCents }
        RecapCard(ground: g, eyebrow: "You spent") {
            BigFigure(text: RecapFormat.money(r.spentCents), color: g.text, size: 72)
            Text("About \(RecapFormat.money(r.spentCents / max(1, r.days))) a day, across \(RecapFormat.count(r.txCount, "purchase")).")
                .font(F.body(14))
                .foregroundStyle(g.soft)
                .fixedSize(horizontal: false, vertical: true)
            if r.months.count > 1 {
                VStack(spacing: 6) {
                    MiniBars(values: r.months.map { $0.spentCents.dollars }, height: 110, color: g.text)
                    HStack(spacing: 0) {
                        ForEach(r.months, id: \.m) { m in
                            Text(String(RecapFormat.month(m.m, short: true).prefix(1)))
                                .font(F.mono(9.5))
                                .foregroundStyle(g.soft)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(.top, 8)
            }
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: 12) {
                if let biggest {
                    Fact(label: "Biggest month", value: "\(RecapFormat.month(biggest.m, short: true)) · \(biggest.spentCents.dollars.moneyCompact())", ground: g)
                }
                if let lightest, lightest.m != biggest?.m {
                    Fact(label: "Lightest", value: "\(RecapFormat.month(lightest.m, short: true)) · \(lightest.spentCents.dollars.moneyCompact())", ground: g)
                }
            }
            if let d = r.biggestDay {
                Fact(label: "Heaviest day", value: "\(RecapFormat.day(d.d)) · \(RecapFormat.money(d.cents))", ground: g)
            }
        }
    }
}

private struct CategoriesCard: View {
    let r: Summary.Recap

    var body: some View {
        let g = Ground.panel
        let total = max(1, r.categories.reduce(0) { $0 + $1.cents })
        let top = max(1, r.categories.map(\.cents).max() ?? 1)
        RecapCard(ground: g, eyebrow: "Where it went") {
            if let first = r.categories.first {
                Text(first.name)
                    .font(F.displayBold(40))
                    .foregroundStyle(g.text)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                Text("took \(CompanionFormat.percent(Double(first.cents) / Double(total))) of everything you spent.")
                    .font(F.body(14))
                    .foregroundStyle(g.soft)
            }
            VStack(spacing: 18) {
                ForEach(Array(r.categories.enumerated()), id: \.offset) { i, row in
                    let color = row.name == "Everything else" ? T.muted : T.chart[i % T.chart.count]
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(row.name).font(F.medium(14)).foregroundStyle(g.text).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(RecapFormat.money(row.cents)).font(F.mono(12.5)).foregroundStyle(g.text)
                            Text(CompanionFormat.percent(Double(row.cents) / Double(total)))
                                .font(F.mono(11))
                                .foregroundStyle(g.soft)
                                .frame(width: 34, alignment: .trailing)
                        }
                        GeometryReader { geo in
                            Capsule().fill(T.line.opacity(0.6))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(color).frame(width: max(4, geo.size.width * CGFloat(row.cents) / CGFloat(top)))
                                }
                        }
                        .frame(height: 6)
                    }
                }
            }
            .padding(.top, 10)
        }
    }
}

private struct MerchantsCard: View {
    let r: Summary.Recap

    var body: some View {
        let g = Ground.ink
        RecapCard(ground: g, eyebrow: "Top payees") {
            Text("Where the money\nkept going.")
                .font(F.displayBold(34))
                .foregroundStyle(g.text)
                .minimumScaleFactor(0.7)
            VStack(spacing: 0) {
                ForEach(Array(r.merchants.enumerated()), id: \.offset) { i, row in
                    HStack(alignment: .center, spacing: 14) {
                        Text("\(i + 1)")
                            .font(F.displayBold(i == 0 ? 34 : 24))
                            .foregroundStyle(i == 0 ? T.brass : g.soft)
                            .frame(width: 30, alignment: .leading)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name).font(F.semibold(15)).foregroundStyle(g.text).lineLimit(1)
                            if let n = row.count {
                                Text(RecapFormat.count(n, "payment")).font(F.body(11.5)).foregroundStyle(g.soft)
                            }
                        }
                        Spacer(minLength: 8)
                        Text(RecapFormat.money(row.cents)).font(F.mono(13.5)).foregroundStyle(g.text)
                    }
                    .padding(.vertical, 12)
                    if i < r.merchants.count - 1 { Hairline() }
                }
            }
            .padding(.top, 6)
        }
    }
}

private struct MoversCard: View {
    let r: Summary.Recap
    let change: Summary.Recap.Change

    var body: some View {
        let g = Ground.brass
        let less = change.deltaCents <= 0
        RecapCard(ground: g, eyebrow: "Against \(change.prevLabel)") {
            BigFigure(text: RecapFormat.money(change.deltaCents), color: g.text, size: 64)
            Text("\(less ? "less" : "more") than \(change.prevLabel)\(r.inProgress ? " by the same day" : ""), which came to \(RecapFormat.money(change.prevCents)).")
                .font(F.body(14))
                .foregroundStyle(g.soft)
                .fixedSize(horizontal: false, vertical: true)
            if !change.movers.isEmpty {
                Text("BIGGEST SWINGS").font(F.mono(9.5)).tracking(1).foregroundStyle(g.soft).padding(.top, 12)
                VStack(spacing: 0) {
                    ForEach(Array(change.movers.enumerated()), id: \.offset) { i, row in
                        HStack {
                            Image(systemName: row.cents > 0 ? "arrow.up.right" : "arrow.down.right")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(g.text)
                                .frame(width: 20)
                            Text(row.name).font(F.semibold(15)).foregroundStyle(g.text).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(RecapFormat.signedMoney(row.cents)).font(F.mono(13.5)).foregroundStyle(g.text)
                        }
                        .padding(.vertical, 11)
                        if i < change.movers.count - 1 {
                            Rectangle().fill(g.text.opacity(0.16)).frame(height: 1)
                        }
                    }
                }
            }
        }
    }
}

private struct PortfolioCard: View {
    let r: Summary.Recap
    let p: Summary.Recap.Portfolio

    var body: some View {
        let g = Ground.panel
        let tint = p.bp >= 0 ? T.jade : T.coral
        RecapCard(ground: g, eyebrow: "Your portfolio") {
            BigFigure(text: RecapFormat.pct(p.bp), color: tint, size: 72)
            if let spy = p.spyBp {
                let gap = p.bp - spy
                Text("The S&P 500 returned \(RecapFormat.pct(spy)). You \(gap >= 0 ? "beat" : "trailed") it by \(RecapFormat.pct(abs(gap), signed: false).replacingOccurrences(of: "%", with: "")) points.")
                    .font(F.body(14))
                    .foregroundStyle(g.soft)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Time-weighted, so deposits don't count as gains.").font(F.body(14)).foregroundStyle(g.soft)
            }
            if p.series.count > 1 {
                let spy = p.series.compactMap { $0.spyBp.map(Double.init) }
                RecapLines(
                    primary: p.series.map { Double($0.bp) },
                    secondary: spy.count == p.series.count ? spy : [],
                    color: tint,
                    showsZero: true
                )
                .frame(height: 120)
                .padding(.top, 6)
                HStack(spacing: 14) {
                    key(tint, "You")
                    if spy.count == p.series.count { key(T.muted, "S&P 500") }
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .top, spacing: 12) {
                if let b = p.best { Fact(label: "Best", value: "\(CompanionFormat.ticker(b.symbol)) \(RecapFormat.pct(b.bp))", ground: g, tint: T.jade) }
                if let w = p.worst { Fact(label: "Worst", value: "\(CompanionFormat.ticker(w.symbol)) \(RecapFormat.pct(w.bp))", ground: g, tint: T.coral) }
            }
            HStack(alignment: .top, spacing: 12) {
                if p.dividendsCents > 0 { Fact(label: "Dividends", value: RecapFormat.money(p.dividendsCents), ground: g) }
                if p.optionsClosed > 0 {
                    Fact(label: "Options", value: "\(p.optionsWins) of \(p.optionsClosed) won", ground: g)
                } else if p.buys + p.sells > 0 {
                    Fact(label: "Trades", value: "\(p.buys) buys · \(p.sells) sells", ground: g)
                }
            }
        }
    }

    private func key(_ color: Color, _ label: String) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(color).frame(width: 14, height: 2.5)
            Text(label).font(F.body(11)).foregroundStyle(T.muted)
        }
    }
}

private struct NetWorthCard: View {
    let r: Summary.Recap
    let n: Summary.Recap.Worth

    var body: some View {
        let g = Ground.ink
        let delta = n.endCents - n.startCents
        let tint = delta >= 0 ? T.jade : T.coral
        RecapCard(ground: g, eyebrow: "Net worth") {
            BigFigure(text: RecapFormat.signedMoney(delta), color: tint, size: 64)
            Text("From \(RecapFormat.money(n.startCents)) to \(RecapFormat.money(n.endCents)).")
                .font(F.body(14))
                .foregroundStyle(g.soft)
            if n.spark.count > 1 {
                RecapLines(primary: n.spark.map { Double($0.cents) }, color: tint)
                    .frame(height: 150)
                    .padding(.top, 10)
                HStack {
                    Text(RecapFormat.day(n.spark.first?.d ?? r.from))
                    Spacer()
                    Text(RecapFormat.day(n.spark.last?.d ?? r.to))
                }
                .font(F.mono(10))
                .foregroundStyle(T.faint)
            }
            Spacer(minLength: 0)
            if let m = n.milestone {
                HStack(spacing: 12) {
                    Image(systemName: "flag.checkered")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(T.brass)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Crossed \(m.cents.dollars.moneyCompact())").font(F.semibold(15)).foregroundStyle(g.text)
                        Text("on \(RecapFormat.day(m.d))").font(F.body(12)).foregroundStyle(g.soft)
                    }
                }
            }
        }
    }
}

private struct ReceiptCard: View {
    let r: Summary.Recap

    var body: some View {
        let g = Ground.paper
        RecapCard(ground: g, eyebrow: "Your money type") {
            Text(r.persona.title)
                .font(F.displayBold(44))
                .foregroundStyle(g.text)
                .lineLimit(2)
                .minimumScaleFactor(0.6)
            Text(r.persona.line).font(F.body(14)).foregroundStyle(g.soft).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                dashes(g)
                HStack {
                    Text("BUDGETR").tracking(2)
                    Spacer()
                    Text("\(r.label.uppercased()) RECAP")
                }
                .font(F.monoSemibold(11))
                .foregroundStyle(g.text)
                .padding(.vertical, 10)
                dashes(g)
                ForEach(Array(RecapFormat.receipt(r).enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.label.uppercased()).foregroundStyle(g.soft)
                        Spacer(minLength: 12)
                        Text(row.value).foregroundStyle(g.text).lineLimit(1).truncationMode(.tail)
                    }
                    .font(F.mono(12))
                    .padding(.vertical, 6)
                }
                dashes(g)
            }
            .padding(.top, 8)
            Spacer(minLength: 0)
            ShareLink(item: RecapFormat.shareText(r)) {
                HStack(spacing: 8) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 13, weight: .semibold))
                    Text("Share summary").font(F.semibold(14.5))
                }
                .foregroundStyle(T.paper)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(T.ink, in: Capsule())
            }
            .buttonStyle(.pressScale)
        }
    }

    private func dashes(_ g: Ground) -> some View {
        Line().stroke(g.text.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 4])).frame(height: 1)
    }

    private struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return p
        }
    }
}

// ── The deck ─────────────────────────────────────────────────────────

/// The whole recap: progress segments, period pills, and one card at a
/// time. Tap the right or left half to move, swipe sideways, pull down to close.
struct CompanionRecapView: View {
    let recaps: [Summary.Recap]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var key: String
    @State private var index = 0

    init(recaps: [Summary.Recap]) {
        self.recaps = recaps
        _key = State(initialValue: recaps.first?.key ?? "")
    }

    private var recap: Summary.Recap? { recaps.first { $0.key == key } ?? recaps.first }

    private enum Page: Hashable { case cover, spending, categories, merchants, movers, portfolio, netWorth, receipt }

    /// Sections drop out when the Mac had nothing behind them.
    private func pages(_ r: Summary.Recap) -> [Page] {
        var out: [Page] = [.cover, .spending]
        if !r.categories.isEmpty { out.append(.categories) }
        if !r.merchants.isEmpty { out.append(.merchants) }
        if r.change != nil { out.append(.movers) }
        if r.portfolio != nil { out.append(.portfolio) }
        if r.netWorth != nil { out.append(.netWorth) }
        out.append(.receipt)
        return out
    }

    var body: some View {
        ZStack {
            T.ink.ignoresSafeArea()
            if let r = recap {
                let pages = pages(r)
                let current = min(index, pages.count - 1)
                VStack(spacing: 12) {
                    progress(count: pages.count, current: current)
                    header(r)
                    GeometryReader { geo in
                        card(pages[current], r)
                            .id("\(r.key)-\(current)")
                            .transition(.opacity)
                            .contentShape(Rectangle())
                            .onTapGesture { location in
                                step(location.x > geo.size.width * 0.35 ? 1 : -1, count: pages.count)
                            }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 24).onEnded { g in
                            let dx = g.translation.width, dy = g.translation.height
                            if abs(dx) > abs(dy), abs(dx) > 40 {
                                step(dx < 0 ? 1 : -1, count: pages.count)
                            } else if dy > 110 {
                                dismiss()
                            }
                        }
                    )
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)
                .padding(.bottom, 10)
            }
        }
        .preferredColorScheme(.dark)
    }

    private func step(_ by: Int, count: Int) {
        let next = min(index, count - 1) + by
        guard next >= 0, next < count else {
            if next >= count { Haptics.tick() }
            return
        }
        Haptics.tap()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { index = next }
    }

    private func progress(count: Int, current: Int) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i <= current ? T.paper : T.line)
                    .frame(height: 3)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Card \(current + 1) of \(count)")
    }

    private func header(_ r: Summary.Recap) -> some View {
        HStack(spacing: 10) {
            // Pills, like the desktop's picker: every period is one tap away.
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(recaps) { option in
                        let on = option.key == r.key
                        Button {
                            guard !on else { return }
                            Haptics.tap()
                            key = option.key
                            index = 0
                        } label: {
                            Text(option.label)
                                .font(F.semibold(13))
                                .foregroundStyle(on ? T.ink : T.muted)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(on ? T.paper : T.panel2, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(T.paper)
                    .frame(width: 34, height: 34)
                    .background(T.panel2, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close recap")
        }
    }

    @ViewBuilder
    private func card(_ page: Page, _ r: Summary.Recap) -> some View {
        switch page {
        case .cover: CoverCard(r: r)
        case .spending: SpendingCard(r: r)
        case .categories: CategoriesCard(r: r)
        case .merchants: MerchantsCard(r: r)
        case .movers: if let c = r.change { MoversCard(r: r, change: c) }
        case .portfolio: if let p = r.portfolio { PortfolioCard(r: r, p: p) }
        case .netWorth: if let n = r.netWorth { NetWorthCard(r: r, n: n) }
        case .receipt: ReceiptCard(r: r)
        }
    }
}

// ── Entry point ──────────────────────────────────────────────────────

/// The way in, on Spending: one line that says what's behind it.
struct RecapEntryCard: View {
    let recap: Summary.Recap
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    Circle().stroke(T.jade.opacity(0.5), lineWidth: 1).frame(width: 40, height: 40)
                    Circle().stroke(T.line, lineWidth: 1).frame(width: 26, height: 26)
                    Circle().fill(T.jade).frame(width: 7, height: 7)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(recap.label) recap").font(F.display(19)).foregroundStyle(T.paper)
                    Text("\(RecapFormat.money(recap.spentCents)) spent · \(recap.persona.title)")
                        .font(F.body(12.5))
                        .foregroundStyle(T.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "play.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(T.onJade)
                    .frame(width: 30, height: 30)
                    .background(T.jade, in: Circle())
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CardSurface())
        }
        .buttonStyle(.pressScale)
        .accessibilityLabel("Open your \(recap.label) recap")
    }
}

extension View {
    /// Full screen on the phone, where the deck is drawn for it; a sheet on the Mac.
    func recapCover(isPresented: Binding<Bool>, recaps: [Summary.Recap]) -> some View {
        #if os(iOS)
        fullScreenCover(isPresented: isPresented) { CompanionRecapView(recaps: recaps) }
        #else
        sheet(isPresented: isPresented) { CompanionRecapView(recaps: recaps).frame(minWidth: 400, minHeight: 760) }
        #endif
    }
}
