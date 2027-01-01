import XCTest
@testable import Jmoney

final class TransactionHelpersTests: XCTestCase {
    func testFuzzyMatchesExactAndSingleTypo() {
        XCTAssertTrue(TransactionHelpers.fuzzyMatches(haystack: "Swiggy Instamart", needle: "swiggy"))
        XCTAssertTrue(TransactionHelpers.fuzzyMatches(haystack: "Swiggy", needle: "swigy"))
        XCTAssertTrue(TransactionHelpers.fuzzyMatches(haystack: "Starbucks", needle: "starbuks"))
        XCTAssertFalse(TransactionHelpers.fuzzyMatches(haystack: "Electricity Bill", needle: "uber"))
    }

    func testRecentAmountsForPayeeReturnsUniqueLatestFirst() {
        let txs = [
            makeTx(id: "1", payeeId: "p1", amount: 180, timestamp: "2026-12-01T10:00:00Z"),
            makeTx(id: "2", payeeId: "p1", amount: 150, timestamp: "2026-12-02T10:00:00Z"),
            makeTx(id: "3", payeeId: "p1", amount: 180, timestamp: "2026-12-03T10:00:00Z"),
            makeTx(id: "4", payeeId: "p1", amount: 220, timestamp: "2026-12-04T10:00:00Z"),
            makeTx(id: "5", payeeId: "p2", amount: 999, timestamp: "2026-12-05T10:00:00Z"),
        ]
        XCTAssertEqual(TransactionHelpers.recentAmounts(forPayee: "p1", in: txs, limit: 3), [220, 180, 150])
    }

    func testSmartDefaultsForPayeeFiltersSentinels() {
        let txs = [
            makeTx(id: "1", payeeId: "p1", amount: 100, timestamp: "2026-12-01T10:00:00Z", categoryId: "cat-old", groupId: "grp-old"),
            makeTx(id: "2", payeeId: "p1", amount: 180, timestamp: "2026-12-10T10:00:00Z", categoryId: "cat-new", groupId: "null"),
        ]
        let defaults = TransactionHelpers.smartDefaults(forPayee: "p1", in: txs)
        XCTAssertEqual(defaults.categoryId, "cat-new")
        XCTAssertNil(defaults.groupId)
    }

    func testSpendingPaceLabels() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let day15 = calendar.date(from: DateComponents(year: 2026, month: 6, day: 15))! // 50% of 30
        XCTAssertEqual(TransactionHelpers.spendingPaceLabel(spentPercent: 52, date: day15, calendar: calendar), "Day 15/30 · on pace")
        XCTAssertEqual(TransactionHelpers.spendingPaceLabel(spentPercent: 75, date: day15, calendar: calendar), "Day 15/30 · ahead of pace")
        XCTAssertEqual(TransactionHelpers.spendingPaceLabel(spentPercent: 25, date: day15, calendar: calendar), "Day 15/30 · under pace")
    }

    func testSmartSuggestionsRanksByFrequencyAndRecency() {
        let ref = TransactionTimestamp.parse("2026-12-20T12:00:00Z")!
        let txs = [
            // cat-coffee used 3x recently (score 9.0), amount 180 used 3x (score 9.0)
            makeTx(id: "1", payeeId: "p1", amount: 180, timestamp: "2026-12-18T10:00:00Z", categoryId: "cat-coffee", groupId: "grp-daily"),
            makeTx(id: "2", payeeId: "p1", amount: 180, timestamp: "2026-12-10T10:00:00Z", categoryId: "cat-coffee", groupId: "grp-daily"),
            makeTx(id: "3", payeeId: "p1", amount: 180, timestamp: "2026-12-02T10:00:00Z", categoryId: "cat-coffee", groupId: "grp-daily"),
            // cat-snacks used 1x (most recent, score 3.0), one-off trip group
            makeTx(id: "4", payeeId: "p1", amount: 950, timestamp: "2026-12-19T10:00:00Z", categoryId: "cat-snacks", groupId: "grp-trip"),
        ]
        let suggestions = TransactionHelpers.smartSuggestions(forPayee: "p1", type: "Expense", in: txs, referenceDate: ref)
        XCTAssertEqual(suggestions.categoryIds, ["cat-coffee", "cat-snacks"])
        XCTAssertEqual(suggestions.amounts, [180, 950])
        XCTAssertEqual(suggestions.defaultGroupId, "grp-daily") // 3/4 >= 50%
    }

    private func makeTx(
        id: String,
        payeeId: String,
        amount: Double,
        timestamp: String,
        categoryId: String = "cat-1",
        groupId: String? = nil
    ) -> Transaction {
        Transaction(
            id: id,
            amount: amount,
            description: "",
            transactionTimestamp: timestamp,
            date: String(timestamp.prefix(10)),
            categoryId: categoryId,
            categoryName: "Food",
            categoryIcon: nil,
            categoryAppIcon: nil,
            payeeId: payeeId,
            payeeName: "Test",
            payeeLogo: nil,
            type: "Expense",
            userId: "u1",
            productLink: nil,
            tid: 1,
            latitude: nil,
            longitude: nil,
            syncStatus: 0,
            createdAt: timestamp,
            updatedAt: timestamp,
            deleted: 0,
            groupId: groupId,
            groupName: nil
        )
    }
}
