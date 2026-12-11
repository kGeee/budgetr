import XCTest

final class SimpleFINClientTests: XCTestCase {
    private func claim(_ token: String, _ transport: FakeSimpleFINTransport) async -> Result<String, BankSourceError> {
        do { return .success(try await SimpleFINClient(transport: transport).claimAccessURL(setupToken: token)) }
        catch { return .failure(error as! BankSourceError) }
    }

    private func fetch(_ transport: FakeSimpleFINTransport, access: String = SFTest.access) async -> Result<Any, BankSourceError> {
        do {
            return .success(try await SimpleFINClient(transport: transport)
                .fetchAccountSet(accessURL: access, window: (100, 200), now: Date(timeIntervalSince1970: 1000)))
        } catch { return .failure(error as! BankSourceError) }
    }

    private func code<T>(_ r: Result<T, BankSourceError>) -> String? {
        if case .failure(let e) = r { return e.code }
        return nil
    }

    // ── claim ──────────────────────────────────────────────────────────

    func testClaimPostsEmptyBodyAndReturnsAccessURL() async throws {
        let t = FakeSimpleFINTransport([.http(200, "\(SFTest.access)\n")])
        let result = await claim(SFTest.b64(SFTest.claim), t)
        XCTAssertEqual(try result.get(), SFTest.access)
        XCTAssertEqual(t.requests.count, 1)
        XCTAssertEqual(t.requests[0].url?.absoluteString, SFTest.claim)
        XCTAssertEqual(t.requests[0].httpMethod, "POST")
        XCTAssertEqual(t.requests[0].httpBody?.count ?? 0, 0)
        XCTAssertNil(t.requests[0].value(forHTTPHeaderField: "Authorization"))
    }

    func testClaimStatusMapping() async {
        let used = await claim(SFTest.b64(SFTest.claim), FakeSimpleFINTransport([.http(403, "")]))
        XCTAssertEqual(code(used), "SIMPLEFIN_TOKEN_USED")
        if case .failure(let e) = used { XCTAssertEqual(e, .setupTokenAlreadyUsed) }

        // The web maps every other claim failure (402 included) to CLAIM_FAILED.
        for status in [402, 404, 500] {
            let r = await claim(SFTest.b64(SFTest.claim), FakeSimpleFINTransport([.http(status, "")]))
            XCTAssertEqual(code(r), "SIMPLEFIN_CLAIM_FAILED", "\(status)")
        }
    }

    func testClaimRefusesUnusableAccessURLInResponse() async {
        let r = await claim(SFTest.b64(SFTest.claim), FakeSimpleFINTransport([.http(200, "https://no-creds.example.com/x")]))
        XCTAssertEqual(code(r), "SIMPLEFIN_BAD_ACCESS_URL")
    }

    func testClaimNeverSendsAnythingForAMalformedToken() async {
        let t = FakeSimpleFINTransport([.http(200, SFTest.access)])
        let r = await claim("garbage!", t)
        XCTAssertEqual(code(r), "SIMPLEFIN_BAD_TOKEN")
        XCTAssertEqual(t.requestCount, 0)
    }

    func testClaimTransportFailureIsUnreachableWithoutTheURL() async {
        let err = URLError(.notConnectedToInternet, userInfo: [NSURLErrorFailingURLStringErrorKey: SFTest.claim])
        let r = await claim(SFTest.b64(SFTest.claim), FakeSimpleFINTransport([.fail(err)]))
        XCTAssertEqual(code(r), "SIMPLEFIN_UNREACHABLE")
        if case .failure(.transport(let detail)) = r { XCTAssertFalse(detail.contains("simplefin.org")) }
    }

    // ── fetch ──────────────────────────────────────────────────────────

    func testFetchAsksForVersion2WindowAndPendingWithBasicAuth() async throws {
        let t = FakeSimpleFINTransport([.http(200, #"{"accounts":[]}"#)])
        _ = try await fetch(t).get()
        let req = try XCTUnwrap(t.requests.first)
        let comps = try XCTUnwrap(URLComponents(url: req.url!, resolvingAgainstBaseURL: false))
        XCTAssertEqual("\(comps.scheme!)://\(comps.host!)\(comps.path)", "https://beta-bridge.simplefin.org/simplefin/accounts")
        XCTAssertNil(comps.user)
        XCTAssertNil(comps.password)
        XCTAssertFalse(req.url!.absoluteString.contains("user1"))
        let q = Dictionary(uniqueKeysWithValues: (comps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(q, ["version": "2", "start-date": "100", "end-date": "200", "pending": "1"])
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Basic \(SFTest.b64("user1:p@ss"))")
    }

    func testFetchStatusMapping() async {
        let cases: [(Int, String)] = [(403, "SIMPLEFIN_ACCESS_REVOKED"), (402, "SIMPLEFIN_PAYMENT_REQUIRED"),
                                      (429, "RATE_LIMITED"), (500, "SIMPLEFIN_HTTP_500"), (401, "SIMPLEFIN_HTTP_401"),
                                      (302, "SIMPLEFIN_HTTP_302")]
        for (status, expected) in cases {
            let r = await fetch(FakeSimpleFINTransport([.http(status, "")]))
            XCTAssertEqual(code(r), expected, "\(status)")
        }
        let revoked = await fetch(FakeSimpleFINTransport([.http(403, "")]))
        if case .failure(let e) = revoked { XCTAssertEqual(e, .authRevoked) }
    }

    func testFetch429CarriesRetryAfter() async {
        let r = await fetch(FakeSimpleFINTransport([.http(429, "", ["Retry-After": "120"])]))
        guard case .failure(.rateLimited(let retry)) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(retry, Date(timeIntervalSince1970: 1120))
    }

    func testFetchRejectsBodyWithoutAccountsArray() async {
        for body in [#"{"nope":1}"#, "not json", #"[1,2]"#, #"{"accounts":{}}"#] {
            let r = await fetch(FakeSimpleFINTransport([.http(200, body)]))
            XCTAssertEqual(code(r), "SIMPLEFIN_BAD_RESPONSE", body)
        }
    }

    func testFetchTransportFailure() async {
        let r = await fetch(FakeSimpleFINTransport([.fail(URLError(.timedOut))]))
        XCTAssertEqual(code(r), "SIMPLEFIN_UNREACHABLE")
    }

    func testErrorMessagesNeverContainCredentials() async {
        for status in [401, 402, 403, 500] {
            let r = await fetch(FakeSimpleFINTransport([.http(status, "")]))
            if case .failure(let e) = r {
                XCTAssertFalse(e.userMessage.contains("user1"))
                XCTAssertFalse(e.userMessage.contains("p@ss"))
                XCTAssertFalse("\(e)".contains("user1"))
            }
        }
    }
}
