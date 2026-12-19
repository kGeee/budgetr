import XCTest

final class SimpleFINMappingTests: XCTestCase {
    private let now = SFTest.now
    private let day = SFTest.day

    // ── syncWindow / fetchDue ──────────────────────────────────────────

    func testFirstSyncTakesTheFull90Days() {
        let w = SimpleFINMapping.syncWindow(lastFetchedAt: nil, now: now)
        XCTAssertEqual(w.end - w.start, 90 * day)
        XCTAssertEqual(w.end, now + day)
    }

    func testLaterSyncsOverlapTheLastFetchBy5Days() {
        let last = now - 2 * day
        XCTAssertEqual(SimpleFINMapping.syncWindow(lastFetchedAt: last, now: now).start, last - 5 * day)
    }

    func testNeverSpansMoreThan90Days() {
        let w = SimpleFINMapping.syncWindow(lastFetchedAt: now - 400 * day, now: now)
        XCTAssertEqual(w.end - w.start, 90 * day)
    }

    func testFutureLastFetchIsAFirstSync() {
        let a = SimpleFINMapping.syncWindow(lastFetchedAt: now + 1000, now: now)
        let b = SimpleFINMapping.syncWindow(lastFetchedAt: nil, now: now)
        XCTAssertEqual(a.start, b.start)
        XCTAssertEqual(a.end, b.end)
    }

    func testThrottlesToOneFetchAnHour() {
        let hour = SimpleFINMapping.minFetchIntervalSeconds
        XCTAssertTrue(SimpleFINMapping.fetchDue(lastFetchedAt: nil, now: now))
        XCTAssertFalse(SimpleFINMapping.fetchDue(lastFetchedAt: now - hour + 1, now: now))
        XCTAssertTrue(SimpleFINMapping.fetchDue(lastFetchedAt: now - hour, now: now))
        XCTAssertTrue(SimpleFINMapping.fetchDue(lastFetchedAt: now + 60, now: now))
    }

    // ── errors / label ─────────────────────────────────────────────────

    func testErrlistNamesTheBankAndDeduplicates() {
        let messages = SimpleFINMapping.errorMessages([
            "connections": [["conn_id": "c1", "name": "Chase", "org_id": "o1"]],
            "errlist": [
                ["code": "con.auth", "msg": "Please re-authenticate.", "conn_id": "c1"],
                ["code": "gen", "msg": "Quota warning."],
                ["code": "gen", "msg": "Quota warning."],
                ["code": "gen", "msg": "Chase is down.", "conn_id": "c1"],
                ["code": "act", "msg": "Account hidden.", "account_id": "A1"],
                ["code": "empty", "msg": "  "],
            ],
        ])
        XCTAssertEqual(messages.map(\.text), ["Chase: Please re-authenticate.", "Quota warning.", "Chase is down.", "Account hidden."])
        XCTAssertEqual(messages[0].code, "con.auth")
        XCTAssertEqual(messages[3].accountId, "sfin:A1")
    }

    func testFallsBackToV1ErrorsStrings() {
        let messages = SimpleFINMapping.errorMessages(["errors": ["Connection to Chase may need attention", " "]])
        XCTAssertEqual(messages, [BankProviderMessage(code: nil, text: "Connection to Chase may need attention")])
        XCTAssertEqual(SimpleFINMapping.errorMessages([:]), [])
    }

    func testConnectionLabelListsBanksBriefly() {
        func conn(_ n: String) -> [String: Any] { ["conn_id": n, "name": n, "org_id": n] }
        XCTAssertEqual(SimpleFINMapping.connectionLabel(["connections": [conn("Chase")], "accounts": []]), "Chase")
        XCTAssertEqual(SimpleFINMapping.connectionLabel(["connections": ["A", "B", "C", "D", "E"].map(conn), "accounts": []]),
                       "A, B +3 more")
        XCTAssertEqual(SimpleFINMapping.connectionLabel(["connections": [], "accounts": []]), "SimpleFIN")
        XCTAssertEqual(SimpleFINMapping.connectionLabel(["accounts": [["org": ["name": "Ally "]], ["org": ["name": "Ally"]]]]), "Ally")
    }

    // ── types / balances / currency ────────────────────────────────────

    func testInfersPlaidAccountTypeFromName() {
        func t(_ n: String, _ b: Double?, _ h: Bool = false) -> (type: String, subtype: String?) {
            SimpleFINMapping.inferAccountType(name: n, balance: b, hasHoldings: h)
        }
        XCTAssertEqual(t("Total Checking", 100).type, "depository")
        XCTAssertEqual(t("High Yield Savings", 100).subtype, "savings")
        XCTAssertEqual(t("Sapphire Preferred Visa", -500).type, "credit")
        XCTAssertEqual(t("Debit Card Checking", 10).type, "depository")
        XCTAssertEqual(t("Roth IRA", 1000).type, "investment")
        XCTAssertEqual(t("401(k)", 1000).subtype, "401k")
        XCTAssertEqual(t("Home Mortgage", -200_000).type, "loan")
        XCTAssertEqual(t("Home Mortgage", -200_000).subtype, "mortgage")
        XCTAssertEqual(t("Auto Loan", -1).subtype, "auto")
        XCTAssertEqual(t("HSA", 1).subtype, "hsa")
        XCTAssertEqual(t("Individual", 1).subtype, "brokerage")
        XCTAssertEqual(t("Account 1234", -50).type, "credit")
        XCTAssertNil(t("Account 1234", -50).subtype)
        XCTAssertEqual(t("Account 1234", 50).type, "depository")
        XCTAssertEqual(t("Account 1234", 50, true).type, "investment")
        XCTAssertEqual(t("Account 1234", nil).type, "depository")
    }

    func testStoresOwedMoneyAsPositive() {
        XCTAssertEqual(SimpleFINMapping.storedBalance(type: "credit", balance: -512.3), 512.3)
        XCTAssertEqual(SimpleFINMapping.storedBalance(type: "loan", balance: -1000), 1000)
        XCTAssertEqual(SimpleFINMapping.storedBalance(type: "depository", balance: 250), 250)
        let zero = SimpleFINMapping.storedBalance(type: "credit", balance: 0)!
        XCTAssertEqual(zero, 0)
        XCTAssertFalse(zero.sign == .minus, "no -0")
        XCTAssertNil(SimpleFINMapping.storedBalance(type: "credit", balance: nil))
    }

    func testCurrencyAndNumbers() {
        XCTAssertEqual(SimpleFINMapping.currencyCode("usd"), "USD")
        XCTAssertNil(SimpleFINMapping.currencyCode("https://example.com/points"))
        XCTAssertEqual(SimpleFINMapping.toNumber("-1,250.00"), -1250)
        XCTAssertEqual(SimpleFINMapping.toNumber(12.5), 12.5)
        XCTAssertNil(SimpleFINMapping.toNumber("abc"))
        XCTAssertNil(SimpleFINMapping.toNumber(""))
        XCTAssertNil(SimpleFINMapping.toNumber(nil))
        XCTAssertNil(SimpleFINMapping.toNumber(NSNull()))
        XCTAssertNil(SimpleFINMapping.toNumber(true))
    }

    // ── transactions ───────────────────────────────────────────────────

    private func map(_ t: [String: Any]) -> BankTransaction? {
        SimpleFINMapping.mapTransaction(accountId: "ACT-1", currency: "USD", t, now: Double(now))
    }

    func testFlipsSignToSpendingIsPositive() throws {
        let t = try XCTUnwrap(map(["id": "T1", "posted": now, "amount": "-12.50", "description": "COFFEE"]))
        XCTAssertEqual(t.amount, 12.5)
        XCTAssertEqual(t.id, "sfin:ACT-1:T1")
        XCTAssertEqual(t.accountId, "sfin:ACT-1")
        XCTAssertEqual(t.date, "2025-12-06")
        XCTAssertFalse(t.pending)
        XCTAssertEqual(t.isoCurrencyCode, "USD")
        XCTAssertNil(t.category)
        XCTAssertEqual(map(["id": "T2", "posted": now, "amount": "2000.00", "description": "PAYROLL"])?.amount, -2000)
        let zero = try XCTUnwrap(map(["id": "Z", "posted": now, "amount": "0.00", "description": "ZERO"]))
        XCTAssertFalse(zero.amount.sign == .minus, "no -0")
    }

    func testPostedZeroIsPendingDatedByTransactedAt() throws {
        let t = try XCTUnwrap(map(["id": "P1", "posted": 0, "transacted_at": now - day, "amount": "-5", "description": "GAS"]))
        XCTAssertTrue(t.pending)
        XCTAssertEqual(t.date, "2025-12-05")
        let noDate = try XCTUnwrap(map(["id": "P2", "posted": 0, "amount": "-5", "description": "GAS"]))
        XCTAssertEqual(noDate.date, "2025-12-06", "falls back to the fetch time")
        let flagged = try XCTUnwrap(map(["id": "P3", "posted": now - day, "pending": true, "amount": "-5", "description": "X"]))
        XCTAssertTrue(flagged.pending)
        XCTAssertEqual(flagged.date, "2025-12-05", "a posted time still dates it")
    }

    func testPayeeOnlyRowsAndNameFallback() throws {
        let t = try XCTUnwrap(map(["id": "T3", "posted": now, "amount": "-1,250.00", "description": " ", "payee": " Oak Apartments "]))
        XCTAssertEqual(t.name, "Oak Apartments")
        XCTAssertEqual(t.merchantName, "Oak Apartments")
        XCTAssertEqual(t.amount, 1250)
        let bare = try XCTUnwrap(map(["id": "T4", "posted": now, "amount": "-1"]))
        XCTAssertEqual(bare.name, "Transaction")
        XCTAssertNil(bare.merchantName)
    }

    func testSkipsTransactionsWithoutUsableAmountOrId() {
        XCTAssertNil(map(["id": "X", "posted": now, "amount": "abc", "description": "?"]))
        XCTAssertNil(map(["id": "", "posted": now, "amount": "1", "description": "?"]))
        XCTAssertNil(map(["posted": now, "amount": "1", "description": "?"]))
    }

    func testSnapshotRequiresAccountsArray() {
        XCTAssertThrowsError(try SimpleFINMapping.snapshot(from: ["nope": 1], window: (0, 1), fetchedAt: Date())) {
            XCTAssertEqual($0 as? BankSourceError, .badResponse)
        }
    }

    // ── parity fixture ─────────────────────────────────────────────────

    func testFixtureMatchesWebMapping() throws {
        let raw = try JSONSerialization.jsonObject(with: Fixtures.data("simplefin-accounts.json"))
        let expected = try Fixtures.json("simplefin-expected.json")
        let fixtureNow = try XCTUnwrap(expected["now"] as? Int)
        let windowJSON = try XCTUnwrap(expected["firstSyncWindow"] as? [String: Int])

        let window = SimpleFINMapping.syncWindow(lastFetchedAt: nil, now: fixtureNow)
        XCTAssertEqual(window.start, windowJSON["start"])
        XCTAssertEqual(window.end, windowJSON["end"])

        let fetchedAt = Date(timeIntervalSince1970: TimeInterval(fixtureNow))
        let snap = try SimpleFINMapping.snapshot(from: raw, window: window, fetchedAt: fetchedAt)
        XCTAssertEqual(snap.provider, .simplefin)
        XCTAssertEqual(snap.fetchedAt, fetchedAt)
        XCTAssertEqual(snap.windowStart, Date(timeIntervalSince1970: TimeInterval(window.start)))
        XCTAssertEqual(snap.windowEnd, Date(timeIntervalSince1970: TimeInterval(window.end)))
        XCTAssertEqual(snap.institutionName, expected["institution"] as? String)
        XCTAssertEqual(snap.messages.map(\.text), expected["warnings"] as? [String])
        XCTAssertEqual(snap.messages.first?.code, "con.auth")

        let expAccounts = try XCTUnwrap(expected["accounts"] as? [[String: Any]])
        XCTAssertEqual(snap.accounts.map(\.id), expAccounts.map { $0["id"] as! String })

        for (account, exp) in zip(snap.accounts, expAccounts) {
            let ctx = account.id
            XCTAssertEqual(account.name, exp["name"] as? String, ctx)
            XCTAssertEqual(account.type, exp["type"] as? String, ctx)
            XCTAssertEqual(account.subtype, exp["subtype"] as? String, ctx)
            XCTAssertEqual(account.currentBalance, exp["currentBalance"] as? Double, ctx)
            XCTAssertEqual(account.availableBalance, exp["availableBalance"] as? Double, ctx)
            XCTAssertEqual(account.isoCurrencyCode, exp["isoCurrencyCode"] as? String, ctx)

            // The ledger writes the signed snapshot from type + stored balance.
            let snapJSON = try XCTUnwrap(exp["snapshot"] as? [String: Any])
            let liability = account.type == "credit" || account.type == "loan"
            let signed = account.currentBalance.map { liability ? -$0 : $0 }
            XCTAssertEqual(signed, snapJSON["balance"] as? Double, ctx)
            XCTAssertEqual(SimpleFINMapping.epochToDate(snap.fetchedAt.timeIntervalSince1970), snapJSON["date"] as? String)

            let expTx = try XCTUnwrap(exp["transactions"] as? [[String: Any]])
            XCTAssertEqual(account.transactions.count, expTx.count, ctx)
            for (tx, e) in zip(account.transactions, expTx) {
                XCTAssertEqual(tx.id, e["id"] as? String)
                XCTAssertEqual(tx.accountId, e["accountId"] as? String, tx.id)
                XCTAssertEqual(tx.amount, e["amount"] as? Double, tx.id)
                XCTAssertEqual(tx.isoCurrencyCode, e["isoCurrencyCode"] as? String, tx.id)
                XCTAssertEqual(tx.date, e["date"] as? String, tx.id)
                XCTAssertEqual(tx.name, e["name"] as? String, tx.id)
                XCTAssertEqual(tx.merchantName, e["merchantName"] as? String, tx.id)
                XCTAssertEqual(tx.pending, e["pending"] as? Bool, tx.id)
            }
        }

        // Beyond the web fixture: institution per account, balance date, holdings.
        let chk = try XCTUnwrap(snap.accounts.first { $0.id == "sfin:ACT-CHK" })
        XCTAssertEqual(chk.institutionName, "Chase")
        XCTAssertEqual(chk.balanceDate, Date(timeIntervalSince1970: 1_765_000_000))
        XCTAssertEqual(chk.holdings, [])
        let brk = try XCTUnwrap(snap.accounts.first { $0.id == "sfin:ACT-BRK" })
        XCTAssertEqual(brk.institutionName, "Fidelity")
        XCTAssertEqual(brk.holdings.count, 1)
        let vti = try XCTUnwrap(brk.holdings.first)
        XCTAssertEqual(vti.id, "sfin:ACT-BRK:sfin:sym:VTI")
        XCTAssertEqual(vti.securityId, "sfin:sym:VTI")
        XCTAssertEqual(vti.symbol, "VTI")
        XCTAssertEqual(vti.quantity, 120)
        XCTAssertEqual(vti.costBasis, 28000)
        XCTAssertEqual(vti.value, 35100)
        XCTAssertEqual(vti.price ?? 0, 292.5, accuracy: 0.0001)
        XCTAssertEqual(vti.isoCurrencyCode, "USD")
    }
}
