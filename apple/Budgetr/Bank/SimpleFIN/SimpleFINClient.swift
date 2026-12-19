import Foundation

/// The two SimpleFIN HTTP calls — claim and /accounts — with the web's status
/// mapping (web/lib/integrations/simplefin.ts claimAccessUrl, fetchAccountSet).
/// Error messages are fixed sentences: never the URL, never the credentials.
struct SimpleFINClient: Sendable {
    let transport: SimpleFINTransport

    init(transport: SimpleFINTransport) {
        self.transport = transport
    }

    /// Exchange a Setup Token for its Access URL (POST, empty body, single use).
    /// Nothing is sent for a malformed token.
    /// - Throws: `.invalidSetupToken`, `.setupTokenAlreadyUsed` (403),
    ///   `.provider("SIMPLEFIN_CLAIM_FAILED", …)` (other non-2xx),
    ///   `.provider("SIMPLEFIN_BAD_ACCESS_URL", …)`, `.transport`.
    func claimAccessURL(setupToken: String) async throws -> String {
        let claimURL = try SimpleFINSetup.decodeSetupToken(setupToken)
        var request = URLRequest(url: claimURL, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.httpBody = Data()
        request.setValue("0", forHTTPHeaderField: "Content-Length")

        let (data, response) = try await send(request)
        if response.statusCode == 403 { throw BankSourceError.setupTokenAlreadyUsed }
        guard (200..<300).contains(response.statusCode) else {
            throw BankSourceError.provider(
                code: "SIMPLEFIN_CLAIM_FAILED",
                message: "SimpleFIN couldn't accept this setup token (HTTP \(response.statusCode)).")
        }
        let accessURL = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try SimpleFINSetup.parseAccessURL(accessURL) // throws if unusable
        return accessURL
    }

    /// GET {base}/accounts?version=2&start-date&end-date&pending=1 with Basic auth.
    /// - Parameter onResponse: called once an HTTP response (any status) arrives,
    ///   before it is interpreted — the source stamps its throttle there.
    /// - Returns: the decoded JSON body (validated to carry an `accounts` array).
    /// - Throws: `.authRevoked` (403), `.paymentRequired` (402), `.rateLimited`
    ///   (429), `.provider("SIMPLEFIN_HTTP_<status>", …)`, `.badResponse`,
    ///   `.transport`, `.provider("SIMPLEFIN_BAD_ACCESS_URL", …)`.
    func fetchAccountSet(
        accessURL: String,
        window: (start: Int, end: Int),
        now: Date,
        onResponse: () -> Void = {}
    ) async throws -> Any {
        let access = try SimpleFINSetup.parseAccessURL(accessURL)
        let query = "version=2&start-date=\(window.start)&end-date=\(window.end)&pending=1"
        guard let url = URL(string: "\(access.baseURL)/accounts?\(query)") else {
            throw BankSourceError.provider(
                code: "SIMPLEFIN_BAD_ACCESS_URL", message: "The saved SimpleFIN access address is unreadable.")
        }
        var request = URLRequest(url: url, timeoutInterval: 120)
        request.httpMethod = "GET"
        request.setValue(access.authorization, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await send(request)
        onResponse()
        switch response.statusCode {
        case 403: throw BankSourceError.authRevoked
        case 402: throw BankSourceError.paymentRequired
        case 429: throw BankSourceError.rateLimited(retryAfter: Self.retryAfter(response, now: now))
        case 200..<300: break
        default:
            throw BankSourceError.provider(
                code: "SIMPLEFIN_HTTP_\(response.statusCode)",
                message: "SimpleFIN returned an error (HTTP \(response.statusCode)).")
        }
        guard let body = try? JSONSerialization.jsonObject(with: data),
              let set = body as? [String: Any], set["accounts"] is [Any]
        else { throw BankSourceError.badResponse }
        return set
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            return try await transport.send(request)
        } catch let error as BankSourceError {
            throw error
        } catch let error as URLError {
            // The code only: URLError's userInfo carries the failing URL.
            throw BankSourceError.transport("network error \(error.code.rawValue)")
        } catch {
            throw BankSourceError.transport("network error")
        }
    }

    /// A 429's Retry-After (seconds or HTTP date), if any.
    static func retryAfter(_ response: HTTPURLResponse, now: Date) -> Date? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
              !raw.isEmpty else { return nil }
        if let seconds = Double(raw) { return now.addingTimeInterval(seconds) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return f.date(from: raw)
    }
}
