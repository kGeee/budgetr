import Foundation

/// Plaid Hosted Link, without Plaid's SDK.
///
/// 1. `/link/token/create` with a `hosted_link` object → `hosted_link_url`.
/// 2. The app opens that URL in an `ASWebAuthenticationSession` whose callback
///    scheme is `PlaidLink.callbackScheme`. Plaid sends the browser to
///    `completionRedirectURI` when the session ends — successfully or not — and
///    the session closes on it. (A custom scheme needs no Info.plist entry and
///    no Plaid Dashboard registration.)
/// 3. The redirect is not proof of success, so the app asks `/link/token/get`
///    for the session's result: a `public_token` (→ `BankConnecting.connect`),
///    an exit, or nothing yet (poll again shortly).
enum PlaidLink {
    static let callbackScheme = "budgetr-plaid"
    static let completionRedirectURI = "budgetr-plaid://hosted-link-complete"

    /// A Hosted Link session ready to open.
    struct Session: Equatable, Sendable {
        let linkToken: String
        let url: URL
    }

    /// What `/link/token/get` says about a session.
    enum Outcome: Equatable, Sendable {
        /// The user linked an Item. `publicToken` is what `connect(setupToken:)` takes.
        case linked(publicToken: String, institutionName: String?)
        /// The user left without linking; the message is Plaid's, if any.
        case exited(String?)
        /// Nothing finished yet.
        case pending
    }

    /// Reads a `/link/token/get` response. `results.item_add_results` is
    /// preferred; the deprecated `on_success` is the fallback.
    static func outcome(of response: PlaidAPI.LinkTokenGetResponse) -> Outcome {
        let sessions = response.linkSessions ?? []
        for session in sessions {
            for result in session.results?.itemAddResults ?? [] {
                if let token = result.publicToken, !token.isEmpty {
                    return .linked(publicToken: token, institutionName: result.institution?.name)
                }
            }
            if let token = session.onSuccess?.publicToken, !token.isEmpty {
                return .linked(publicToken: token, institutionName: session.onSuccess?.metadata?.institution?.name)
            }
        }
        if let exit = sessions.last(where: { $0.exit != nil || $0.finishedAt != nil }) {
            let text = exit.exit?.error?.displayMessage ?? exit.exit?.error?.errorMessage
            return .exited(text)
        }
        return .pending
    }
}
