import SwiftUI

/// The front door on a phone with no ledger, no pairing and no bank: connect a
/// bank straight to this iPhone, or pair with budgetr on a Mac.
///
/// SimpleFIN leads because it is one pasted token; it opens the guided
/// `SimpleFINOnboardingView`, and a flow left half-way (the user went to
/// SimpleFIN's site and the app was closed) reopens at the same step. Pairing is the existing
/// `PairingView`, unchanged. Plaid, with the user's own developer keys, is the
/// quieter third option.
struct ConnectChoiceView: View {
    @State private var resuming = false

    var body: some View {
        BScreen("Welcome", eyebrow: "Get started") {
            intro.rise(0)

            NavigationLink {
                SimpleFINOnboardingView(entry: .firstRun)
            } label: {
                ChoiceCard(
                    symbol: "building.columns",
                    title: "Connect your bank",
                    detail: "Your accounts sync straight to this iPhone through SimpleFIN Bridge, a paid service. No Mac needed.",
                    tag: "Standalone"
                )
            }
            .buttonStyle(.pressScale)
            .simultaneousGesture(TapGesture().onEnded { Haptics.tap() })
            .rise(1)

            NavigationLink {
                PairingView()
            } label: {
                ChoiceCard(
                    symbol: "desktopcomputer",
                    title: "Pair with your Mac",
                    detail: "Already use budgetr on a Mac? Scan its code to see the same numbers here, live.",
                    tag: nil
                )
            }
            .buttonStyle(.pressScale)
            .simultaneousGesture(TapGesture().onEnded { Haptics.tap() })
            .rise(2)

            NavigationLink {
                PlaidConnectView()
            } label: {
                PlaidChoiceRow()
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture().onEnded { Haptics.tap() })
            .rise(3)
        }
        .navigationDestination(isPresented: $resuming) {
            SimpleFINOnboardingView(entry: .firstRun)
        }
        .onAppear {
            // Past the intro means the user had started; put them back there.
            if let saved = OnboardingProgress.load(.firstRun), saved.step > .intro { resuming = true }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 12) {
            BrandMark(size: 42, showsWordmark: false)
            Text("Where should your numbers come from?")
                .font(F.display(24))
                .foregroundStyle(T.paper)
                .fixedSize(horizontal: false, vertical: true)
            Text("You can change this later in More.")
                .font(F.body(13))
                .foregroundStyle(T.muted)
        }
        .padding(.bottom, 4)
    }
}

/// One way in: icon, title, a sentence, and a chevron.
private struct ChoiceCard: View {
    let symbol: String
    let title: String
    let detail: String
    let tag: String?

    var body: some View {
        Card(padding: 16) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(T.jade)
                    .frame(width: 40, height: 40)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(T.jade.opacity(0.12)))
                VStack(alignment: .leading, spacing: 5) {
                    titleLine
                    Text(detail)
                        .font(F.body(13))
                        .foregroundStyle(T.muted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(T.faint)
                    .padding(.top, 12)
            }
        }
        .contentShape(Rectangle())
    }

    private var titleLine: some View {
        HStack(spacing: 8) {
            Text(title).font(F.semibold(16)).foregroundStyle(T.paper)
            if let tag {
                Text(tag.uppercased())
                    .font(F.monoSemibold(9.5))
                    .foregroundStyle(T.brass)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(T.brass.opacity(0.12)))
            }
        }
    }
}

/// "Use Plaid instead": for people with their own Plaid developer keys.
private struct PlaidChoiceRow: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("Use Plaid instead")
                .font(F.medium(13.5))
                .foregroundStyle(T.muted)
            Text("YOUR OWN KEYS")
                .font(F.monoSemibold(9))
                .foregroundStyle(T.faint)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .overlay(Capsule().strokeBorder(T.line, lineWidth: 0.75))
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(T.faint)
        }
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
    }
}

#Preview {
    NavigationStack { ConnectChoiceView() }
        .environmentObject(ConnectModel.preview([]))
        .environmentObject(CompanionStore())
        .environmentObject(AppModel())
        .preferredColorScheme(.dark)
}
