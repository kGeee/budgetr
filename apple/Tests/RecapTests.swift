import XCTest

/// The recap rides in the Summary as an optional field, so the two things to
/// pin are that the Mac's shape decodes and that its absence changes nothing.
final class RecapTests: XCTestCase {
    private func summary(_ extra: String) -> Data {
        Data(#"""
        {"v":2,"asOf":1796600000,"appliedOpIds":[],
         "netWorth":{"cents":100,"spark":[]},
         "accounts":[],"budgets":[],"recent":[],"positions":[],"alerts":[]\#(extra)}
        """#.utf8)
    }

    func testDecodesARecapAsTheMacWritesIt() throws {
        let s = try SummaryContract.decode(summary(#"""
        ,"recaps":[{
          "key":"2026-Q4","label":"Q4 2026","kind":"quarter",
          "from":1790812800,"to":1796515200,"days":67,"inProgress":true,
          "spentCents":984237,"earnedCents":1421040,"txCount":301,"accountsCount":13,"savingsBp":3074,
          "months":[{"m":"2026-10","spentCents":410010,"earnedCents":600000}],
          "biggestDay":{"d":1793577600,"cents":245000},
          "categories":[{"name":"Rent & Utilities","cents":500000}],
          "merchants":[{"name":"Whole Foods","cents":91244,"count":21}],
          "change":{"prevLabel":"Q3","prevCents":1100000,"deltaCents":-115763,
                    "movers":[{"name":"Travel","cents":-184000}]},
          "portfolio":{"bp":504,"spyBp":1291,"best":{"symbol":"NVDA","bp":3120},
                       "dividendsCents":8812,"optionsClosed":38,"optionsWins":24,"buys":12,"sells":5,
                       "series":[{"d":1790812800,"bp":0,"spyBp":0},{"d":1796515200,"bp":504}]},
          "netWorth":{"startCents":17000040,"endCents":18372190,
                      "spark":[{"d":1790812800,"cents":17000040},{"d":1796515200,"cents":18372190}],
                      "milestone":{"d":1793491200,"cents":17500000}},
          "persona":{"title":"Desk Trader","line":"38 option positions opened and closed."}
        }]
        """#))

        let r = try XCTUnwrap(s.recaps?.first)
        XCTAssertEqual(r.id, "2026-Q4")
        XCTAssertEqual(r.spentCents, 984_237)
        XCTAssertEqual(r.savingsBp, 3074)
        XCTAssertEqual(r.merchants.first?.count, 21)
        XCTAssertNil(r.categories.first?.count)
        XCTAssertEqual(r.change?.movers.first?.cents, -184_000)
        XCTAssertEqual(r.portfolio?.best?.symbol, "NVDA")
        XCTAssertNil(r.portfolio?.worst)
        XCTAssertNil(r.portfolio?.series.last?.spyBp)
        XCTAssertEqual(r.netWorth?.milestone?.cents, 17_500_000)
    }

    func testSectionsTheMacLeftOutAreNil() throws {
        let s = try SummaryContract.decode(summary(#"""
        ,"recaps":[{
          "key":"2026","label":"2026","kind":"year","from":1,"to":2,"days":1,"inProgress":false,
          "spentCents":1,"earnedCents":0,"txCount":1,"accountsCount":1,
          "months":[],"categories":[],"merchants":[],
          "persona":{"title":"Even Keel","line":"Nothing stood out."}
        }]
        """#))
        let r = try XCTUnwrap(s.recaps?.first)
        XCTAssertNil(r.savingsBp)
        XCTAssertNil(r.change)
        XCTAssertNil(r.portfolio)
        XCTAssertNil(r.netWorth)
    }

    func testAMacFromBeforeRecapsStillDecodes() throws {
        XCTAssertNil(try SummaryContract.decode(summary("")).recaps)
    }
}
