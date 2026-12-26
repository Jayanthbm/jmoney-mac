import GRDB
import XCTest

@testable import Jmoney

final class GoalContributionsAndCalculatorTests: XCTestCase {
    private let user = "u1"

    private func makeDatabase() throws -> DatabaseQueue {
        let dbQueue = try DatabaseQueue()
        try DatabaseService.migrator.migrate(dbQueue)
        return dbQueue
    }

    private func seedGoal(_ db: Database, id: String = "g1", currentAmount: Double = 1000) throws {
        var goal = Goal(
            id: id, name: "Trip", logo: "", goalAmount: 10000,
            currentAmount: currentAmount, userId: user, syncStatus: 0, deleted: 0
        )
        try goal.insert(db)
    }

    // MARK: - Goal Contributions Service

    func testInsertContributionUpdatesGoalTotalAndMarksDirty() throws {
        let dbQueue = try makeDatabase()
        try dbQueue.write { db in
            try seedGoal(db, currentAmount: 1000)
            let entry = GoalContribution(
                id: "c1", goalId: "g1", userId: user, amount: 500,
                note: "Bonus", date: "2026-12-26", createdAt: "2026-12-26T10:00:00.000Z",
                syncStatus: 1, deleted: 0
            )
            try GoalService.insertContribution(entry, syncStatus: 1, updateGoalTotal: true, in: db)
        }

        try dbQueue.read { db in
            let goal = try XCTUnwrap(Goal.fetchOne(db, key: "g1"))
            XCTAssertEqual(goal.currentAmount, 1500)
            XCTAssertEqual(goal.syncStatus, 1)

            let rows = try GoalService.contributions(goalId: "g1", userId: user, in: db)
            XCTAssertEqual(rows.count, 1)
            XCTAssertEqual(rows.first?.note, "Bonus")
        }
    }

    func testSoftDeleteContributionClampsGoalTotalAtZero() throws {
        let dbQueue = try makeDatabase()
        try dbQueue.write { db in
            try seedGoal(db, currentAmount: 300)
            let entry = GoalContribution(
                id: "c1", goalId: "g1", userId: user, amount: 500,
                note: nil, date: "2026-12-26", createdAt: "2026-12-26T10:00:00.000Z",
                syncStatus: 0, deleted: 0
            )
            try GoalService.insertContribution(entry, syncStatus: 0, updateGoalTotal: false, in: db)
            try GoalService.softDeleteContribution(
                id: "c1", goalId: "g1", amount: 500, userId: user, in: db
            )
        }

        try dbQueue.read { db in
            let goal = try XCTUnwrap(Goal.fetchOne(db, key: "g1"))
            XCTAssertEqual(goal.currentAmount, 0)
            XCTAssertEqual(goal.syncStatus, 1)

            let active = try GoalService.contributions(goalId: "g1", userId: user, in: db)
            XCTAssertTrue(active.isEmpty)

            let raw = try XCTUnwrap(GoalContribution.fetchOne(db, key: "c1"))
            XCTAssertEqual(raw.deleted, 1)
            XCTAssertEqual(raw.syncStatus, 1)
        }
    }

    // MARK: - Goal Contributions Sync

    final class ContributionsFakeBackend: SyncBackend, @unchecked Sendable {
        var rows: [RemoteRecord] = []
        var upserted: [(String, [RemoteRecord])] = []
        var softDeleted: [(String, String, String)] = []
        var shouldFail = false

        func fetchAll(table: String, userId: String) async throws -> [RemoteRecord] {
            if shouldFail { throw SyncError.backend("table missing") }
            return rows
        }

        func fetchTransactions(
            userId: String, tidGreaterThan: Int, range: ClosedRange<Int>
        ) async throws -> [RemoteRecord] { [] }

        func maxTransactionTid(userId: String) async throws -> Int? { nil }

        func upsert(table: String, records: [RemoteRecord]) async throws {
            if shouldFail { throw SyncError.backend("table missing") }
            upserted.append((table, records))
        }

        func upsertReturningTid(table: String, record: RemoteRecord) async throws -> Int? { nil }
        func delete(table: String, id: String) async throws {}

        func softDelete(table: String, id: String, userId: String, updatedAt: String) async throws {
            if shouldFail { throw SyncError.backend("table missing") }
            softDeleted.append((table, id, userId))
        }
    }

    func testPullContributionsPreservesUnsyncedAndSkipsDeletedRemoteRows() async throws {
        let dbQueue = try makeDatabase()
        try await dbQueue.write { db in
            try seedGoal(db, currentAmount: 1000)
            // Already-synced local row that should be replaced by pull.
            try GoalService.insertContribution(
                GoalContribution(
                    id: "old-clean", goalId: "g1", userId: user, amount: 100,
                    note: "old", date: "2026-12-01", createdAt: "2026-12-01T00:00:00.000Z",
                    syncStatus: 0, deleted: 0
                ),
                syncStatus: 0, updateGoalTotal: false, in: db
            )
            // Pending local soft-delete should soft-delete remotely & hard-delete locally.
            try GoalService.insertContribution(
                GoalContribution(
                    id: "del-me", goalId: "g1", userId: user, amount: 50,
                    note: "remove", date: "2026-12-02", createdAt: "2026-12-02T00:00:00.000Z",
                    syncStatus: 1, deleted: 0
                ),
                syncStatus: 1, updateGoalTotal: false, in: db
            )
            try db.execute(
                sql: "UPDATE goal_contributions SET deleted = 1, sync_status = 1 WHERE id = 'del-me'"
            )
        }

        let backend = ContributionsFakeBackend()
        backend.rows = [
            .object([
                "id": .string("remote-active"),
                "goal_id": .string("g1"),
                "user_id": .string(user),
                "amount": .number(750),
                "note": .string("Salary"),
                "date": .string("2026-12-20"),
                "created_at": .string("2026-12-20T08:00:00.000Z"),
                "deleted": .bool(false),
            ]),
            .object([
                "id": .string("remote-deleted"),
                "goal_id": .string("g1"),
                "user_id": .string(user),
                "amount": .number(25),
                "date": .string("2026-12-19"),
                "deleted": .bool(true),
            ]),
        ]

        let suite = "GoalContributionsSyncTests"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        try await GoalSync.pullContributions(
            userId: user, writer: dbQueue, backend: backend, defaults: defaults
        )

        XCTAssertEqual(backend.softDeleted.count, 1)
        XCTAssertEqual(backend.softDeleted.first?.0, RemoteTable.goalContributions)
        XCTAssertEqual(backend.softDeleted.first?.1, "del-me")
        XCTAssertNotNil(defaults.string(forKey: SyncPreference.lastSyncGoalContributionsKey(userId: user)))

        try await dbQueue.read { db in
            let rows = try GoalContribution.fetchAll(db)
            XCTAssertEqual(rows.map(\.id), ["remote-active"])
            XCTAssertEqual(rows.first?.amount, 750)
        }
    }

    // MARK: - Amount Calculator

    func testCalculatorEvaluatePrecedenceAndEdgeCases() {
        XCTAssertEqual(AmountCalculator.evaluate("2+3×4"), 14)
        XCTAssertEqual(AmountCalculator.evaluate("100÷4-5"), 20)
        XCTAssertEqual(AmountCalculator.evaluate("-10+25"), 15)
        XCTAssertEqual(AmountCalculator.evaluate("12+"), 12)
        XCTAssertNil(AmountCalculator.evaluate("10÷0"))
        XCTAssertNil(AmountCalculator.evaluate(""))
        XCTAssertEqual(AmountCalculator.format(12.3456), "12.35")
        XCTAssertEqual(AmountCalculator.format(500.0), "500")
    }

    func testCalculatorKeypadApplyRules() {
        XCTAssertEqual(AmountCalculator.apply(key: ".", to: ""), "0.")
        XCTAssertEqual(AmountCalculator.apply(key: ".", to: "12.3"), "12.3")
        XCTAssertEqual(AmountCalculator.apply(key: "×", to: "12+"), "12×")
        XCTAssertEqual(AmountCalculator.apply(key: "⌫", to: "123"), "12")
        XCTAssertEqual(AmountCalculator.apply(key: "C", to: "123+4"), "")
    }
}
