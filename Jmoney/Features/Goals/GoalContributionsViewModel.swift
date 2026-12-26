import Foundation
import GRDB
import Observation

/// State and mutations for `GoalContributionsView` — port of
/// `src/components/goals/GoalContributionsModal.tsx`.
@Observable
final class GoalContributionsViewModel {
    let goalId: String

    private(set) var contributions: [GoalContribution] = []
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var errorMessage: String?

    var amountText = ""
    var noteText = ""
    var date: Date = Date()

    init(goalId: String) {
        self.goalId = goalId
    }

    @MainActor
    func load(pool: DatabasePool?, userId: String?) async {
        guard let pool, let userId else {
            contributions = []
            return
        }
        isLoading = true
        defer { isLoading = false }

        do {
            contributions = try await pool.read { db in
                try GoalService.contributions(goalId: self.goalId, userId: userId, in: db)
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Validates and inserts a new contribution, bumping the parent goal's
    /// `current_amount`. Returns the amount added on success, or `nil`.
    @MainActor
    func addContribution(pool: DatabasePool?, userId: String?) async -> Double? {
        let trimmed = amountText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let numericAmount = Double(trimmed), numericAmount.isFinite, numericAmount > 0 else {
            errorMessage = "Enter a valid amount greater than 0."
            return nil
        }
        guard let pool, let userId else { return nil }

        let note = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let entry = GoalContribution(
            id: UUID().uuidString.lowercased(),
            goalId: goalId,
            userId: userId,
            amount: numericAmount,
            note: note.isEmpty ? nil : note,
            date: GoalService.todayDateString(for: date),
            createdAt: SyncPreference.now,
            syncStatus: 1,
            deleted: 0
        )

        isSaving = true
        defer { isSaving = false }

        do {
            try await pool.write { db in
                try GoalService.insertContribution(
                    entry, syncStatus: 1, updateGoalTotal: true, in: db
                )
            }
            amountText = ""
            noteText = ""
            date = Date()
            errorMessage = nil
            await load(pool: pool, userId: userId)
            return numericAmount
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Soft-deletes a contribution and decrements the parent goal's
    /// `current_amount`, clamped at 0.
    @MainActor
    func deleteContribution(
        _ contribution: GoalContribution,
        pool: DatabasePool?,
        userId: String?
    ) async -> Bool {
        guard let pool, let userId else { return false }

        do {
            try await pool.write { db in
                try GoalService.softDeleteContribution(
                    id: contribution.id,
                    goalId: contribution.goalId,
                    amount: contribution.amount,
                    userId: userId,
                    in: db
                )
            }
            errorMessage = nil
            await load(pool: pool, userId: userId)
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}
