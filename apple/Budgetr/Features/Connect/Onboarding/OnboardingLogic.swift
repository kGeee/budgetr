import Foundation

// The SimpleFIN onboarding's decisions, kept free of SwiftUI so the test
// target compiles them directly: the steps, where the user is (persisted so a
// trip to Safari — or the app being killed while there — resumes in place),
// checking a pasted token before any network call, and the words for errors
// and results.

/// The guided SimpleFIN steps, in order.
enum OnboardingStep: Int, Codable, CaseIterable, Comparable {
    case intro = 0
    case account
    case token
    case paste
    case connected

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var title: String {
        switch self {
        case .intro: return "What you need"
        case .account: return "Create your SimpleFIN account and connect your banks"
        case .token: return "Create a setup token"
        case .paste: return "Paste the token"
        case .connected: return "You're connected"
        }
    }
}

/// Where the flow starts and which steps it shows.
enum OnboardingEntry: String, Codable {
    /// First run: every step.
    case firstRun
    /// "Add another bank" from Connections: SimpleFIN is already familiar, so
    /// no intro.
    case addBank

    var steps: [OnboardingStep] {
        switch self {
        case .firstRun: return OnboardingStep.allCases
        case .addBank: return OnboardingStep.allCases.filter { $0 != .intro }
        }
    }

    var first: OnboardingStep { steps[0] }
}

/// The flow's position, saved on every step change. Never holds the token:
/// a setup token is a one-time credential and stays in memory only.
struct OnboardingProgress: Codable, Equatable {
    var entry: OnboardingEntry
    var step: OnboardingStep
    /// Set once the token is claimed; the "connected" step reads its accounts.
    var connectionId: String?

    init(entry: OnboardingEntry, step: OnboardingStep? = nil, connectionId: String? = nil) {
        self.entry = entry
        self.step = step ?? entry.first
        self.connectionId = connectionId
    }

    /// Steps shown as dots, and this one's index among them.
    var position: (index: Int, count: Int) {
        let steps = entry.steps
        return (steps.firstIndex(of: step) ?? 0, steps.count)
    }

    /// The step before this one, or nil at the first (back leaves the flow).
    /// Once connected there is no going back: the token is spent.
    var previous: OnboardingStep? {
        if step == .connected { return nil }
        let steps = entry.steps
        guard let i = steps.firstIndex(of: step), i > 0 else { return nil }
        return steps[i - 1]
    }

    var next: OnboardingStep? {
        let steps = entry.steps
        guard let i = steps.firstIndex(of: step), i + 1 < steps.count else { return nil }
        return steps[i + 1]
    }

    /// Under way (past the first step, or connected but not yet finished): the
    /// shell keeps the flow on screen. The first sync fills the ledger while
    /// the flow is still showing, and without this the shell would swap in the
    /// app underneath it mid-connect.
    var holdsShell: Bool { step > entry.first || connectionId != nil }

    // ── Persistence ──────────────────────────────────────────────────

    static func key(_ entry: OnboardingEntry) -> String { "budgetr.onboarding.simplefin.\(entry.rawValue)" }

    static func load(_ entry: OnboardingEntry, from defaults: UserDefaults = .standard) -> OnboardingProgress? {
        guard let data = defaults.data(forKey: key(entry)),
              let saved = try? JSONDecoder().decode(OnboardingProgress.self, from: data),
              saved.entry == entry, entry.steps.contains(saved.step) else { return nil }
        // Connected without an id would show nothing: start the paste again.
        if saved.step == .connected && saved.connectionId == nil {
            return OnboardingProgress(entry: entry, step: .paste)
        }
        return saved
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key(entry)) }
    }

    static func clear(_ entry: OnboardingEntry, from defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(entry))
    }
}

/// Checks a pasted token before it is sent anywhere.
enum TokenCheck: Equatable {
    case empty
    /// Obviously not a setup token; the sentence says why.
    case invalid(String)
    case looksValid

    static func evaluate(_ raw: String) -> TokenCheck {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        do {
            _ = try SimpleFINSetup.decodeSetupToken(trimmed)
            return .looksValid
        } catch let error as BankSourceError {
            return .invalid(error.userMessage)
        } catch {
            return .invalid(SimpleFINSetup.notAToken)
        }
    }
}

/// What to do next after a failed connect, beyond the provider's own words
/// (which are always shown verbatim above this).
enum ConnectRecovery {
    static func advice(for error: BankSourceError?) -> String? {
        switch error {
        case .setupTokenAlreadyUsed?:
            return "A setup token works only once. Go back a step, create a new token on SimpleFIN Bridge, and paste that one."
        case .paymentRequired?:
            return "Your SimpleFIN subscription needs attention. Sign in to SimpleFIN Bridge, check your payment, then try again with a new setup token."
        case .invalidSetupToken?:
            return "Copy the whole token from SimpleFIN Bridge (it is one long line of letters and numbers) and paste it again."
        case .transport?:
            return "Check your connection and try again. The token isn't used up until SimpleFIN accepts it."
        default:
            return nil
        }
    }

    /// Recovery that sends the user back to create a fresh token.
    static func needsNewToken(_ error: BankSourceError?) -> Bool {
        switch error {
        case .setupTokenAlreadyUsed?, .paymentRequired?: return true
        default: return false
        }
    }
}

/// The words on the "connected" step.
enum ConnectedCopy {
    static func dayFormatter() -> DateFormatter {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }

    /// "412 transactions, back to Sep 11 (90 days)" — or why there are none.
    static func history(_ inventory: ConnectionInventory, now: Date = Date()) -> String {
        let n = inventory.transactionCount
        guard n > 0, let earliest = inventory.earliestDate,
              let date = dayFormatter().date(from: earliest) else {
            return inventory.accounts.isEmpty
                ? "No accounts arrived yet. SimpleFIN may still be connecting your banks; pull to refresh in a little while."
                : "No transactions yet. Some banks send history a day after connecting."
        }
        let label = DateFormatter()
        label.timeZone = TimeZone(identifier: "UTC")
        label.dateFormat = "MMM d"
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let days = max(1, utc.dateComponents([.day], from: date, to: now).day ?? 0)
        return "\(n) transaction\(n == 1 ? "" : "s"), back to \(label.string(from: date)) (\(days) day\(days == 1 ? "" : "s"))"
    }

    static func accountCount(_ inventory: ConnectionInventory) -> String {
        let n = inventory.accounts.count
        return "\(n) account\(n == 1 ? "" : "s") found"
    }

    static func typeLabel(_ type: String) -> String {
        switch type {
        case "depository": return "Cash"
        case "credit": return "Card"
        case "investment": return "Investment"
        case "loan": return "Loan"
        default: return "Other"
        }
    }
}
