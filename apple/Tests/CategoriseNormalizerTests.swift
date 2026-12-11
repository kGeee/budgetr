import XCTest

final class CategoriseNormalizerTests: XCTestCase {

    private func key(_ name: String, _ merchant: String? = nil) -> String? {
        PayeeNormalizer.key(name: name, merchantName: merchant)
    }

    func testSquareDescriptorAndPlainNameShareATokenPrefix() throws {
        let a = try XCTUnwrap(key("SQ *BLUE BOTTLE #123 SF"))
        let b = try XCTUnwrap(key("Blue Bottle Coffee"))
        XCTAssertEqual(a, "blue bottle")
        XCTAssertEqual(b, "blue bottle coffee")
        XCTAssertTrue(PayeeNormalizer.tokenPrefixes(of: b).contains(a))
    }

    func testStoreNumbersCityStateAndProcessorPrefixesAreStripped() {
        XCTAssertEqual(key("TST* SWEETGREEN 0042 NEW YORK NY"), "sweetgreen")
        XCTAssertEqual(key("STARBUCKS STORE 12345 SEATTLE WA"), "starbucks store")
        XCTAssertEqual(key("SHELL OIL 57444212 HOUSTON TX"), "shell oil")
        XCTAssertEqual(key("WHOLEFDS MKT 10234 SAN FRANCISCO CA"), "wholefds mkt")
        XCTAssertEqual(key("PAYPAL *NETFLIX.COM"), "netflix")
        XCTAssertEqual(key("WWW.AMAZON.COM"), "amazon")
    }

    func testPunctuationApostrophesAndAmpersands() {
        XCTAssertEqual(PayeeNormalizer.normalize("Trader Joe's"), "trader joes")
        XCTAssertEqual(PayeeNormalizer.normalize("AT&T"), "att")
        XCTAssertEqual(PayeeNormalizer.normalize("PG&E"), "pge")
        XCTAssertEqual(PayeeNormalizer.normalize("Chick-fil-A"), "chick fil a")
    }

    func testMerchantNameWins() {
        XCTAssertEqual(key("POS 4421 XXXX", "Blue Bottle Coffee"), "blue bottle coffee")
    }

    func testCardPrefixDescriptor() {
        XCTAssertEqual(key("PURCHASE 0412 SQ *TARTINE BAKERY SAN FRANCISCO CA"), "tartine bakery")
    }

    func testNothingMeaningfulLeftIsNil() {
        XCTAssertNil(PayeeNormalizer.normalize("#1234 5678"))
        XCTAssertNil(PayeeNormalizer.normalize("   "))
    }

    func testKeepsALoneStateLikeToken() {
        // Location stripping never empties the key.
        XCTAssertEqual(PayeeNormalizer.normalize("CA"), "ca")
    }

    func testIdempotentAndCapped() throws {
        let long = String(repeating: "verylongword ", count: 20)
        let k = try XCTUnwrap(PayeeNormalizer.normalize(long))
        XCTAssertLessThanOrEqual(k.count, PayeeNormalizer.maxLength)
        XCTAssertFalse(k.hasSuffix(" "))
        for s in ["SQ *BLUE BOTTLE #123 SF", "Trader Joe's", "UBER   *EATS PENDING", long] {
            let once = PayeeNormalizer.normalize(s)
            XCTAssertEqual(once.flatMap(PayeeNormalizer.normalize), once, s)
        }
    }

    func testTokenPrefixesLongestFirst() {
        XCTAssertEqual(PayeeNormalizer.tokenPrefixes(of: "a b c"), ["a b c", "a b", "a"])
        XCTAssertEqual(PayeeNormalizer.tokenPrefixes(of: "solo"), ["solo"])
    }

    // ── Person-to-person ──────────────────────────────────────────────

    func testPersonToPersonPayeesAreRecognised() {
        let p2p = [
            "VENMO PAYMENT 1023993",
            "Zelle payment to JOHN SMITH Conf# abc123",
            "ZELLE TRANSFER FROM JANE DOE",
            "CASH APP*JANE DOE",
            "SQ *CASH APP JOHN",
            "Apple Cash Sent Money",
            "PAYPAL INST XFER",
            "Online Banking transfer to CHK 1234 Confirmation# 99",
            "TRANSFER TO SAVINGS 4455",
            "CHECK 1043",
            "KEEP THE CHANGE TRANSFER TO ACCT 1234",
            "WESTERN UNION 8833",
        ]
        for name in p2p { XCTAssertTrue(PersonToPersonFilter.isPersonToPerson(name: name), name) }
    }

    func testMerchantsAreNotPersonToPerson() {
        let merchants = [
            "SQ *BLUE BOTTLE #123 SF", "PAYPAL *NETFLIX.COM", "UBER *TRIP", "AMAZON.COM*2K4XY",
            "Trader Joe's", "CHECKERS DRIVE IN", "Cashmere Boutique", "Zellers Hardware",
        ]
        for name in merchants { XCTAssertFalse(PersonToPersonFilter.isPersonToPerson(name: name), name) }
    }
}
