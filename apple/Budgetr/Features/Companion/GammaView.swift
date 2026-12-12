import SwiftUI

// Dealer gamma for one symbol's nearest expiry — the phone's view of the Mac's
// Gamma desk (web/components/options/gamma-desk-view.tsx). Every figure
// arrives finished in `Summary.Gamma`; this lays out the levels, the net line
// through the session and the strike ladder, and computes nothing beyond bar
// widths and distances from spot.

private typealias Gamma = Summary.Gamma

private enum GammaStyle {
    static func color(_ v: Int) -> Color { v > 0 ? T.jade : v < 0 ? T.coral : T.muted }

    /// "2:35 PM" today, "Dec 11, 4:15 PM" for an older snapshot.
    static func stamp(_ ts: Int) -> String {
        let d = Date(timeIntervalSince1970: TimeInterval(ts))
        return Calendar.current.isDateInToday(d)
            ? d.formatted(.dateTime.hour().minute())
            : d.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    /// "2026-12-11" → "Dec 11".
    static func expiry(_ iso: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: iso) else { return iso }
        f.dateFormat = "MMM d"
        return f.string(from: d)
    }
}

// ── The way in, on Holdings ──────────────────────────────────────────

struct GammaEntries: View {
    let gamma: [Summary.Gamma]
    let open: (String) -> Void

    var body: some View {
        StatementSection(title: "Dealer gamma") {
            ForEach(gamma) { g in
                Button { open(g.ticker) } label: {
                    RuledRow {
                        HStack(spacing: 12) {
                            Text(g.ticker)
                                .font(F.mono(14))
                                .foregroundStyle(T.paper)
                                .frame(minWidth: 50, alignment: .leading)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Nearest expiry").font(F.medium(15)).foregroundStyle(T.paper)
                                Text("as of \(GammaStyle.stamp(g.asOf))").font(F.mono(11)).foregroundStyle(T.muted)
                            }
                            Spacer(minLength: 8)
                            Text(Gamma.signed(g.net)).font(F.mono(14)).foregroundStyle(GammaStyle.color(g.net))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(T.muted)
                                .accessibilityHidden(true)
                        }
                        .lineLimit(1)
                        .padding(.vertical, 7)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(g.ticker) dealer gamma, net \(Gamma.signed(g.net)), as of \(GammaStyle.stamp(g.asOf))")
                .accessibilityHint("Opens the levels and the strike ladder")
            }
        }
    }
}

// ── The screen ───────────────────────────────────────────────────────

struct CompanionGammaView: View {
    let gamma: Summary.Gamma

    var body: some View {
        BScreen("\(gamma.ticker) gamma", eyebrow: eyebrow) {
            header.rise(0)
            StatCells(cells: levels).rise(1)
            if gamma.session.count > 1 { GammaSessionLine(points: gamma.session).rise(2) }
            if !gamma.rows.isEmpty { GammaLadder(gamma: gamma).rise(3) }
            Text("Worked out on your Mac from Cboe's delayed chain, which runs about 15 minutes behind. Your own legs are not part of this.")
                .font(F.body(12))
                .foregroundStyle(T.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var eyebrow: String {
        let days = gamma.expiries.map(GammaStyle.expiry)
        return days.isEmpty ? "Nearest expiry" : "Expiring " + days.joined(separator: ", ")
    }

    private var header: some View {
        let stale = gamma.isStale(now: Int(Date().timeIntervalSince1970))
        return VStack(alignment: .leading, spacing: 8) {
            Text(Gamma.signed(gamma.net))
                .font(F.display(46))
                .foregroundStyle(GammaStyle.color(gamma.net))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            VerdictText(
                Text("Net gamma per 1% move, with ")
                    + Text(Gamma.compact(gamma.call)).foregroundStyle(T.jade)
                    + Text(" in calls against ")
                    + Text(Gamma.compact(gamma.put)).foregroundStyle(T.coral)
                    + Text(" in puts.")
            )
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(stale ? T.brass : T.jade).frame(width: 7, height: 7).accessibilityHidden(true)
                Text("\(stale ? "Last recorded" : "As of") \(GammaStyle.stamp(gamma.asOf)) · spot \(Gamma.price(gamma.spot))")
                    .font(F.mono(11.5))
                    .foregroundStyle(T.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var levels: [StatCells.Cell] {
        func cell(_ label: String, _ level: Int?, _ color: Color) -> StatCells.Cell {
            guard let level else { return .init(label: label, value: "—", note: "none in range", prominent: false) }
            return .init(label: label, value: Gamma.price(level), note: gamma.distance(to: level), valueColor: color, prominent: false)
        }
        return [
            cell("Call wall", gamma.callWall, T.jade),
            cell("Flip", gamma.flip, T.brass),
            cell("Put wall", gamma.putWall, T.coral),
        ]
    }
}

// ── Net gamma through the session ────────────────────────────────────

private struct GammaSessionLine: View {
    let points: [Summary.Gamma.Point]

    var body: some View {
        let nets = points.map(\.net)
        let lo = min(0, nets.min() ?? 0)
        let hi = max(0, nets.max() ?? 0)
        let span = Double(max(1, hi - lo))
        VStack(alignment: .leading, spacing: 8) {
            RuleLabel(leading: "Net through the session", trailing: "\(Gamma.signed(lo)) to \(Gamma.signed(hi))", mono: true)
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let x = { (i: Int) in w * CGFloat(i) / CGFloat(max(1, points.count - 1)) }
                let y = { (v: Int) in h * (1 - CGFloat(Double(v - lo) / span)) }
                ZStack {
                    // Zero: above it calls outweigh puts, below it the reverse.
                    Path { p in
                        p.move(to: CGPoint(x: 0, y: y(0)))
                        p.addLine(to: CGPoint(x: w, y: y(0)))
                    }
                    .stroke(T.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    Path { p in
                        for (i, pt) in points.enumerated() {
                            let at = CGPoint(x: x(i), y: y(pt.net))
                            if i == 0 { p.move(to: at) } else { p.addLine(to: at) }
                        }
                    }
                    .stroke(T.paper, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    if let last = points.last {
                        Circle()
                            .fill(GammaStyle.color(last.net))
                            .frame(width: 7, height: 7)
                            .position(x: x(points.count - 1), y: y(last.net))
                    }
                }
            }
            .frame(height: 96)
            HStack {
                Text(GammaStyle.stamp(points.first?.t ?? 0))
                Spacer()
                Text(GammaStyle.stamp(points.last?.t ?? 0))
            }
            .font(F.mono(11))
            .foregroundStyle(T.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Net gamma through the session, from \(Gamma.signed(nets.first ?? 0)) at \(GammaStyle.stamp(points.first?.t ?? 0)) to \(Gamma.signed(nets.last ?? 0)) at \(GammaStyle.stamp(points.last?.t ?? 0))"
        )
    }
}

// ── The strike ladder ────────────────────────────────────────────────

private struct GammaLadder: View {
    let gamma: Summary.Gamma

    var body: some View {
        // Highest strike on top, the way a price axis reads.
        let rows = Array(gamma.rows.reversed())
        let peak = Double(max(1, gamma.peak))
        // The spot line sits above the first strike at or below spot.
        let spotBefore = rows.first(where: { $0.strike <= gamma.spot })?.strike
        VStack(spacing: 0) {
            RuleLabel(leading: "\(rows.count) strikes around spot", trailing: "puts · calls · net")
            ForEach(rows) { r in
                if r.strike == spotBefore { spotLine }
                row(r, peak: peak)
            }
            if spotBefore == nil { spotLine }
        }
    }

    private var spotLine: some View {
        HStack(spacing: 8) {
            Text("spot \(Gamma.price(gamma.spot))").font(F.mono(11)).foregroundStyle(T.brass)
            Rectangle().fill(T.brass.opacity(0.7)).frame(height: 1)
        }
        .padding(.vertical, 4)
        .accessibilityLabel("Spot, \(Gamma.price(gamma.spot))")
    }

    private func tag(_ r: Summary.Gamma.Strike) -> (text: String, color: Color)? {
        if r.strike == gamma.callWall { return ("call wall", T.jade) }
        if r.strike == gamma.putWall { return ("put wall", T.coral) }
        return nil
    }

    private func row(_ r: Summary.Gamma.Strike, peak: Double) -> some View {
        let tag = tag(r)
        return RuledRow(minHeight: 34) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(Gamma.price(r.strike)).font(F.mono(13)).foregroundStyle(tag?.color ?? T.paper)
                    if let tag { Text(tag.text).font(F.mono(9.5)).foregroundStyle(tag.color) }
                }
                .frame(width: 62, alignment: .leading)
                GeometryReader { geo in
                    let half = geo.size.width / 2
                    let put = half * CGFloat(Double(abs(r.put)) / peak)
                    let call = half * CGFloat(Double(abs(r.call)) / peak)
                    ZStack(alignment: .leading) {
                        Rectangle().fill(T.line).frame(width: 1).offset(x: half)
                        Rectangle().fill(T.coral).frame(width: put, height: 6).offset(x: half - put)
                        Rectangle().fill(T.jade).frame(width: call, height: 6).offset(x: half + 1)
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 18)
                .accessibilityHidden(true)
                Text(Gamma.signed(r.net))
                    .font(F.mono(12))
                    .foregroundStyle(GammaStyle.color(r.net))
                    .frame(width: 70, alignment: .trailing)
            }
            .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "\(Gamma.price(r.strike))\(tag.map { ", \($0.text)" } ?? ""): calls \(Gamma.compact(r.call)), puts \(Gamma.compact(r.put)), net \(Gamma.signed(r.net))"
        )
    }
}
