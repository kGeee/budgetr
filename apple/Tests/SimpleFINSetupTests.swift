import XCTest

/// Records requests and answers them from a script; never touches the network.
final class FakeSimpleFINTransport: SimpleFINTransport, @unchecked Sendable {
    enum Reply {
        case http(Int, String, [String: String] = [:])
        case fail(Error)
    }

    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply] = []) { self.replies = replies }

    func enqueue(_ reply: Reply) { lock.lock(); replies.append(reply); lock.unlock() }

    var requestCount: Int { lock.lock(); defer { lock.unlock() }; return requests.count }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        requests.append(request)
        let reply = replies.isEmpty ? .http(500, "") : replies.removeFirst()
        lock.unlock()
        switch reply {
        case .fail(let error): throw error
        case .http(let status, let body, let headers):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (Data(body.utf8), response)
        }
    }
}

enum SFTest {
    static func b64(_ s: String) -> String { Data(s.utf8).base64EncodedString() }
    static let claim = "https://beta-bridge.simplefin.org/simplefin/claim/ABC123"
    static let access = "https://user1:p%40ss@beta-bridge.simplefin.org/simplefin"
    static let now = 1_765_000_000 // 2025-12-06T05:46:40Z
    static let day = SimpleFINMapping.daySeconds

    static func reason(_ body: () throws -> Any) -> String? {
        do { _ = try body(); return nil } catch BankSourceError.invalidSetupToken(let why) { return why } catch { return "\(error)" }
    }
}

final class SimpleFINSetupTests: XCTestCase {
    // ── decodeSetupToken ───────────────────────────────────────────────

    func testDecodesBase64TokenToClaimURL() throws {
        XCTAssertEqual(try SimpleFINSetup.decodeSetupToken(SFTest.b64(SFTest.claim)).absoluteString, SFTest.claim)
    }

    func testToleratesWhitespaceURLSafeAndMissingPadding() throws {
        var token = SFTest.b64(SFTest.claim)
        while token.hasSuffix("=") { token.removeLast() }
        token = token.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let i = token.index(token.startIndex, offsetBy: 10)
        let spaced = "  \(token[..<i])\n\(token[i...])  "
        XCTAssertEqual(try SimpleFINSetup.decodeSetupToken(spaced).absoluteString, SFTest.claim)
    }

    func testAcceptsTheClaimURLItself() throws {
        XCTAssertEqual(try SimpleFINSetup.decodeSetupToken(SFTest.claim).absoluteString, SFTest.claim)
    }

    func testRejectsEmptyGarbageHTTPAndNonClaimTokens() {
        XCTAssertTrue(SFTest.reason { try SimpleFINSetup.decodeSetupToken("   ") }?.contains("Paste") == true)
        XCTAssertTrue(SFTest.reason { try SimpleFINSetup.decodeSetupToken("not a token!") }?.contains("doesn't look like") == true)
        XCTAssertTrue(SFTest.reason {
            try SimpleFINSetup.decodeSetupToken(SFTest.b64("http://bridge.example.com/simplefin/claim/x"))
        }?.contains("non-HTTPS") == true)
        XCTAssertTrue(SFTest.reason {
            try SimpleFINSetup.decodeSetupToken(SFTest.b64("https://example.com/hello"))
        }?.contains("doesn't look like") == true)
    }

    func testRefusesLocalNetworkHosts() {
        let hosts = ["localhost", "127.0.0.1", "192.168.1.5", "10.0.0.2", "172.20.1.1", "[::1]",
                     // spellings the web's WHATWG parser normalises to the above
                     "127.1", "2130706433", "0x7f.0.0.1", "[::ffff:127.0.0.1]", "[0:0:0:0:0:0:0:1]",
                     "169.254.169.254", "100.64.0.1", "0.0.0.0", "printer.local", "app.localhost",
                     "[fd12:3456::1]", "[fe80::1]", "LOCALHOST."]
        for host in hosts {
            let why = SFTest.reason { try SimpleFINSetup.decodeSetupToken(SFTest.b64("https://\(host)/simplefin/claim/x")) }
            XCTAssertTrue(why?.contains("local network") == true, "\(host): \(why ?? "accepted")")
        }
        for host in ["bridge.simplefin.org", "8.8.8.8", "172.32.0.1", "cafe.example"] {
            XCTAssertFalse(SimpleFINSetup.isLocalHost(host), host)
        }
    }

    func testExplainsAnAccessURLPastedInstead() {
        let why = SFTest.reason { try SimpleFINSetup.decodeSetupToken(SFTest.b64("https://u:p@bridge.example.com/simplefin/claim/x")) }
        XCTAssertTrue(why?.contains("access URL") == true, why ?? "accepted")
    }

    func testInvalidTokenErrorCode() {
        XCTAssertThrowsError(try SimpleFINSetup.decodeSetupToken("")) { error in
            XCTAssertEqual((error as? BankSourceError)?.code, "SIMPLEFIN_BAD_TOKEN")
        }
    }

    // ── parseAccessURL ─────────────────────────────────────────────────

    func testSplitsBasicCredentialsOutOfTheURL() throws {
        let parsed = try SimpleFINSetup.parseAccessURL(SFTest.access)
        XCTAssertEqual(parsed.baseURL, "https://beta-bridge.simplefin.org/simplefin")
        XCTAssertEqual(parsed.authorization, "Basic \(SFTest.b64("user1:p@ss"))")
        XCTAssertEqual(try SimpleFINSetup.parseAccessURL(SFTest.access + "/").baseURL,
                       "https://beta-bridge.simplefin.org/simplefin")
    }

    func testRejectsAccessURLsWithoutCredentialsHTTPSOrPublicHost() {
        for bad in ["https://bridge.example.com/simplefin", "http://u:p@bridge.example.com/simplefin",
                    "https://u:p@192.168.0.2/simplefin", "not a url"] {
            XCTAssertThrowsError(try SimpleFINSetup.parseAccessURL(bad), bad) { error in
                XCTAssertEqual((error as? BankSourceError)?.code, "SIMPLEFIN_BAD_ACCESS_URL")
                XCTAssertFalse((error as? BankSourceError)?.userMessage.contains("u:p") ?? true)
            }
        }
    }

    // ── connection id ──────────────────────────────────────────────────

    func testConnectionIdIsStableAndNeverContainsCredentials() {
        let id = SimpleFINSetup.connectionId(forAccessURL: SFTest.access)
        XCTAssertEqual(id, SimpleFINSetup.connectionId(forAccessURL: " \(SFTest.access) "))
        XCTAssertNotNil(id.range(of: "^sfin_[0-9a-f]{16}$", options: .regularExpression))
        XCTAssertFalse(id.contains("user1"))
        // Same hash as node's crypto.createHash("sha256") (first 16 hex of the digest).
        XCTAssertEqual(SimpleFINSetup.connectionId(forAccessURL: "abc"), "sfin_ba7816bf8f01cfea")
    }
}
