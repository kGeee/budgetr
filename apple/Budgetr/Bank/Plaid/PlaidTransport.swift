import Foundation

/// The one network primitive Plaid needs: POST a JSON request, get the body and
/// the HTTP response. Injectable so tests never touch the network.
///
/// Implementations must verify TLS normally and must never log the request:
/// its body carries the user's client id, secret and access tokens.
protocol PlaidTransport: Sendable {
    /// - Throws: anything for a failure before an HTTP response arrived. The
    ///   client maps it to `.transport` without its text.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Production transport over an ephemeral `URLSession` (no cookies, cache or
/// credential storage) that refuses redirects, so a request body carrying the
/// keys is only ever delivered to the Plaid host it was addressed to.
final class URLSessionPlaidTransport: NSObject, PlaidTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private let session: URLSession

    override init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
        super.init()
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
