import Foundation

/// Plaid's REST API over an injectable transport, with the user's own keys.
///
/// Every call is `POST <environment host>/<path>` with a JSON body carrying
/// `client_id` and `secret` (plaid.com/docs/api: "in the request body or in the
/// headers"; the body keeps them out of any header logging). Errors are
/// `BankSourceError`s whose text is either a fixed sentence or Plaid's own
/// message with every credential scrubbed out — never the keys or a token.
struct PlaidClient: Sendable {
    let transport: PlaidTransport
    let keys: PlaidKeys

    /// /transactions/sync page size (Plaid's maximum).
    static let syncPageSize = 500
    /// Products requested in Link: transactions required (depository + credit),
    /// investments optional so a bank without a brokerage still links (web
    /// PLAID_PRODUCTS / PLAID_OPTIONAL_PRODUCTS).
    static let products = ["transactions"]
    static let optionalProducts = ["investments"]
    /// Plaid's maximum history on first sync.
    static let daysRequested = 730

    init(transport: PlaidTransport, keys: PlaidKeys) {
        self.transport = transport
        self.keys = keys
    }

    // MARK: Link

    /// POST /link/token/create with a `hosted_link` object, so Plaid returns a
    /// `hosted_link_url` to open in the in-app browser session.
    func createHostedLinkToken(clientUserId: String, completionRedirectURI: String) async throws -> PlaidAPI.LinkTokenCreateResponse {
        var hosted: [String: Any] = ["completion_redirect_uri": completionRedirectURI]
        var body: [String: Any] = [
            "client_name": "budgetr",
            "language": "en",
            "country_codes": ["US"],
            "user": ["client_user_id": clientUserId],
            "products": Self.products,
            "optional_products": Self.optionalProducts,
            "transactions": ["days_requested": Self.daysRequested],
        ]
        if let redirect = keys.oauthRedirectURI {
            // Docs: redirect_uri is required when hosted_link.is_mobile_app is true.
            hosted["is_mobile_app"] = true
            body["redirect_uri"] = redirect
        } else {
            hosted["is_mobile_app"] = false
        }
        body["hosted_link"] = hosted
        return try await post("/link/token/create", body)
    }

    /// POST /link/token/get — the session results, including the public token
    /// once the user has linked an Item.
    func getLinkToken(_ linkToken: String) async throws -> PlaidAPI.LinkTokenGetResponse {
        try await post("/link/token/get", ["link_token": linkToken], secrets: [linkToken])
    }

    /// POST /item/public_token/exchange.
    func exchange(publicToken: String) async throws -> PlaidAPI.ExchangeResponse {
        try await post("/item/public_token/exchange", ["public_token": publicToken], secrets: [publicToken])
    }

    // MARK: Data

    /// POST /accounts/get (free; balances as cached at Plaid's last update).
    func accounts(accessToken: String) async throws -> PlaidAPI.AccountsResponse {
        try await post("/accounts/get", ["access_token": accessToken], secrets: [accessToken])
    }

    /// POST /transactions/sync, one page. `cursor` nil = from the beginning.
    func transactionsSync(accessToken: String, cursor: String?, count: Int = PlaidClient.syncPageSize) async throws -> PlaidAPI.TransactionsSyncResponse {
        var body: [String: Any] = [
            "access_token": accessToken,
            "count": count,
            "options": ["days_requested": Self.daysRequested],
        ]
        if let cursor, !cursor.isEmpty { body["cursor"] = cursor }
        return try await post("/transactions/sync", body, secrets: [accessToken])
    }

    /// POST /investments/holdings/get.
    func holdings(accessToken: String) async throws -> PlaidAPI.HoldingsResponse {
        try await post("/investments/holdings/get", ["access_token": accessToken], secrets: [accessToken])
    }

    /// POST /item/remove — invalidates the access token at Plaid.
    func removeItem(accessToken: String) async throws {
        let _: PlaidAPI.Empty = try await post("/item/remove", ["access_token": accessToken], secrets: [accessToken])
    }

    // MARK: Plumbing

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    private func post<T: Decodable>(_ path: String, _ fields: [String: Any], secrets: [String] = []) async throws -> T {
        var body = fields
        body["client_id"] = keys.clientId
        body["secret"] = keys.secret
        var request = URLRequest(url: keys.environment.baseURL.appendingPathComponent(path), timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])

        let (data, response) = try await send(request)
        let scrub = [keys.clientId, keys.secret] + secrets
        guard (200..<300).contains(response.statusCode) else {
            throw Self.mapError(status: response.statusCode, data: data, response: response, scrub: scrub)
        }
        guard let value = try? Self.decoder.decode(T.self, from: data) else { throw BankSourceError.badResponse }
        return value
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request)
        } catch let error as BankSourceError {
            throw error
        } catch let error as URLError {
            throw BankSourceError.transport("network error \(error.code.rawValue)")
        } catch {
            throw BankSourceError.transport("network error")
        }
    }

    /// Plaid error body → `BankSourceError`:
    ///  * `ITEM_LOGIN_REQUIRED` → `.authRevoked` (the user must re-link);
    ///  * `error_type` `RATE_LIMIT_EXCEEDED` or HTTP 429 → `.rateLimited`;
    ///  * anything else → `.provider("PLAID_<error_code>", display message,
    ///    else Plaid's developer message, else a fixed sentence)`.
    static func mapError(status: Int, data: Data, response: HTTPURLResponse, scrub: [String], now: Date = Date()) -> BankSourceError {
        let body = try? decoder.decode(PlaidAPI.ErrorBody.self, from: data)
        let code = body?.errorCode ?? ""
        if code == "ITEM_LOGIN_REQUIRED" { return .authRevoked }
        if body?.errorType == "RATE_LIMIT_EXCEEDED" || status == 429 {
            return .rateLimited(retryAfter: retryAfter(response, now: now))
        }
        guard !code.isEmpty else {
            return .provider(code: "PLAID_HTTP_\(status)", message: "Plaid returned an error (HTTP \(status)).")
        }
        let text = [body?.displayMessage, body?.errorMessage]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let message = text.map { "Plaid: \(redact($0, scrub))" } ?? "Plaid returned an error (\(code))."
        return .provider(code: "PLAID_\(code)", message: message)
    }

    /// Removes any credential that a provider message might echo back.
    static func redact(_ text: String, _ secrets: [String]) -> String {
        secrets.filter { $0.count >= 4 }.reduce(text) { $0.replacingOccurrences(of: $1, with: "•••") }
    }

    static func retryAfter(_ response: HTTPURLResponse, now: Date) -> Date? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
              let seconds = Double(raw) else { return nil }
        return now.addingTimeInterval(seconds)
    }
}
