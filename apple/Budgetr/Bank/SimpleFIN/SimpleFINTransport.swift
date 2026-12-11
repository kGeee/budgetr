import Foundation

/// The one network call SimpleFIN needs: send a request, get the body and the
/// HTTP response. Injectable so tests never touch the network.
///
/// Implementations must verify TLS normally and must never log the request:
/// its URL / Authorization header carry the SimpleFIN credentials.
protocol SimpleFINTransport: Sendable {
    /// - Throws: anything for a failure before an HTTP response arrived
    ///   (DNS, TLS, timeout, offline). The client maps it to `.transport`.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Production transport over an ephemeral `URLSession`: default TLS trust, no
/// cookie / credential / response caching (nothing about the bank connection is
/// written to disk by the URL loading system), and redirects refused so the
/// Basic credentials can never be replayed to another host.
final class URLSessionSimpleFINTransport: NSObject, SimpleFINTransport, URLSessionTaskDelegate, @unchecked Sendable {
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

    // A redirect is answered with the 3xx itself, which the client reports as an
    // HTTP failure: SimpleFIN servers don't redirect, and following one would
    // carry the Authorization header somewhere we didn't choose.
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
