import XCTest

/// Gamma rides in the Summary as an optional field, like the recap: pin that
/// the Mac's shape decodes, that its absence changes nothing, and the handful
/// of formatting rules the screen leans on.
final class GammaTests: XCTestCase {
    private func summary(_ extra: String) -> Data {
        Data(#"""
        {"v":2,"asOf":1796600000,"appliedOpIds":[],
         "netWorth":{"cents":100,"spark":[]},
         "accounts":[],"budgets":[],"recent":[],"positions":[],"alerts":[]\#(extra)}
        """#.utf8)
    }

    private let wire = #"""
    ,"gamma":[{
      "ticker":"SPX","asOf":1796999700,"expiries":["2026-12-11"],
      "spot":685037,"call":4210000000,"put":-3120000000,"net":1090000000,
      "callWall":690000,"putWall":680000,
      "rows":[{"strike":684500,"call":30000000,"put":-410000000,"net":-380000000},
              {"strike":685000,"call":52000000,"put":-655000000,"net":-603000000},
              {"strike":685500,"call":912000000,"put":-88000000,"net":824000000}],
      "session":[{"t":1796999400,"net":-250000000,"spot":684900},
                 {"t":1796999700,"net":1090000000,"spot":685037}]
    }]
    """#

    func testDecodesGammaAsTheMacWritesIt() throws {
        let s = try SummaryContract.decode(summary(wire))
        let g = try XCTUnwrap(s.gamma?.first)
        XCTAssertEqual(g.id, "SPX")
        XCTAssertEqual(g.spot, 685_037)
        XCTAssertEqual(g.callWall, 690_000)
        XCTAssertNil(g.flip, "a level the Mac found none of is simply absent")
        XCTAssertEqual(g.rows.map(\.strike), [684_500, 685_000, 685_500])
        XCTAssertEqual(g.session.last?.net, 1_090_000_000)
        XCTAssertEqual(g.peak, 912_000_000)
    }

    func testASummaryWithoutGammaStillDecodes() throws {
        XCTAssertNil(try SummaryContract.decode(summary("")).gamma)
    }

    func testCompactFiguresKeepThreeSignificantDigits() {
        XCTAssertEqual(Summary.Gamma.compact(1_240_000_000), "$1.24B")
        XCTAssertEqual(Summary.Gamma.compact(-12_400_000_000), "$12.4B")
        XCTAssertEqual(Summary.Gamma.compact(340_000_000), "$340M")
        XCTAssertEqual(Summary.Gamma.compact(52_000_000), "$52.0M")
        XCTAssertEqual(Summary.Gamma.compact(8_500), "$8.50K")
        XCTAssertEqual(Summary.Gamma.compact(0), "$0")
        XCTAssertEqual(Summary.Gamma.signed(-380_000_000), "−$380M")
        XCTAssertEqual(Summary.Gamma.signed(824_000_000), "+$824M")
    }

    func testLadderFiguresAreShort() {
        XCTAssertEqual(Summary.Gamma.short(238_000_000), "$238M")
        XCTAssertEqual(Summary.Gamma.short(-7_400_000), "$7M")
        XCTAssertEqual(Summary.Gamma.short(1_100_000_000), "$1.1B")
        XCTAssertEqual(Summary.Gamma.short(-1_740_000_000), "$1.74B")
        XCTAssertEqual(Summary.Gamma.short(2_000_000_000), "$2B")
        XCTAssertEqual(Summary.Gamma.short(52_400), "$52K")
    }

    func testPricesDropCentsOnlyOnWholeStrikes() {
        XCTAssertEqual(Summary.Gamma.price(685_037), "6,850.37")
        XCTAssertEqual(Summary.Gamma.price(690_000), "6,900")
        XCTAssertEqual(Summary.Gamma.price(58_450), "584.50")
    }

    func testDistanceAndStaleness() throws {
        let g = try XCTUnwrap(try SummaryContract.decode(summary(wire)).gamma?.first)
        XCTAssertEqual(g.distance(to: 690_000), "0.72% above")
        XCTAssertEqual(g.distance(to: 680_000), "0.74% below")
        XCTAssertEqual(g.distance(to: g.spot), "at spot")
        XCTAssertFalse(g.isStale(now: g.asOf + 19 * 60))
        XCTAssertTrue(g.isStale(now: g.asOf + 21 * 60))
    }
}
