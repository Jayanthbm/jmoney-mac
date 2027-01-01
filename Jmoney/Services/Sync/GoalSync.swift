import Foundation
import GRDB
import os

private let goalSyncLogger = Logger(subsystem: "com.jayanth.jmoney", category: "GoalSync")

/// Goals push/pull — a port of `src/services/sync/goalSync.ts`.
enum GoalSync {
    // MARK: - Push

    /// `SELECT * FROM goals WHERE user_id = ? AND sync_status = 1`.
    static func pendingGoals(userId: String, in db: Database) throws -> [Goal] {
        try Goal.fetchAll(
            db,
            sql: "SELECT * FROM goals WHERE user_id = ? AND sync_status = 1",
            arguments: [userId]
        )
    }

    /// `const { sync_status: _sync, deleted: _del, ...goalToPush } = goal` — the
    /// sync bookkeeping is stripped and everything else is sent as-is.
    static func payload(from goal: Goal) -> RemoteRecord {
        .object([
            "id": .string(goal.id),
            "name": .string(goal.name),
            "logo": .optional(goal.logo),
            "goal_amount": .number(goal.goalAmount),
            "current_amount": .number(goal.currentAmount),
            "target_date": .optional(goal.targetDate),
            "user_id": .string(goal.userId),
        ])
    }

    /// Soft-deleted goals are deleted remotely and then **hard-deleted locally**,
    /// which is the only way a goal disappears for good (DATA_ARCHITECTURE.md §3.2).
    static func push(
        userId: String,
        writer: any DatabaseWriter,
        backend: any SyncBackend
    ) async throws {
        let pending = try await writer.read { try pendingGoals(userId: userId, in: $0) }
        guard !pending.isEmpty else { return }

        for goal in pending {
            if goal.deleted == 1 {
                try await backend.delete(table: RemoteTable.goals, id: goal.id)
                try await writer.write { db in
                    try SyncRowWriter.hardDelete(table: RemoteTable.goals, id: goal.id, in: db)
                }
            } else {
                try await backend.upsert(
                    table: RemoteTable.goals,
                    records: [payload(from: goal)]
                )
                try await writer.write { db in
                    try SyncRowWriter.markClean(
                        table: RemoteTable.goals, id: goal.id, userId: userId, in: db
                    )
                }
            }
        }
    }

    // MARK: - Pull

    /// The pull's row mapping (`INSERT OR REPLACE INTO goals (…) VALUES (…)`).
    ///
    /// Faithful details: `name`/`logo` fall back to `''` (`(item.name || '')`), the
    /// amounts fall back to `0` (`item.goal_amount || 0`), and `deleted` is written
    /// as **0** — the source's insert names that column explicitly, so a local
    /// soft delete that was never pushed is discarded by the next pull.
    static func goal(from row: RemoteRecord, userId: String) -> Goal {
        Goal(
            id: row.string("id") ?? "",
            name: row.string("name") ?? "",
            logo: row.string("logo") ?? "",
            goalAmount: row["goal_amount"]?.doubleValue ?? 0,
            currentAmount: row["current_amount"]?.doubleValue ?? 0,
            targetDate: row.string("target_date"),
            userId: row.string("user_id") ?? userId,
            syncStatus: 0,
            deleted: 0
        )
    }

    /// `syncGoals` — push first, then replace the local set with the remote one.
    @discardableResult
    static func pull(
        userId: String,
        writer: any DatabaseWriter,
        backend: any SyncBackend,
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) async throws -> Int {
        try await push(userId: userId, writer: writer, backend: backend)
        await pushContributionsSafely(userId: userId, writer: writer, backend: backend, now: now)

        let rows = try await backend.fetchAll(table: RemoteTable.goals, userId: userId)
        try await SyncRowWriter.replaceAll(
            in: writer, table: RemoteTable.goals, userId: userId, rows: rows
        ) { row, db in
            // `onConflict: .replace` is SQLite's `INSERT OR REPLACE`, which is
            // literally what the source statement says.
            var record = goal(from: row, userId: userId)
            try record.insert(db, onConflict: .replace)
        }

        SyncPreference.saveLastSync(entity: .goals, userId: userId, at: now, defaults: defaults)

        await syncContributions(
            userId: userId, writer: writer, backend: backend, now: now, defaults: defaults
        )
        return rows.count
    }

    private static func pushContributionsSafely(
        userId: String,
        writer: any DatabaseWriter,
        backend: any SyncBackend,
        now: Date
    ) async {
        do {
            try await pushContributions(userId: userId, writer: writer, backend: backend, now: now)
        } catch {
            goalSyncLogger.warning("Goal contribution push skipped: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Goal Contributions

    /// `SELECT * FROM goal_contributions WHERE user_id = ? AND sync_status = 1`.
    static func pendingContributions(userId: String, in db: Database) throws -> [GoalContribution] {
        try GoalContribution.fetchAll(
            db,
            sql: "SELECT * FROM goal_contributions WHERE user_id = ? AND sync_status = 1",
            arguments: [userId]
        )
    }

    static func contributionPayload(
        from contribution: GoalContribution,
        updatedAt: String
    ) -> RemoteRecord {
        .object([
            "id": .string(contribution.id),
            "goal_id": .string(contribution.goalId),
            "user_id": .string(contribution.userId),
            "amount": .number(contribution.amount),
            "note": .optional(contribution.note),
            "date": .string(contribution.date),
            "created_at": .string(contribution.createdAt ?? updatedAt),
            "updated_at": .string(updatedAt),
            "deleted": .bool(false),
        ])
    }

    static func contribution(from row: RemoteRecord, userId: String, fallbackDate: String) -> GoalContribution {
        GoalContribution(
            id: row.string("id") ?? "",
            goalId: row.string("goal_id") ?? "",
            userId: row.string("user_id") ?? userId,
            amount: row["amount"]?.doubleValue ?? 0,
            note: row.string("note"),
            date: row.string("date") ?? "",
            createdAt: row.string("created_at") ?? fallbackDate,
            syncStatus: 0,
            deleted: 0
        )
    }

    /// Pushes unsynced local goal contributions to Supabase.
    /// Soft-deleted rows are soft-deleted remotely (so `trg_goal_contributions_recalc`
    /// fires) and then hard-deleted locally.
    static func pushContributions(
        userId: String,
        writer: any DatabaseWriter,
        backend: any SyncBackend,
        now: Date = Date()
    ) async throws {
        let pending = try await writer.read { try pendingContributions(userId: userId, in: $0) }
        guard !pending.isEmpty else { return }

        let timestamp = ISO8601DateFormatter.fractional.string(from: now)
        for entry in pending {
            if entry.deleted == 1 {
                try await backend.softDelete(
                    table: RemoteTable.goalContributions,
                    id: entry.id,
                    userId: userId,
                    updatedAt: timestamp
                )
                try await writer.write { db in
                    try db.execute(
                        sql: "DELETE FROM goal_contributions WHERE id = ? AND user_id = ?",
                        arguments: [entry.id, userId]
                    )
                }
            } else {
                try await backend.upsert(
                    table: RemoteTable.goalContributions,
                    records: [contributionPayload(from: entry, updatedAt: timestamp)]
                )
                try await writer.write { db in
                    try SyncRowWriter.markClean(
                        table: RemoteTable.goalContributions,
                        id: entry.id,
                        userId: userId,
                        in: db
                    )
                }
            }
        }
    }

    /// Pulls goal contributions from Supabase, preserving any local unsynced
    /// (`sync_status = 1`) rows.
    @discardableResult
    static func pullContributions(
        userId: String,
        writer: any DatabaseWriter,
        backend: any SyncBackend,
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) async throws -> Int {
        try await pushContributions(userId: userId, writer: writer, backend: backend, now: now)

        let rows = try await backend.fetchAll(table: RemoteTable.goalContributions, userId: userId)
        let fallbackCreatedAt = ISO8601DateFormatter.fractional.string(from: now)

        try await writer.write { db in
            let pendingIds = Set(
                try String.fetchAll(
                    db,
                    sql: "SELECT id FROM goal_contributions WHERE user_id = ? AND sync_status = 1",
                    arguments: [userId]
                )
            )
            try db.execute(
                sql: "DELETE FROM goal_contributions WHERE user_id = ? AND sync_status = 0",
                arguments: [userId]
            )
            for row in rows {
                if row["deleted"]?.boolValue == true { continue }
                if let id = row.string("id"), pendingIds.contains(id) { continue }
                var record = contribution(from: row, userId: userId, fallbackDate: fallbackCreatedAt)
                try record.insert(db, onConflict: .replace)
            }
        }

        SyncPreference.saveLastSyncGoalContributions(userId: userId, at: now, defaults: defaults)
        return rows.count
    }

    /// Safe wrapper mirroring `jayledger`'s `syncGoalContributions`: errors are
    /// logged and skipped so goals sync still completes if the remote table isn't ready.
    static func syncContributions(
        userId: String,
        writer: any DatabaseWriter,
        backend: any SyncBackend,
        now: Date = Date(),
        defaults: UserDefaults = .standard
    ) async {
        do {
            try await pullContributions(
                userId: userId, writer: writer, backend: backend, now: now, defaults: defaults
            )
        } catch {
            // Match jayledger behavior: log and skip without failing goal sync.
            goalSyncLogger.warning("GoalContributions sync skipped: \(error.localizedDescription, privacy: .public)")
        }
    }
}

private extension ISO8601DateFormatter {
    static var fractional: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }
}
