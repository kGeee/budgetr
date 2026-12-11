import Foundation

/// Which Plaid environment a set of keys (and every access token made with
/// them) belongs to. Plaid has two: Sandbox (fake banks, free) and Production.
enum PlaidEnvironment: String, Codable, CaseIterable, Sendable {
    case sandbox
    case production

    /// API host (plaid.com/docs/api: "Plaid has two environments").
    var baseURL: URL {
        switch self {
        case .sandbox: return URL(string: "https://sandbox.plaid.com")!
        case .production: return URL(string: "https://production.plaid.com")!
        }
    }

    var label: String {
        switch self {
        case .sandbox: return "Sandbox"
        case .production: return "Production"
        }
    }
}

/// The user's own Plaid developer keys (self-hosted tier). Kept only in this
/// device's Keychain (`PlaidCredentialStore`).
///
/// Descriptions are redacted so a stray `print`/`dump`/string interpolation can
/// never put the secret in a log or an error message.
struct PlaidKeys: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var clientId: String
    var secret: String
    var environment: PlaidEnvironment
    /// Optional OAuth `redirect_uri` (a Universal Link registered in the Plaid
    /// Dashboard). When set, Hosted Link is created with `is_mobile_app: true`
    /// so OAuth banks can hand off to their own app; when nil, the whole flow
    /// stays inside the in-app browser session.
    var oauthRedirectURI: String?

    init(clientId: String, secret: String, environment: PlaidEnvironment, oauthRedirectURI: String? = nil) {
        self.clientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        self.secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        self.environment = environment
        let redirect = oauthRedirectURI?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.oauthRedirectURI = redirect.isEmpty ? nil : redirect
    }

    var isComplete: Bool { !clientId.isEmpty && !secret.isEmpty }

    var description: String { "PlaidKeys(\(environment.rawValue), redacted)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["environment": environment]) }
}

/// One linked Plaid Item: its access token, made in one environment. Stored in
/// the Keychain per connection id; never in Core Data, iCloud or UserDefaults.
struct PlaidItemCredential: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    var accessToken: String
    var itemId: String
    var environment: PlaidEnvironment

    var description: String { "PlaidItemCredential(\(environment.rawValue), redacted)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: ["environment": environment]) }
}
