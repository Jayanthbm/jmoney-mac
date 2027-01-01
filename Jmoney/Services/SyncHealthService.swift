import Foundation
import GRDB

/// Returns per-table counts of local rows waiting to upload (`sync_status = 1`).
/// Matches `jayledger/src/db/syncHealthQueries.ts` for Sync Health / Pending Changes views.
enum SyncHealthService {
    struct TablePendingCount: Identifiable, Sendable, Equatable {
        var id: String { table }
        let table: String
        let label: String
        let pendingCount: Int
    }

    struct Summary: Sendable, Equatable {
        let totalPending: Int
        let tables: [TablePendingCount]
    }

    private static let tables: [(table: String, label: String)] = [
        ("transactions", "Transactions"),
        ("categories", "Categories"),
        ("payees", "Payees"),
        ("transaction_groups", "Groups"),
        ("quick_transactions", "Quick Transactions"),
        ("budgets", "Budgets"),
        ("goals", "Goals"),
        ("goal_contributions", "Goal Contributions"),
    ]

    static func summary(userId: String, in db: Database) throws -> Summary {
        var counts: [TablePendingCount] = []
        var total = 0
        for entry in tables {
            let count = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM \(entry.table) WHERE user_id = ? AND sync_status = 1",
                arguments: [userId]
            ) ?? 0
            total += count
            counts.append(TablePendingCount(table: entry.table, label: entry.label, pendingCount: count))
        }
        return Summary(totalPending: total, tables: counts)
    }
}
