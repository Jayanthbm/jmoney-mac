import Foundation

/// Pure cross-platform helper utilities shared conceptually with `jayledger/src/utils/transactionHelpers.ts`:
/// typo-tolerant fuzzy search, recent amounts per payee, duplicate-entry detection,
/// smart defaults, spending pace calculation, and smart daily reminder copy.
enum TransactionHelpers {
    // MARK: - Fuzzy Search

    static func fuzzyMatches(haystack: String, needle: String) -> Bool {
        let query = needle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return true }

        let text = haystack.lowercased()
        if text.contains(query) { return true }

        if query.count >= 3 {
            var qIndex = query.startIndex
            for ch in text {
                if ch == query[qIndex] {
                    qIndex = query.index(after: qIndex)
                    if qIndex == query.endIndex { return true }
                }
            }
        }

        if query.count >= 4 {
            let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            for word in words where abs(word.count - query.count) <= 1 {
                if isWithinOneEdit(word, query) { return true }
            }
        }

        return false
    }

    private static func isWithinOneEdit(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let ca = Array(a)
        let cb = Array(b)
        if abs(ca.count - cb.count) > 1 { return false }

        var i = 0
        var j = 0
        var edits = 0
        while i < ca.count && j < cb.count {
            if ca[i] == cb[j] {
                i += 1
                j += 1
            } else {
                edits += 1
                if edits > 1 { return false }
                if ca.count > cb.count { i += 1 }
                else if cb.count > ca.count { j += 1 }
                else { i += 1; j += 1 }
            }
        }
        return edits + (ca.count - i) + (cb.count - j) <= 1
    }

    // MARK: - Recent Amounts & Smart Defaults

    struct SmartSuggestions: Equatable {
        let categoryIds: [String]
        let defaultGroupId: String?
        let amounts: [Double]
        let descriptions: [String]

        static let empty = SmartSuggestions(categoryIds: [], defaultGroupId: nil, amounts: [], descriptions: [])
    }

    /// Frequency × Recency weighted suggestions for a payee within the given `type`.
    /// - Last 30 days: 3.0× · 31–90 days: 2.0× · older: 1.0×
    /// - `defaultGroupId` is only set if the top group represents ≥ 50% of matching transactions.
    static func smartSuggestions(
        forPayee payeeId: String,
        type: String,
        in transactions: [Transaction],
        referenceDate: Date = Date()
    ) -> SmartSuggestions {
        let matching = transactions
            .filter { $0.payeeId == payeeId && $0.deleted == 0 && $0.type == type }
            .sorted { $0.transactionTimestamp > $1.transactionTimestamp }
        guard !matching.isEmpty else { return .empty }

        func weight(for tx: Transaction) -> Double {
            guard let date = TransactionTimestamp.parse(tx.transactionTimestamp) else { return 1.0 }
            let days = referenceDate.timeIntervalSince(date) / 86_400
            if days <= 30 { return 3.0 }
            if days <= 90 { return 2.0 }
            return 1.0
        }

        var catScores: [String: Double] = [:]
        var grpScores: [String: Double] = [:]
        var grpCounts: [String: Int] = [:]
        var amtScores: [Double: Double] = [:]
        var descScores: [String: (label: String, score: Double)] = [:]

        for tx in matching {
            let w = weight(for: tx)
            if let catId = tx.categoryId, !catId.isEmpty, catId != "null" {
                catScores[catId, default: 0] += w
            }
            if let grpId = tx.groupId, !grpId.isEmpty, grpId != "null" {
                grpScores[grpId, default: 0] += w
                grpCounts[grpId, default: 0] += 1
            }
            if tx.amount > 0 {
                amtScores[tx.amount, default: 0] += w
            }
            if let raw = tx.description?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                let key = raw.lowercased()
                if let existing = descScores[key] {
                    descScores[key] = (existing.label, existing.score + w)
                } else {
                    descScores[key] = (raw, w) // matching is sorted newest-first
                }
            }
        }

        let topCategories = catScores
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(3)
            .map(\.key)

        let topGroup: String? = grpScores
            .max(by: { $0.value < $1.value })
            .flatMap { entry in
                let count = grpCounts[entry.key] ?? 0
                return Double(count) / Double(matching.count) >= 0.5 ? entry.key : nil
            }

        let topAmounts = amtScores
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(3)
            .map(\.key)

        let topDescriptions = descScores.values
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.label < $1.label }
            .prefix(3)
            .map(\.label)

        return SmartSuggestions(
            categoryIds: Array(topCategories),
            defaultGroupId: topGroup,
            amounts: Array(topAmounts),
            descriptions: Array(topDescriptions)
        )
    }

    static func recentAmounts(forPayee payeeId: String, in transactions: [Transaction], limit: Int = 3) -> [Double] {
        var seen = Set<Double>()
        var result: [Double] = []

        let sorted = transactions
            .filter { $0.payeeId == payeeId && $0.amount > 0 && $0.deleted == 0 }
            .sorted { $0.transactionTimestamp > $1.transactionTimestamp }

        for tx in sorted where seen.insert(tx.amount).inserted {
            result.append(tx.amount)
            if result.count >= limit { break }
        }
        return result
    }

    static func recentDescriptions(forPayee payeeId: String, in transactions: [Transaction], limit: Int = 3) -> [String] {
        var seen = Set<String>()
        var result: [String] = []

        let sorted = transactions
            .filter { $0.payeeId == payeeId && $0.deleted == 0 }
            .sorted { $0.transactionTimestamp > $1.transactionTimestamp }

        for tx in sorted {
            guard let raw = tx.description?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  seen.insert(raw.lowercased()).inserted
            else { continue }
            result.append(raw)
            if result.count >= limit { break }
        }
        return result
    }

    static func smartDefaults(
        forPayee payeeId: String,
        in transactions: [Transaction]
    ) -> (categoryId: String?, groupId: String?) {
        guard let latest = transactions
            .filter({ $0.payeeId == payeeId && $0.deleted == 0 })
            .sorted(by: { $0.transactionTimestamp > $1.transactionTimestamp })
            .first
        else { return (nil, nil) }

        let cat = latest.categoryId.flatMap { $0 == "null" || $0.isEmpty ? nil : $0 }
        let grp = latest.groupId.flatMap { $0 == "null" || $0.isEmpty ? nil : $0 }
        return (cat, grp)
    }

    // MARK: - Duplicate Detection

    static func findRecentDuplicate(
        in existing: [Transaction],
        excludingId: String? = nil,
        payeeId: String?,
        amount: Double,
        type: String,
        referenceDate: Date = Date(),
        windowMinutes: Double = 5
    ) -> Transaction? {
        guard let payeeId, !payeeId.isEmpty, payeeId != "null", amount > 0 else { return nil }
        let windowSeconds = windowMinutes * 60

        return existing.first { tx in
            guard tx.deleted == 0,
                  tx.id != excludingId,
                  tx.payeeId == payeeId,
                  tx.type == type,
                  abs(tx.amount - amount) <= 0.009,
                  let txDate = TransactionTimestamp.parse(tx.transactionTimestamp)
            else { return false }
            return abs(referenceDate.timeIntervalSince(txDate)) <= windowSeconds
        }
    }

    // MARK: - Spending Pace & Smart Reminder

    static func spendingPaceLabel(spentPercent: Double, date: Date = Date(), calendar: Calendar = .current) -> String {
        let day = calendar.component(.day, from: date)
        let daysInMonth = calendar.range(of: .day, in: .month, for: date)?.count ?? 30
        let monthProgress = (Double(day) / Double(daysInMonth)) * 100
        let diff = spentPercent - monthProgress
        let status: String
        if diff > 10 {
            status = "ahead of pace"
        } else if diff < -10 {
            status = "under pace"
        } else {
            status = "on pace"
        }
        return "Day \(day)/\(daysInMonth) · \(status)"
    }

    static func smartReminderBody(spentToday: Double, itemCount: Int, remainingDailyLimit: Double) -> String {
        let itemLabel = itemCount == 1 ? "1 item" : "\(itemCount) items"
        let limitText = remainingDailyLimit >= 0
            ? "\(AppFormat.currency(remainingDailyLimit)) left in daily limit"
            : "\(AppFormat.currency(abs(remainingDailyLimit))) over daily limit"
        return "Today: \(AppFormat.currency(spentToday)) spent (\(itemLabel)) · \(limitText)"
    }
}
