import CoreData
import XCTest

/// Fixture access for the standalone-iPhone suites. Read by path, so nothing
/// depends on how the test bundle copies resources.
enum Fixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()      // Tests
        .appendingPathComponent("Fixtures")

    static func data(_ name: String) throws -> Data {
        try Data(contentsOf: directory.appendingPathComponent(name))
    }

    static func json(_ name: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data(name)) as? [String: Any])
    }
}

/// Phase 0 groundwork: the fixtures load, the web-built summary decodes, the
/// DTOs read the web's SimpleFIN mapping, and the v2 model loads and migrates.
final class StandaloneContractTests: XCTestCase {

    // ── Fixtures ─────────────────────────────────────────────────────

    func testSummaryFixtureDecodesAndMatchesLedgerClock() throws {
        let summary = try SummaryContract.decode(Fixtures.data("summary.json"))
        let ledger = try Fixtures.json("ledger.json")

        XCTAssertEqual(summary.v, SummaryContract.version)
        XCTAssertEqual(summary.asOf, ledger["asOf"] as? Int)
        XCTAssertEqual(summary.asOf, 1_795_014_000)
        XCTAssertEqual(summary.accounts.count, 5, "the excluded account stays out")
        XCTAssertEqual(summary.accounts.first { $0.id == "sfin:ACT-CC" }?.cents, -81_240, "liabilities negative")
        XCTAssertEqual(summary.budgets.first { $0.category == "cat_rent" }?.isFixed, true)
        XCTAssertNotNil(summary.ledger)
        XCTAssertNotNil(summary.flexibleSpendByDay)
    }

    func testLedgerFixtureHasEveryTable() throws {
        let ledger = try Fixtures.json("ledger.json")
        for table in ["items", "accounts", "categories", "budgets", "transactions",
                      "balanceSnapshots", "recurringStreams", "securities", "holdings"] {
            let rows = try XCTUnwrap(ledger[table] as? [[String: Any]], table)
            XCTAssertFalse(rows.isEmpty, table)
        }
    }

    func testSimplefinExpectedReadsAsBankDTOs() throws {
        let raw = try Fixtures.json("simplefin-accounts.json")
        XCTAssertEqual((raw["accounts"] as? [Any])?.count, 4)

        struct Expected: Decodable {
            struct Account: Decodable {
                let id: String
                let type: String
                let subtype: String?
                let currentBalance: Double?
                let transactions: [BankTransaction]
            }
            let institution: String
            let warnings: [String]
            let accounts: [Account]
        }
        let expected = try JSONDecoder().decode(Expected.self, from: Fixtures.data("simplefin-expected.json"))
        XCTAssertEqual(expected.institution, "Chase, Fidelity")
        XCTAssertEqual(expected.warnings, ["Fidelity: Re-authenticate at your bank."])

        let checking = try XCTUnwrap(expected.accounts.first { $0.id == "sfin:ACT-CHK" })
        let grocery = try XCTUnwrap(checking.transactions.first { $0.id == "sfin:ACT-CHK:t1" })
        XCTAssertEqual(grocery.amount, 42.10, accuracy: 0.0001, "Plaid sign: spending positive")
        XCTAssertEqual(grocery.date, "2025-12-03")
        XCTAssertNil(grocery.category)
        XCTAssertTrue(checking.transactions.contains { $0.id == "sfin:ACT-CHK:p1" && $0.pending })

        let card = try XCTUnwrap(expected.accounts.first { $0.id == "sfin:ACT-CC" })
        XCTAssertEqual(card.type, "credit")
        XCTAssertEqual(card.currentBalance ?? 0, 812.40, accuracy: 0.0001, "owed stored positive")
    }

    // ── AppMode ──────────────────────────────────────────────────────

    func testAppModeDefaultsToPairedAndPersists() throws {
        let suite = "budgetr.tests.appmode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(AppMode.load(from: defaults), .paired)
        AppMode.standalone.save(to: defaults)
        XCTAssertEqual(AppMode.load(from: defaults), .standalone)
        defaults.set("bogus", forKey: AppMode.defaultsKey)
        XCTAssertEqual(AppMode.load(from: defaults), .paired)
    }

    func testStoredErrorsReadAsSentences() {
        XCTAssertNil(BankConnection.describe(error: nil))
        XCTAssertEqual(BankConnection.describe(error: "simplefin:Chase: Re-authenticate."), "Chase: Re-authenticate.")
        XCTAssertEqual(BankConnection.describe(error: "SIMPLEFIN_ACCESS_REVOKED"), BankSourceError.authRevoked.userMessage)
    }

    // ── Core Data model v2 ───────────────────────────────────────────

    func testModelV2DefaultsAndNewEntities() throws {
        let ctx = PersistenceController(inMemory: true).container.viewContext

        let item = CDItem(context: ctx)
        let account = CDAccount(context: ctx)
        let budget = CDBudget(context: ctx)
        XCTAssertEqual(item.source, "plaid")
        XCTAssertEqual(account.source, "plaid")
        XCTAssertFalse(account.excluded)
        XCTAssertFalse(budget.fixed)
        XCTAssertFalse(budget.rollover)

        let txn = CDTransaction(context: ctx)
        let split = CDTransactionSplit(context: ctx)
        split.transaction = txn
        XCTAssertEqual(txn.splits?.count, 1)
        _ = CDTransactionMatch(context: ctx)
        _ = CDDismissedAlert(context: ctx)
        _ = CDInvestmentSector(context: ctx)
        XCTAssertNoThrow(try ctx.save())
    }

    func testModelV1MigratesLightweightToV2() throws {
        let momd = try XCTUnwrap(Bundle(for: PersistenceController.self).url(forResource: "Model", withExtension: "momd"))
        let v1 = try XCTUnwrap(NSManagedObjectModel(contentsOf: momd.appendingPathComponent("Model.mom")))
        let v2 = PersistenceController.model
        XCTAssertNotNil(v2.entitiesByName["CDTransactionSplit"])
        XCTAssertNil(v1.entitiesByName["CDTransactionSplit"])
        XCTAssertNoThrow(try NSMappingModel.inferredMappingModel(forSourceModel: v1, destinationModel: v2))
    }
}
