import SwiftUI

// Small pieces the onboarding steps share. Design system only: T colours,
// F faces (all relative to a Dynamic Type style), Card, PillButton.

/// "Step 2 of 5" as dots: the current one long and jade, done ones dim jade.
struct ProgressDots: View {
    let index: Int
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(i == index ? T.jade : (i < index ? T.jade.opacity(0.4) : T.line))
                    .frame(width: i == index ? 22 : 7, height: 7)
            }
        }
        .animation(M.settle, value: index)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(index + 1) of \(count)")
    }
}

/// The step's headline and one-line lede.
struct StepHeader: View {
    let title: String
    let lede: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(F.display(24))
                .foregroundStyle(T.paper)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(lede)
                .font(F.body(14))
                .foregroundStyle(T.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Numbered instructions in a card.
struct NumberedSteps: View {
    let items: [String]

    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, text in
                    NumberedRow(number: i + 1, text: text)
                }
            }
        }
    }
}

private struct NumberedRow: View {
    let number: Int
    let text: String
    @ScaledMetric(relativeTo: .body) private var badge: CGFloat = 24

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(F.monoSemibold(12))
                .foregroundStyle(T.jade)
                .frame(width: badge, height: badge)
                .background(Circle().fill(T.jade.opacity(0.12)))
            Text(text)
                .font(F.body(14))
                .foregroundStyle(T.paper)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number). \(text)")
    }
}

/// An icon and a sentence: the quiet facts under a step.
struct NoteRow: View {
    let symbol: String
    let text: String
    var tint: Color = T.jade

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(.footnote, weight: .medium))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(F.body(13))
                .foregroundStyle(T.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

/// An error, verbatim, with optional advice beneath it.
struct ErrorBlock: View {
    let message: String
    var advice: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(T.coral)
                    .accessibilityHidden(true)
                Text(message)
                    .font(F.body(13.5))
                    .foregroundStyle(T.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let advice {
                Text(advice)
                    .font(F.body(13))
                    .foregroundStyle(T.muted)
                    .padding(.leading, 24)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Error. \(message) \(advice ?? "")")
    }
}

/// "Open SimpleFIN Bridge ↗": a secondary pill that opens the in-app browser.
struct OpenSiteButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        PillButton(title: title, systemImage: "safari", role: .standard, action: action)
            .accessibilityHint("Opens in a browser inside budgetr. Close it to come back here.")
    }
}

/// SimpleFIN's pages, opened from the steps.
enum SimpleFINLinks {
    static let bridge = URL(string: "https://bridge.simplefin.org")!
    static let createToken = URL(string: "https://bridge.simplefin.org/simplefin/create")!
}
