import Foundation
import XCTest

/// A Plaid transport that answers by path from per-path queues and records
/// every request (with its decoded JSON body).
final class FakePlaidTransport: PlaidTransport, @unchecked Sendable {
    enum Reply {
        case http(Int, String, [String: String] = [:])
        case fail(Error)
    }

    private let lock = NSLock()
    private var queues: [String: [Reply]] = [:]
    private(set) var requests: [URLRequest] = []

    init(_ routes: [String: [Reply]] = [:]) { queues = routes }

    func enqueue(_ path: String, _ reply: Reply) {
        lock.lock(); queues[path, default: []].append(reply); lock.unlock()
    }

    func enqueue(_ path: String, json: String) { enqueue(path, .http(200, json)) }

    var paths: [String] { lock.lock(); defer { lock.unlock() }; return requests.map { $0.url!.path } }

    func bodies(_ path: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.url!.path == path }.map {
            (try? JSONSerialization.jsonObject(with: $0.httpBody ?? Data()) as? [String: Any]) ?? [:]
        }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        requests.append(request)
        let path = request.url!.path
        var queue = queues[path] ?? []
        let reply = queue.isEmpty ? Reply.http(500, "") : queue.removeFirst()
        queues[path] = queue
        lock.unlock()
        switch reply {
        case .fail(let error): throw error
        case .http(let status, let body, let headers):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            return (Data(body.utf8), response)
        }
    }
}

/// Shapes taken from plaid.com/docs/api samples (ids, field names, values).
enum PlaidSamples {
    static let clientId = "5f1b3c9d0a1b2c0012345678"
    static let secret = "sk_test_9a8b7c6d5e4f3a2b1c0d9e8f7a6b5c"
    static let accessToken = "access-sandbox-de3ce8ef-33f8-452c-a685-8671031fc0f6"
    static let publicToken = "public-sandbox-b0e2c4ee-a763-4df5-bfe9-46a46bce993d"
    static let itemId = "M5eVJqLnv3tbzdngLDp9FL5OlDNxlNhlE55op"
    static let linkToken = "link-sandbox-af1a0311-da53-4636-b754-dd15cc058176"

    static let checking = "BxBXxLj1m4HMXBm9WZZmCWVbPjX16EHwv99vp"
    static let card = "dVzbVMLjrxTnLjX4G66XUp5GLklm4oiZy88yK"
    static let brokerage = "JqMLm4rJwpF6gMPJwBqdh9ZjjPvvpDcb7kDK1"

    static let now = 1_765_000_000 // 2025-12-06T05:46:40Z

    static func keys(_ env: PlaidEnvironment = .sandbox, redirect: String? = nil) -> PlaidKeys {
        PlaidKeys(clientId: clientId, secret: secret, environment: env, oauthRedirectURI: redirect)
    }

    static let credential = PlaidItemCredential(accessToken: accessToken, itemId: itemId, environment: .sandbox)

    static let accounts = """
    {
      "accounts": [
        {"account_id": "\(checking)", "balances": {"available": 100, "current": 110, "iso_currency_code": "USD", "limit": null, "unofficial_currency_code": null},
         "mask": "0000", "name": "Plaid Checking", "official_name": "Plaid Gold Standard 0% Interest Checking", "subtype": "checking", "type": "depository"},
        {"account_id": "\(card)", "balances": {"available": null, "current": 410, "iso_currency_code": "USD", "limit": 2000, "unofficial_currency_code": null},
         "mask": "3333", "name": "Plaid Credit Card", "official_name": "Plaid Diamond 12.5% APR Interest Credit Card", "subtype": "credit card", "type": "credit"}
      ],
      "item": {"item_id": "\(itemId)", "institution_id": "ins_109508", "institution_name": "First Platypus Bank"},
      "request_id": "bkVE1BHWMAZ9Rnr"
    }
    """

    static let accountsWithBrokerage = """
    {
      "accounts": [
        {"account_id": "\(checking)", "balances": {"available": 100, "current": 110, "iso_currency_code": "USD"}, "name": "Plaid Checking", "subtype": "checking", "type": "depository"},
        {"account_id": "\(brokerage)", "balances": {"available": null, "current": 23631.9805, "iso_currency_code": "USD"}, "name": "Plaid IRA", "subtype": "ira", "type": "investment"}
      ],
      "item": {"item_id": "\(itemId)", "institution_name": "First Platypus Bank"},
      "request_id": "x"
    }
    """

    static func txn(_ id: String, account: String = checking, amount: Double, date: String, name: String,
                    merchant: String? = nil, pending: Bool = false, category: String? = "FOOD_AND_DRINK",
                    detailed: String? = "FOOD_AND_DRINK_RESTAURANT") -> String {
        let m = merchant.map { "\"\($0)\"" } ?? "null"
        let pfc = category.map { "{\"primary\": \"\($0)\", \"detailed\": \"\(detailed ?? "")\", \"confidence_level\": \"VERY_HIGH\"}" } ?? "null"
        return """
        {"account_id": "\(account)", "amount": \(amount), "iso_currency_code": "USD", "unofficial_currency_code": null,
         "date": "\(date)", "authorized_date": "\(date)", "datetime": null, "name": "\(name)", "merchant_name": \(m),
         "pending": \(pending), "pending_transaction_id": null, "transaction_id": "\(id)", "payment_channel": "in store",
         "personal_finance_category": \(pfc)}
        """
    }

    static func sync(added: [String] = [], modified: [String] = [], removed: [String] = [],
                     next: String, hasMore: Bool = false, status: String = "HISTORICAL_UPDATE_COMPLETE") -> String {
        let r = removed.map { "{\"transaction_id\": \"\($0)\", \"account_id\": \"\(checking)\"}" }
        return """
        {"added": [\(added.joined(separator: ","))], "modified": [\(modified.joined(separator: ","))],
         "removed": [\(r.joined(separator: ","))], "next_cursor": "\(next)", "has_more": \(hasMore),
         "transactions_update_status": "\(status)", "request_id": "Wvhy9PZHQLV8njG"}
        """
    }

    static let holdings = """
    {
      "accounts": [],
      "holdings": [
        {"account_id": "\(brokerage)", "cost_basis": 100, "institution_price": 0.011, "institution_price_as_of": "2021-04-13",
         "institution_value": 110, "iso_currency_code": "USD", "quantity": 10000, "security_id": "8E4L9XLl6MudjEpwPAAgivmdZRdBPJuvMPlPb",
         "unofficial_currency_code": null},
        {"account_id": "\(brokerage)", "cost_basis": 1, "institution_price": 27, "institution_value": 636.309, "iso_currency_code": "USD",
         "quantity": 23.567, "security_id": "JDdP7XPMklt5vwPmDN45t3KAoWAPmjtpaW7DP"}
      ],
      "securities": [
        {"security_id": "8E4L9XLl6MudjEpwPAAgivmdZRdBPJuvMPlPb", "name": "Nflx Feb 01'18 $355 Call", "ticker_symbol": "NFLX180201C00355000",
         "type": "derivative", "close_price": 0.011, "iso_currency_code": "USD", "is_cash_equivalent": false},
        {"security_id": "JDdP7XPMklt5vwPmDN45t3KAoWAPmjtpaW7DP", "name": "Matthews Pacific Tiger Fund Insti Class", "ticker_symbol": "MIPTX",
         "type": "mutual fund", "close_price": 27, "iso_currency_code": "USD", "is_cash_equivalent": false}
      ],
      "item": {"item_id": "\(itemId)"},
      "request_id": "l68wb8zpS0hqmsJ"
    }
    """

    static func error(type: String, code: String, message: String, display: String? = nil) -> String {
        let d = display.map { "\"\($0)\"" } ?? "null"
        return """
        {"error_type": "\(type)", "error_code": "\(code)", "error_message": "\(message)", "display_message": \(d), "request_id": "HNTDNrA8F1shFEW"}
        """
    }
}
