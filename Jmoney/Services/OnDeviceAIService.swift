import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Feature-gated on-device AI service using Apple Intelligence (`FoundationModels`)
/// on supported Apple Silicon Macs (macOS 26+).
///
/// Visibility rule: Every AI UI component checks `isActive()` and hides completely
/// when unavailable or when the user's master toggle is OFF.
enum OnDeviceAIService {
    static let masterEnabledKey = "jmoney_on_device_ai_enabled"
    private static let insightCachePrefix = "jmoney_ai_insight_"

    struct ParsedQuickEntry: Sendable, Equatable {
        let amount: Double
        let type: String
        let note: String
        let categoryName: String?
        let payeeName: String?
        let date: String?
    }

    struct ParsedSearchFilters: Sendable, Equatable {
        let categoryName: String?
        let payeeName: String?
        let type: String?
        let minAmount: Double?
        let maxAmount: Double?
        let startDate: String?
        let endDate: String?
    }

    struct NearDuplicatePair: Identifiable, Equatable {
        let a: String
        let b: String
        let reason: String
        var id: String { "\(a)|\(b)" }
    }

    struct CreepingCategory: Equatable {
        let name: String
        let months: [Double] // oldest -> newest (3 months)
    }

    static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    static var providerLabel: String {
        isAvailable ? "Apple Intelligence ready" : "Unavailable"
    }

    static func isMasterEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.object(forKey: masterEnabledKey) == nil { return true }
        return defaults.bool(forKey: masterEnabledKey)
    }

    static func setMasterEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: masterEnabledKey)
    }

    static func isActive(defaults: UserDefaults = .standard) -> Bool {
        isAvailable && isMasterEnabled(defaults: defaults)
    }

    // MARK: - #1 Natural-Language Quick Entry

    static func parseQuickEntry(
        input: String,
        categories: [String],
        payees: [String],
        todayISO: String
    ) async -> ParsedQuickEntry? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isActive() {
            let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let prompt = """
            Parse this INR transaction entry: "\(trimmed)". Today is \(todayISO).
            Return ONLY valid JSON with keys: amount (number), type ("Expense" or "Income"), note (string), categoryName (one of [\(categories.prefix(40).joined(separator: ", "))] or ""), payeeName (one of [\(payees.prefix(40).joined(separator: ", "))] or ""), date (YYYY-MM-DD).
            """
            let session = LanguageModelSession(
                instructions: "Extract structured JSON only. No markdown fences. Never invent amounts."
            )
            guard let content = try? await session.respond(to: prompt).content,
                  let json = extractJSONDictionary(from: content),
                  let amount = (json["amount"] as? Double) ?? (json["amount"] as? Int).map(Double.init),
                  amount > 0
            else { return nil }

            let rawType = (json["type"] as? String) ?? "Expense"
            let note = ((json["note"] as? String) ?? trimmed).trimmingCharacters(in: .whitespacesAndNewlines)
            let cat = ((json["categoryName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let payee = ((json["payeeName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let date = ((json["date"] as? String) ?? todayISO).trimmingCharacters(in: .whitespacesAndNewlines)

            return ParsedQuickEntry(
                amount: amount,
                type: rawType == "Income" ? "Income" : "Expense",
                note: note.isEmpty ? trimmed : note,
                categoryName: cat.isEmpty ? nil : cat,
                payeeName: payee.isEmpty ? nil : payee,
                date: date.count == 10 ? date : todayISO
            )
        }
        #endif
        return nil
    }

    // MARK: - #3 Unseen Merchant -> Category Suggestion

    static func suggestCategoryForUnseen(text: String, categories: [String]) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isActive(), !categories.isEmpty {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let list = Array(Set(categories)).prefix(35).joined(separator: ", ")
            let session = LanguageModelSession(
                instructions: "Reply with ONLY the single best matching category name from the provided list."
            )
            guard let content = try? await session.respond(to: "Merchant/note: \(trimmed)\nCategories: \(list)").content else {
                return nil
            }
            let cleaned = content.trimmingCharacters(in: .whitespacesAndNewlines)
            return categories.first { $0.caseInsensitiveCompare(cleaned) == .orderedSame }
        }
        #endif
        return nil
    }

    // MARK: - #6 Home Insight + #13 EOM Forecast + #23 Creeping Spend Streak

    static func spendingInsight(
        cacheKey: String,
        summary: String,
        defaults: UserDefaults = .standard
    ) async -> String? {
        let key = insightCachePrefix + cacheKey
        if let cached = defaults.string(forKey: key), !cached.isEmpty {
            return cached
        }
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isActive() {
            let session = LanguageModelSession(
                instructions: "Using ONLY the pre-computed INR numbers provided, write 1–2 concise, practical finance insight sentences under 35 words. Do not do arithmetic."
            )
            do {
                let content = try await session.respond(to: summary).content
                let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    defaults.set(text, forKey: key)
                    return text
                }
            } catch {
                // Keep summary readable instead of hiding the card if the model refuses/errors
                return summary
            }
        }
        #endif
        return nil
    }

    // MARK: - #7 Report Recap + #16 Savings Opportunities

    static func reportRecap(summaryJSON: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isActive() {
            let session = LanguageModelSession(
                instructions: "Based ONLY on these pre-computed INR totals, write 2–3 short bullet takeaways covering the top category, biggest change, and one practical savings idea. Never recalculate totals."
            )
            return try? await session.respond(to: summaryJSON).content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #endif
        return nil
    }

    // MARK: - #8 Natural-Language Search -> Filters

    static func parseSearchFilters(
        query: String,
        categories: [String],
        payees: [String],
        todayISO: String
    ) async -> ParsedSearchFilters? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isActive() {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let prompt = """
            Convert this transaction search into JSON filters: "\(trimmed)". Today is \(todayISO).
            Categories: [\(categories.prefix(35).joined(separator: ", "))]. Payees: [\(payees.prefix(35).joined(separator: ", "))].
            Return ONLY JSON with keys: categoryName, payeeName, type ("All"/"Expense"/"Income"), minAmount (number), maxAmount (number), startDate (YYYY-MM-DD or ""), endDate (YYYY-MM-DD or "").
            """
            let session = LanguageModelSession(instructions: "Output JSON only with no markdown.")
            guard let content = try? await session.respond(to: prompt).content,
                  let json = extractJSONDictionary(from: content)
            else { return nil }

            let cat = ((json["categoryName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let payee = ((json["payeeName"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let type = ((json["type"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let minAmt = (json["minAmount"] as? Double) ?? (json["minAmount"] as? Int).map(Double.init)
            let maxAmt = (json["maxAmount"] as? Double) ?? (json["maxAmount"] as? Int).map(Double.init)
            let start = ((json["startDate"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let end = ((json["endDate"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

            return ParsedSearchFilters(
                categoryName: cat.isEmpty ? nil : cat,
                payeeName: payee.isEmpty ? nil : payee,
                type: (type == "Expense" || type == "Income") ? type : nil,
                minAmount: (minAmt ?? 0) > 0 ? minAmt : nil,
                maxAmount: (maxAmt ?? 0) > 0 ? maxAmt : nil,
                startDate: start.count == 10 ? start : nil,
                endDate: end.count == 10 ? end : nil
            )
        }
        #endif
        return nil
    }

    // MARK: - #9 Natural-Language Q&A Over Summaries

    static func askReportQuestion(question: String, summaryJSON: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isActive() {
            let session = LanguageModelSession(
                instructions: "Answer strictly using the provided pre-computed summary JSON in 1–2 concise sentences. Say if unavailable."
            )
            return try? await session.respond(to: "Summary (INR): \(summaryJSON)\n\nQuestion: \(question)").content
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #endif
        return nil
    }

    // MARK: - #20 Smart Daily Reminder Tone

    static func polishDailyReminder(baseSummary: String) async -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), isActive() {
            let session = LanguageModelSession(
                instructions: "Rewrite this daily INR expense summary into one friendly, motivating sentence under 18 words. Keep all rupee figures unchanged."
            )
            return try? await session.respond(to: baseSummary).content.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #endif
        return nil
    }

    // MARK: - Deterministic Helpers (#11, #12, #14, #23)

    static func goalFeasibility(monthlyNeeded: Double, avgMonthlyNetSavings: Double) -> (label: String, isTight: Bool)? {
        guard monthlyNeeded > 0 else { return nil }
        guard avgMonthlyNetSavings > 0 else {
            return ("Insufficient savings history to estimate pace", true)
        }
        let share = Int(((monthlyNeeded / avgMonthlyNetSavings) * 100.0).rounded())
        if share <= 35 { return ("Feasible · ~\(share)% of avg monthly savings", false) }
        if share <= 75 { return ("Stretch · ~\(share)% of avg monthly savings", false) }
        return ("Tight · ~\(share)% of avg monthly savings", true)
    }

    static func detectSpendAnomaly(amount: Double, categoryAvg90d: Double, categoryName: String) -> String? {
        guard amount > 0, categoryAvg90d > 0 else { return nil }
        let ratio = amount / categoryAvg90d
        guard ratio >= 2.2 else { return nil }
        return String(format: "Heads up: %.1f× your usual %@ average.", ratio, categoryName)
    }

    static func findNearDuplicateNames(_ names: [String]) -> [NearDuplicatePair] {
        let clean = Array(Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
        func norm(_ s: String) -> String {
            s.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        var pairs: [NearDuplicatePair] = []
        for i in 0..<clean.count {
            for j in (i + 1)..<clean.count {
                let a = clean[i]
                let b = clean[j]
                let na = norm(a)
                let nb = norm(b)
                if na == nb && a != b {
                    pairs.append(NearDuplicatePair(a: a, b: b, reason: "Same name (case/punctuation)"))
                } else if na.count >= 4 && nb.count >= 4 && (na.contains(nb) || nb.contains(na)) {
                    pairs.append(NearDuplicatePair(a: a, b: b, reason: "Similar prefix/name"))
                }
            }
        }
        return Array(pairs.prefix(12))
    }

    static func findCreepingSpendStreak(_ map: [String: [Double]]) -> CreepingCategory? {
        var best: CreepingCategory?
        var bestDelta = 0.0
        for (name, vals) in map where vals.count == 3 {
            let m1 = vals[0], m2 = vals[1], m3 = vals[2]
            if m1 > 0 && m2 > m1 && m3 > m2 {
                let delta = m3 - m1
                if delta > bestDelta {
                    bestDelta = delta
                    best = CreepingCategory(name: name, months: vals)
                }
            }
        }
        return best
    }

    private static func extractJSONDictionary(from raw: String) -> [String: Any]? {
        guard let start = raw.firstIndex(of: "{"),
              let end = raw.lastIndex(of: "}")
        else { return nil }
        let jsonString = String(raw[start...end])
        guard let data = jsonString.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
