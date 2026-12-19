import CryptoKit
import Foundation

// Setup Token → claim URL → Access URL. Port of the first half of
// web/lib/integrations/simplefin.ts (decodeSetupToken, isLocalHost,
// parseAccessUrl, simplefinItemId). Pure: no network, no storage.

enum SimpleFINSetup {
    static let notAToken = "That doesn't look like a SimpleFIN setup token. Copy the whole code and try again."

    /// Decode a SimpleFIN Setup Token to its claim URL. Accepts standard or
    /// URL-safe base64, with or without padding, tolerates whitespace from a
    /// sloppy paste, and accepts the claim URL itself.
    /// - Throws: `BankSourceError.invalidSetupToken` with a display-ready reason.
    static func decodeSetupToken(_ token: String) throws -> URL {
        let cleaned = token.filter { !$0.isWhitespace }
        if cleaned.isEmpty { throw BankSourceError.invalidSetupToken("Paste your SimpleFIN setup token first.") }

        let text: String
        if cleaned.lowercased().hasPrefix("https://") {
            text = cleaned
        } else {
            guard matches(cleaned, #"^[A-Za-z0-9+/_-]+={0,2}$"#) else {
                throw BankSourceError.invalidSetupToken(notAToken)
            }
            var b64 = cleaned.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            b64 = b64.replacingOccurrences(of: "=", with: "")
            while b64.count % 4 != 0 { b64 += "=" }
            guard let data = Data(base64Encoded: b64) else { throw BankSourceError.invalidSetupToken(notAToken) }
            text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        guard let comps = URLComponents(string: text), let scheme = comps.scheme else {
            throw BankSourceError.invalidSetupToken(notAToken)
        }
        guard scheme.lowercased() == "https" else {
            throw BankSourceError.invalidSetupToken(
                "This setup token points at an insecure (non-HTTPS) address, so budgetr won't use it.")
        }
        guard let host = comps.host, !host.isEmpty else { throw BankSourceError.invalidSetupToken(notAToken) }
        if !(comps.user ?? "").isEmpty || !(comps.password ?? "").isEmpty {
            throw BankSourceError.invalidSetupToken(
                "That looks like a SimpleFIN access URL, not a setup token. Create a new setup token in SimpleFIN and paste that.")
        }
        if isLocalHost(host) {
            throw BankSourceError.invalidSetupToken(
                "This setup token points at a local network address, so budgetr won't use it.")
        }
        guard comps.percentEncodedPath.contains("/claim/"), let url = comps.url else {
            throw BankSourceError.invalidSetupToken(notAToken)
        }
        return url
    }

    /// A validated Access URL split into the request base and the Basic header.
    struct AccessURL: Equatable, Sendable {
        /// https://host/path with the credentials removed and no trailing slash.
        let baseURL: String
        /// "Basic <base64(user:pass)>".
        let authorization: String
    }

    /// Validate a stored/returned Access URL: https, Basic credentials, not local.
    /// The thrown message never contains the URL.
    static func parseAccessURL(_ accessURL: String) throws -> AccessURL {
        let unreadable = BankSourceError.provider(
            code: "SIMPLEFIN_BAD_ACCESS_URL", message: "The saved SimpleFIN access address is unreadable.")
        let unusable = BankSourceError.provider(
            code: "SIMPLEFIN_BAD_ACCESS_URL",
            message: "The SimpleFIN server returned an access address budgetr can't use.")

        guard var comps = URLComponents(string: accessURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              comps.scheme != nil, let host = comps.host, !host.isEmpty
        else { throw unreadable }
        guard comps.scheme?.lowercased() == "https", let user = comps.user, !user.isEmpty, !isLocalHost(host) else {
            throw unusable
        }
        let pass = comps.password ?? ""
        comps.user = nil
        comps.password = nil
        guard var base = comps.string else { throw unreadable }
        while base.hasSuffix("/") { base.removeLast() }
        let authorization = "Basic " + Data("\(user):\(pass)".utf8).base64EncodedString()
        return AccessURL(baseURL: base, authorization: authorization)
    }

    /// Stable local id for the connection an Access URL represents: "sfin_" +
    /// first 16 hex of SHA-256 of the trimmed URL. One-way, so the id never
    /// reveals the credentials.
    static func connectionId(forAccessURL accessURL: String) -> String {
        let digest = SHA256.hash(data: Data(accessURL.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "sfin_" + hex.prefix(16)
    }

    // ── Local-network guard ────────────────────────────────────────────────

    /// True for hosts a token must never point the app at. The web's rules,
    /// plus the numeric IPv4 spellings WHATWG URL parsing normalises on the web
    /// side ("127.1", "0x7f.0.0.1", "2130706433") and IPv4-mapped / long-form
    /// IPv6 loopback, which URLComponents leaves as written.
    static func isLocalHost(_ hostname: String) -> Bool {
        var h = hostname.lowercased()
        if h.hasPrefix("[") { h.removeFirst() }
        if h.hasSuffix("]") { h.removeLast() }
        if h.hasSuffix(".") { h.removeLast() }
        if h == "localhost" || h.hasSuffix(".localhost") || h.hasSuffix(".local") { return true }
        if h == "::1" || h == "0.0.0.0" { return true }
        if matches(h, #"^(fc|fd)[0-9a-f]{2}:"#) || h.hasPrefix("fe80:") { return true }

        if matches(h, #"^[0-9a-fx.]+$"#), h.first?.isNumber == true, let v4 = ipv4Octets(h) {
            return isPrivateV4(v4)
        }
        if h.contains(":") {
            var addr = in6_addr()
            if inet_pton(AF_INET6, h, &addr) == 1 {
                let b = withUnsafeBytes(of: addr) { Array($0) }
                if b.allSatisfy({ $0 == 0 }) { return true }                              // ::
                if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }         // ::1 long form
                if b[0] == 0xfc || b[0] == 0xfd { return true }                           // fc00::/7
                if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return true }                  // fe80::/10
                if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff {  // ::ffff:a.b.c.d
                    return isPrivateV4([b[12], b[13], b[14], b[15]])
                }
            }
        }
        return false
    }

    private static func ipv4Octets(_ h: String) -> [UInt8]? {
        var addr = in_addr()
        guard inet_aton(h, &addr) == 1 else { return nil }
        let v = UInt32(bigEndian: addr.s_addr)
        return [UInt8(v >> 24), UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff)]
    }

    private static func isPrivateV4(_ o: [UInt8]) -> Bool {
        let a = o[0], b = o[1]
        if a == 10 || a == 127 || a == 0 { return true }
        if a == 169 && b == 254 { return true }
        if a == 172 && b >= 16 && b <= 31 { return true }
        if a == 192 && b == 168 { return true }
        if a == 100 && b >= 64 && b <= 127 { return true }
        return false
    }

    static func matches(_ s: String, _ pattern: String) -> Bool {
        s.range(of: pattern, options: .regularExpression) != nil
    }
}
