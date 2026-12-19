import XCTest

final class PlaidClientTests: XCTestCase {
    private func client(_ t: FakePlaidTransport, _ keys: PlaidKeys = PlaidSamples.keys()) -> PlaidClient {
        PlaidClient(transport: t, keys: keys)
    }

    private func thrown(_ body: () async throws -> Void) async -> BankSourceError? {
        do { try await body(); return nil } catch let e as BankSourceError { return e } catch { XCTFail("\(error)"); return nil }
    }

    // ── Request shapes ───────────────────────────────────────────────

    func testKeysTravelInTheJSONBodyToTheSandboxHost() async throws {
        let t = FakePlaidTransport(["/accounts/get": [.http(200, PlaidSamples.accounts)]])
        _ = try await client(t).accounts(accessToken: PlaidSamples.accessToken)
        let req = try XCTUnwrap(t.requests.first)
        XCTAssertEqual(req.url?.absoluteString, "https://sandbox.plaid.com/accounts/get")
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertNil(req.value(forHTTPHeaderField: "PLAID-SECRET"), "keys go in the body, not headers")
        let body = t.bodies("/accounts/get")[0]
        XCTAssertEqual(body["client_id"] as? String, PlaidSamples.clientId)
        XCTAssertEqual(body["secret"] as? String, PlaidSamples.secret)
        XCTAssertEqual(body["access_token"] as? String, PlaidSamples.accessToken)
    }

    func testProductionKeysUseTheProductionHost() async throws {
        let t = FakePlaidTransport(["/item/remove": [.http(200, #"{"request_id":"x"}"#)]])
        try await client(t, PlaidSamples.keys(.production)).removeItem(accessToken: "access-production-1")
        XCTAssertEqual(t.requests.first?.url?.absoluteString, "https://production.plaid.com/item/remove")
    }

    func testHostedLinkTokenRequest() async throws {
        let t = FakePlaidTransport(["/link/token/create": [.http(200, #"{"link_token":"link-sandbox-1","expiration":"2025-12-06T09:46:40Z","hosted_link_url":"https://secure.plaid.com/hl/abc","request_id":"r"}"#)]])
        let created = try await client(t).createHostedLinkToken(clientUserId: "budgetr-u1", completionRedirectURI: PlaidLink.completionRedirectURI)
        XCTAssertEqual(created.hostedLinkUrl, "https://secure.plaid.com/hl/abc")
        let body = t.bodies("/link/token/create")[0]
        XCTAssertEqual(body["client_name"] as? String, "budgetr")
        XCTAssertEqual(body["language"] as? String, "en")
        XCTAssertEqual(body["country_codes"] as? [String], ["US"])
        XCTAssertEqual(body["products"] as? [String], ["transactions"])
        XCTAssertEqual(body["optional_products"] as? [String], ["investments"])
        XCTAssertEqual((body["user"] as? [String: Any])?["client_user_id"] as? String, "budgetr-u1")
        XCTAssertEqual((body["transactions"] as? [String: Any])?["days_requested"] as? Int, 730)
        let hosted = try XCTUnwrap(body["hosted_link"] as? [String: Any])
        XCTAssertEqual(hosted["completion_redirect_uri"] as? String, "budgetr-plaid://hosted-link-complete")
        XCTAssertEqual(hosted["is_mobile_app"] as? Bool, false)
        XCTAssertNil(body["redirect_uri"])
    }

    func testHostedLinkWithAnOAuthRedirectIsAMobileAppSession() async throws {
        let t = FakePlaidTransport(["/link/token/create": [.http(200, #"{"link_token":"l","hosted_link_url":"https://secure.plaid.com/hl/x"}"#)]])
        _ = try await client(t, PlaidSamples.keys(redirect: "https://example.com/plaid/oauth")).createHostedLinkToken(
            clientUserId: "u", completionRedirectURI: PlaidLink.completionRedirectURI)
        let body = t.bodies("/link/token/create")[0]
        XCTAssertEqual(body["redirect_uri"] as? String, "https://example.com/plaid/oauth")
        XCTAssertEqual((body["hosted_link"] as? [String: Any])?["is_mobile_app"] as? Bool, true)
    }

    func testSyncSendsCursorOnlyWhenThereIsOne() async throws {
        let page = PlaidSamples.sync(next: "c1")
        let t = FakePlaidTransport(["/transactions/sync": [.http(200, page), .http(200, page)]])
        _ = try await client(t).transactionsSync(accessToken: PlaidSamples.accessToken, cursor: nil)
        _ = try await client(t).transactionsSync(accessToken: PlaidSamples.accessToken, cursor: "c0")
        let bodies = t.bodies("/transactions/sync")
        XCTAssertNil(bodies[0]["cursor"])
        XCTAssertEqual(bodies[0]["count"] as? Int, 500)
        XCTAssertEqual(bodies[1]["cursor"] as? String, "c0")
    }

    // ── Error mapping ────────────────────────────────────────────────

    func testItemLoginRequiredIsAuthRevoked() async {
        let t = FakePlaidTransport(["/accounts/get": [.http(400, PlaidSamples.error(
            type: "ITEM_ERROR", code: "ITEM_LOGIN_REQUIRED", message: "the login details of this item have changed",
            display: "Please update your credentials."))]])
        let e = await thrown { _ = try await self.client(t).accounts(accessToken: PlaidSamples.accessToken) }
        XCTAssertEqual(e, .authRevoked)
    }

    func testRateLimitsAreRateLimited() async {
        let t = FakePlaidTransport(["/transactions/sync": [
            .http(429, PlaidSamples.error(type: "RATE_LIMIT_EXCEEDED", code: "TRANSACTIONS_SYNC_LIMIT", message: "rate limit exceeded"),
                  ["Retry-After": "30"]),
            .http(400, PlaidSamples.error(type: "RATE_LIMIT_EXCEEDED", code: "RATE_LIMIT", message: "slow down")),
        ]])
        let c = client(t)
        let first = await thrown { _ = try await c.transactionsSync(accessToken: "access-x-1", cursor: nil) }
        guard case .rateLimited(let retry)? = first else { return XCTFail("\(String(describing: first))") }
        XCTAssertNotNil(retry)
        let second = await thrown { _ = try await c.transactionsSync(accessToken: "access-x-1", cursor: nil) }
        XCTAssertEqual(second, .rateLimited(retryAfter: nil))
    }

    func testOtherErrorsCarryPlaidsDisplayMessage() async {
        let t = FakePlaidTransport(["/accounts/get": [
            .http(400, PlaidSamples.error(type: "INSTITUTION_ERROR", code: "INSTITUTION_DOWN", message: "this institution is not currently responding",
                                          display: "This financial institution is not currently responding to requests.")),
            .http(400, PlaidSamples.error(type: "INVALID_INPUT", code: "INVALID_API_KEYS", message: "invalid client_id or secret provided")),
            .http(500, "<html>oops</html>"),
            .http(200, "not json"),
            .fail(URLError(.notConnectedToInternet)),
        ]])
        let c = client(t)
        let call = { _ = try await c.accounts(accessToken: PlaidSamples.accessToken) }
        let down = await thrown(call)
        XCTAssertEqual(down, .provider(code: "PLAID_INSTITUTION_DOWN", message: "Plaid: This financial institution is not currently responding to requests."))
        let keys = await thrown(call)
        XCTAssertEqual(keys, .provider(code: "PLAID_INVALID_API_KEYS", message: "Plaid: invalid client_id or secret provided"))
        let html = await thrown(call)
        XCTAssertEqual(html?.code, "PLAID_HTTP_500")
        let garbage = await thrown(call)
        XCTAssertEqual(garbage, .badResponse)
        let offline = await thrown(call)
        XCTAssertEqual(offline, .transport("network error \(URLError.notConnectedToInternet.rawValue)"))
    }

    // ── Secrets never leak ───────────────────────────────────────────

    func testCredentialsNeverAppearInThrownErrors() async {
        let echo = "bad request for client \(PlaidSamples.clientId) secret \(PlaidSamples.secret) token \(PlaidSamples.accessToken)"
        let t = FakePlaidTransport(["/accounts/get": [.http(400, PlaidSamples.error(type: "INVALID_REQUEST", code: "INVALID_FIELD", message: echo))]])
        let e = await thrown { _ = try await self.client(t).accounts(accessToken: PlaidSamples.accessToken) }
        let text = [String(describing: e), e?.userMessage ?? "", e?.code ?? "", e.map { "\($0)" } ?? ""].joined(separator: " ")
        for secret in [PlaidSamples.clientId, PlaidSamples.secret, PlaidSamples.accessToken] {
            XCTAssertFalse(text.contains(secret), "leaked \(secret.prefix(6))…")
        }
        XCTAssertEqual(e?.code, "PLAID_INVALID_FIELD")
    }

    func testKeysAndCredentialsDescribeThemselvesRedacted() {
        let k = PlaidSamples.keys()
        for text in ["\(k)", String(reflecting: k), { var s = ""; dump(k, to: &s); return s }(),
                     "\(PlaidSamples.credential)", { var s = ""; dump(PlaidSamples.credential, to: &s); return s }()] {
            XCTAssertFalse(text.contains(PlaidSamples.secret))
            XCTAssertFalse(text.contains(PlaidSamples.clientId))
            XCTAssertFalse(text.contains(PlaidSamples.accessToken))
        }
    }

    // ── Link outcome ─────────────────────────────────────────────────

    private func outcome(_ json: String) throws -> PlaidLink.Outcome {
        PlaidLink.outcome(of: try PlaidClient.decoder.decode(PlaidAPI.LinkTokenGetResponse.self, from: Data(json.utf8)))
    }

    func testLinkOutcomeReadsItemAddResultsThenOnSuccess() throws {
        XCTAssertEqual(try outcome("""
        {"link_token":"l","link_sessions":[{"link_session_id":"43face8b","started_at":"2024-01-01T00:00:00Z","finished_at":"2024-01-01T00:02:00Z",
         "results":{"item_add_results":[{"public_token":"public-sandbox-1","institution":{"name":"First Platypus Bank","institution_id":"ins_109508"},"accounts":[]}]}}]}
        """), .linked(publicToken: "public-sandbox-1", institutionName: "First Platypus Bank"))
        XCTAssertEqual(try outcome("""
        {"link_sessions":[{"link_session_id":"s","on_success":{"public_token":"public-sandbox-2","metadata":{"institution":{"name":"Tartan Bank"}}}}]}
        """), .linked(publicToken: "public-sandbox-2", institutionName: "Tartan Bank"))
        XCTAssertEqual(try outcome(#"{"link_sessions":[{"link_session_id":"s","finished_at":"2024-01-01T00:02:00Z","exit":{"error":null,"metadata":{"status":"requires_credentials"}}}]}"#),
                       .exited(nil))
        XCTAssertEqual(try outcome(#"{"link_token":"l","link_sessions":[]}"#), .pending)
        XCTAssertEqual(try outcome(#"{"link_token":"l"}"#), .pending)
    }
}
