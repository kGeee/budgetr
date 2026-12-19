import AuthenticationServices
import Foundation
import SwiftUI

/// Runs one Plaid Hosted Link connection, start to finish:
/// link token → Hosted Link in an in-app browser session → `/link/token/get`
/// for the public token → `ConnectModel.connect` (exchange + first sync).
@MainActor
final class PlaidLinkFlow: ObservableObject {
    enum Step: Equatable {
        case idle
        case opening
        case finishing
        case connecting
    }

    @Published private(set) var step: Step = .idle
    @Published var error: String?

    var working: Bool { step != .idle }

    /// - Returns: true when a bank was connected.
    func run(plaid: PlaidConnector, connect: ConnectModel, auth: WebAuthenticationSession) async -> Bool {
        guard !working else { return false }
        error = nil
        defer { step = .idle }
        do {
            step = .opening
            let session = try await plaid.startHostedLink()
            let finished = await present(session, auth: auth)
            step = .finishing
            // The redirect fires on success and on exit alike; ask Plaid which.
            let outcome = try await plaid.waitForOutcome(linkToken: session.linkToken, attempts: finished ? 6 : 2)
            return await handle(outcome, finished: finished, connect: connect)
        } catch let e as BankSourceError {
            error = e.userMessage
        } catch {
            self.error = "Couldn't start Plaid Link. Try again."
        }
        return false
    }

    /// Opens Hosted Link. Returns false when the user closed the browser sheet
    /// before Plaid redirected (they may still have linked, so the caller checks).
    private func present(_ session: PlaidLink.Session, auth: WebAuthenticationSession) async -> Bool {
        do {
            _ = try await auth.authenticate(using: session.url, callbackURLScheme: PlaidLink.callbackScheme,
                                            preferredBrowserSession: .ephemeral)
            return true
        } catch {
            return false
        }
    }

    private func handle(_ outcome: PlaidLink.Outcome, finished: Bool, connect: ConnectModel) async -> Bool {
        switch outcome {
        case .linked(let publicToken, _):
            step = .connecting
            switch await connect.connect(setupToken: publicToken, provider: .plaid) {
            case .connected: return true
            case .failed(let why): error = why
            }
        case .exited(let message):
            error = message ?? "Plaid Link closed before a bank was connected."
        case .pending:
            // Closed before starting: a cancel, not a failure.
            guard finished else { return false }
            error = "Plaid hasn't reported a connected bank. If you finished linking, try again in a moment."
        }
        return false
    }
}
