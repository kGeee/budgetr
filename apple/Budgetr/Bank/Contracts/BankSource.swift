import Foundation

/// A failure talking to a bank aggregator. Every case maps to one stable
/// `code` (stored in `CDItem.error`, matching the web's `items.error` codes) and
/// one sentence for the user.
enum BankSourceError: Error, Equatable, Sendable {
    /// The pasted setup token isn't usable; the associated text says why, ready to show.
    case invalidSetupToken(String)
    /// SimpleFIN 403 on claim: the token was already used (maybe by someone else).
    case setupTokenAlreadyUsed
    /// The provider no longer accepts the stored credential (SimpleFIN 403 on
    /// fetch, Plaid ITEM_LOGIN_REQUIRED). The user must reconnect.
    case authRevoked
    /// SimpleFIN 402: the subscription needs payment.
    case paymentRequired
    /// Too soon to fetch again. Raised locally by the throttle (SimpleFIN: once an
    /// hour per connection) or from a provider 429. Not a failure to surface loudly.
    case rateLimited(retryAfter: Date?)
    /// The provider's own words, shown verbatim.
    case provider(code: String, message: String)
    /// The response couldn't be read.
    case badResponse
    /// Network / TLS / timeout; worth retrying later.
    case transport(String)

    /// Stable code. TOKEN_USED, ACCESS_REVOKED, PAYMENT_REQUIRED, BAD_RESPONSE and
    /// UNREACHABLE equal web/lib/integrations/simplefin.ts's `SimplefinError.code`s
    /// (other HTTP failures arrive as `.provider("SIMPLEFIN_HTTP_<status>", …)`);
    /// SIMPLEFIN_BAD_TOKEN and RATE_LIMITED are phone-only (the web throws a plain
    /// Error / skips silently for those).
    var code: String {
        switch self {
        case .invalidSetupToken: return "SIMPLEFIN_BAD_TOKEN"
        case .setupTokenAlreadyUsed: return "SIMPLEFIN_TOKEN_USED"
        case .authRevoked: return "SIMPLEFIN_ACCESS_REVOKED"
        case .paymentRequired: return "SIMPLEFIN_PAYMENT_REQUIRED"
        case .rateLimited: return "RATE_LIMITED"
        case .provider(let code, _): return code
        case .badResponse: return "SIMPLEFIN_BAD_RESPONSE"
        case .transport: return "SIMPLEFIN_UNREACHABLE"
        }
    }

    /// One sentence for the user.
    var userMessage: String {
        switch self {
        case .invalidSetupToken(let why): return why
        case .setupTokenAlreadyUsed:
            return "SimpleFIN says this setup token was already used or doesn't exist. Create a new one in SimpleFIN and paste it here."
        case .authRevoked: return "The bank connection no longer works. Reconnect it to keep syncing."
        case .paymentRequired: return "SimpleFIN says the subscription for this connection needs payment."
        case .rateLimited: return "Synced recently. Bank data refreshes about once a day, so this will try again later."
        case .provider(_, let message): return message
        case .badResponse: return "The bank service sent a response budgetr couldn't read."
        case .transport: return "Couldn't reach the bank service. budgetr will try again on the next sync."
        }
    }
}

/// One live connection to an aggregator, able to fetch its accounts.
///
/// Implemented by phase 1 (`Budgetr/Bank/SimpleFIN/`: SimpleFIN) and later by a
/// Plaid source behind the web proxy. Consumed by phase 3's refresh coordinator,
/// which hands the snapshot to `LedgerSyncing.apply`.
protocol BankSource: Sendable {
    var kind: BankProviderKind { get }
    var capabilities: BankCapabilities { get }
    /// The connection id this source fetches (see IDS in BankModels.swift).
    var connectionId: String { get }

    /// Fetches accounts + transactions.
    ///
    /// - Parameters:
    ///   - lastSuccessfulFetch: the previous successful fetch (`CDItem.lastSyncAt`),
    ///     or nil for the first sync. The source picks the window from it — for
    ///     SimpleFIN: first sync = the most history one request allows (90 days);
    ///     later = last fetch minus a 5-day overlap, capped at 90 days; end = now + 1 day.
    ///   - force: skip the throttle. Only for the first fetch right after connecting.
    /// - Throws: `BankSourceError`, including `.rateLimited` when not `force` and the
    ///   last fetch was under the provider's minimum interval ago (SimpleFIN: 1 hour).
    func fetch(since lastSuccessfulFetch: Date?, force: Bool) async throws -> BankSnapshot
}

extension BankSource {
    func fetch(since lastSuccessfulFetch: Date?) async throws -> BankSnapshot {
        try await fetch(since: lastSuccessfulFetch, force: false)
    }
}

/// Turns what the user pastes into a stored credential, and stored credentials
/// back into `BankSource`s. The credential (SimpleFIN Access URL) is kept in the
/// Keychain, this-device-only, under an account derived from the connection id;
/// it never goes into Core Data or iCloud.
///
/// Implemented by phase 1. Consumed by phase 3 (connect screen, refresh).
protocol BankConnecting: Sendable {
    var kind: BankProviderKind { get }
    /// Claims a one-time setup token, saves the durable credential, and returns
    /// the new connection's id. Claiming spends the token, so the credential is
    /// saved before anything else can fail.
    /// - Throws: `BankSourceError` (`.invalidSetupToken`, `.setupTokenAlreadyUsed`, `.transport`…).
    func connect(setupToken: String) async throws -> String
    /// A source for a connection whose credential is stored.
    /// - Throws: `BankSourceError.authRevoked` when no credential is stored for it.
    func source(forConnection connectionId: String) throws -> BankSource
    /// Deletes the stored credential. Idempotent.
    func forget(connectionId: String) throws
}
