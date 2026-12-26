import GRDB

/// Mirrors the `goal_contributions` table added in `jayledger` commit `42642e4`.
/// Records individual savings deposits toward a `Goal`.
struct GoalContribution: Codable, Equatable, Identifiable, FetchableRecord, MutablePersistableRecord {
    static let databaseTableName = "goal_contributions"

    var id: String
    var goalId: String
    var userId: String
    var amount: Double
    var note: String?
    /// `YYYY-MM-DD` local calendar date string.
    var date: String
    var createdAt: String?
    var syncStatus: Int
    var deleted: Int

    enum CodingKeys: String, CodingKey {
        case id
        case goalId = "goal_id"
        case userId = "user_id"
        case amount
        case note
        case date
        case createdAt = "created_at"
        case syncStatus = "sync_status"
        case deleted
    }
}
