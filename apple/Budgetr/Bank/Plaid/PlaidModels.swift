import Foundation

// The slices of Plaid's responses budgetr reads (plaid.com/docs/api). Decoded
// with `.convertFromSnakeCase`; every field optional unless Plaid guarantees it,
// so an added or missing field never fails a sync.

enum PlaidAPI {
    struct ErrorBody: Decodable {
        let errorType: String?
        let errorCode: String?
        let errorMessage: String?
        let displayMessage: String?
    }

    // /link/token/create
    struct LinkTokenCreateResponse: Decodable {
        let linkToken: String
        let expiration: String?
        let hostedLinkUrl: String?
    }

    // /link/token/get
    struct LinkTokenGetResponse: Decodable {
        let linkToken: String?
        let linkSessions: [LinkSession]?
    }

    struct LinkSession: Decodable {
        let linkSessionId: String?
        let finishedAt: String?
        let results: LinkSessionResults?
        let onSuccess: LinkOnSuccess?
        let exit: LinkExit?
    }

    struct LinkSessionResults: Decodable {
        let itemAddResults: [ItemAddResult]?
    }

    struct ItemAddResult: Decodable {
        let publicToken: String?
        let institution: Institution?
    }

    struct LinkOnSuccess: Decodable {
        let publicToken: String?
        let metadata: LinkOnSuccessMetadata?
    }

    struct LinkOnSuccessMetadata: Decodable {
        let institution: Institution?
    }

    struct LinkExit: Decodable {
        let error: ErrorBody?
    }

    struct Institution: Decodable {
        let name: String?
        let institutionId: String?
    }

    // /item/public_token/exchange
    struct ExchangeResponse: Decodable {
        let accessToken: String
        let itemId: String
    }

    // /accounts/get
    struct AccountsResponse: Decodable {
        let accounts: [Account]
        let item: Item?
    }

    struct Item: Decodable {
        let itemId: String?
        let institutionId: String?
        let institutionName: String?
    }

    struct Account: Decodable {
        let accountId: String
        let name: String?
        let officialName: String?
        let mask: String?
        let type: String?
        let subtype: String?
        let balances: Balances?
    }

    struct Balances: Decodable {
        let available: Double?
        let current: Double?
        let limit: Double?
        let isoCurrencyCode: String?
        let unofficialCurrencyCode: String?
        let lastUpdatedDatetime: String?
    }

    // /transactions/sync
    struct TransactionsSyncResponse: Decodable {
        let added: [Transaction]
        let modified: [Transaction]
        let removed: [RemovedTransaction]
        let nextCursor: String
        let hasMore: Bool
        let transactionsUpdateStatus: String?
    }

    struct RemovedTransaction: Decodable {
        let transactionId: String
        let accountId: String?
    }

    struct Transaction: Decodable {
        let transactionId: String
        let accountId: String
        let amount: Double
        let isoCurrencyCode: String?
        let unofficialCurrencyCode: String?
        let date: String
        let authorizedDate: String?
        let name: String?
        let merchantName: String?
        let pending: Bool?
        let pendingTransactionId: String?
        let paymentChannel: String?
        let personalFinanceCategory: PersonalFinanceCategory?
    }

    struct PersonalFinanceCategory: Decodable {
        let primary: String?
        let detailed: String?
    }

    // /investments/holdings/get
    struct HoldingsResponse: Decodable {
        let holdings: [Holding]
        let securities: [Security]
    }

    struct Holding: Decodable {
        let accountId: String
        let securityId: String
        let quantity: Double?
        let costBasis: Double?
        let institutionPrice: Double?
        let institutionValue: Double?
        let isoCurrencyCode: String?
        let unofficialCurrencyCode: String?
    }

    struct Security: Decodable {
        let securityId: String
        let name: String?
        let tickerSymbol: String?
        let type: String?
        let closePrice: Double?
        let isoCurrencyCode: String?
    }

    // /item/remove
    struct Empty: Decodable {}
}
