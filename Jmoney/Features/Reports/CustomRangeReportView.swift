import GRDB
import SwiftUI

/// Multi-month / Indian Financial Year / Custom date range report.
struct CustomRangeReportView: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(DatabaseService.self) private var database
    @Environment(PrivacyStore.self) private var privacy

    enum Preset: String, CaseIterable, Identifiable {
        case threeMonths = "3M"
        case sixMonths = "6M"
        case financialYear = "FY (Apr–Mar)"
        case custom = "Custom"

        var id: String { rawValue }
    }

    struct CategoryTotal: Identifiable, Equatable {
        let name: String
        let icon: String?
        let type: String
        let total: Double
        var id: String { "\(type):\(name)" }
    }

    @State private var preset: Preset = .threeMonths
    @State private var selectedType = "Expense"
    @State private var customStart: Date = Calendar.current.date(byAdding: .month, value: -2, to: Date()) ?? Date()
    @State private var customEnd: Date = Date()
    @State private var rows: [CategoryTotal] = []
    @State private var isLoading = true
    @State private var aiRecap: String?
    @State private var aiQuestion = ""
    @State private var aiAnswer: String?
    @State private var isAskingAI = false

    private var dateRange: (start: Date, end: Date) {
        let cal = Calendar.current
        let today = Date()
        switch preset {
        case .threeMonths:
            let start = cal.date(byAdding: .month, value: -2, to: startOfMonth(today, cal: cal)) ?? today
            return (start, endOfMonth(today, cal: cal))
        case .sixMonths:
            let start = cal.date(byAdding: .month, value: -5, to: startOfMonth(today, cal: cal)) ?? today
            return (start, endOfMonth(today, cal: cal))
        case .financialYear:
            let comp = cal.dateComponents([.year, .month], from: today)
            let year = (comp.month ?? 1) >= 4 ? (comp.year ?? 2026) : (comp.year ?? 2026) - 1
            let start = cal.date(from: DateComponents(year: year, month: 4, day: 1)) ?? today
            let end = cal.date(from: DateComponents(year: year + 1, month: 3, day: 31)) ?? today
            return (start, end)
        case .custom:
            return customStart <= customEnd ? (customStart, customEnd) : (customEnd, customStart)
        }
    }

    private var startStr: String { AppFormat.yearMonthDay(dateRange.start) }
    private var endStr: String { AppFormat.yearMonthDay(dateRange.end) }

    private var income: Double { rows.filter { $0.type == "Income" }.reduce(0) { $0 + $1.total } }
    private var expense: Double { rows.filter { $0.type != "Income" }.reduce(0) { $0 + $1.total } }
    private var net: Double { income - expense }
    private var activeRows: [CategoryTotal] {
        rows.filter { $0.type == selectedType }.sorted { $0.total > $1.total }
    }
    private var activeTotal: Double { selectedType == "Income" ? income : expense }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                controlsCard
                summaryGrid
                if OnDeviceAIService.isActive(), !rows.isEmpty {
                    aiReportCard
                }
                breakdownCard
            }
            .padding(20)
        }
        .navigationTitle("Custom Range Summary")
        .task(id: "\(sessionStore.userId ?? "")|\(startStr)|\(endStr)") {
            await load()
        }
    }

    private var controlsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Range", selection: $preset) {
                    ForEach(Preset.allCases) { p in
                        Text(p.rawValue).tag(p)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()

                Spacer()

                Text("\(startStr) – \(endStr)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if preset == .custom {
                HStack(spacing: 16) {
                    DatePicker("Start Date", selection: $customStart, displayedComponents: .date)
                    DatePicker("End Date", selection: $customEnd, displayedComponents: .date)
                }
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var summaryGrid: some View {
        HStack(spacing: 14) {
            summaryBox(title: "INCOME", value: income, color: .green)
            summaryBox(title: "EXPENSE", value: expense, color: .red)
            summaryBox(title: net >= 0 ? "NET SAVED" : "DEFICIT", value: net, color: net >= 0 ? .green : .red, signed: true)
        }
    }

    private func summaryBox(title: String, value: Double, color: Color, signed: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption2.weight(.heavy))
                .foregroundStyle(.secondary)
            Text("\(signed && value >= 0 ? "+" : "")\(privacy.mask(AppFormat.currency(value)))")
                .font(.title2.weight(.bold))
                .foregroundStyle(color)
                .monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var aiReportCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("On-Device AI Recap & Q&A", systemImage: "sparkles")
                    .font(.subheadline.weight(.bold))
                Spacer()
                Button(aiRecap == nil ? "Generate Recap" : "Refresh Recap") {
                    Task {
                        isAskingAI = true
                        defer { isAskingAI = false }
                        let top = activeRows.prefix(5).map { "\($0.name): ₹\(Int($0.total))" }.joined(separator: ", ")
                        let summaryJSON = "{\"range\":\"\(startStr) to \(endStr)\",\"income\":\(Int(income)),\"expense\":\(Int(expense)),\"net\":\(Int(net)),\"topCategories\":\"\(top)\"}"
                        aiRecap = await OnDeviceAIService.reportRecap(summaryJSON: summaryJSON)
                    }
                }
                .buttonStyle(.bordered)
                .disabled(isAskingAI)
            }

            if let aiRecap {
                Text(aiRecap)
                    .font(.callout)
                    .foregroundStyle(.primary)
            }

            HStack(spacing: 8) {
                TextField("Ask about this report (e.g. Which category is highest?)…", text: $aiQuestion)
                    .textFieldStyle(.roundedBorder)
                Button("Ask") {
                    Task {
                        isAskingAI = true
                        defer { isAskingAI = false }
                        let top = activeRows.prefix(8).map { "\($0.name): ₹\(Int($0.total))" }.joined(separator: ", ")
                        let summaryJSON = "{\"range\":\"\(startStr) to \(endStr)\",\"income\":\(Int(income)),\"expense\":\(Int(expense)),\"net\":\(Int(net)),\"topCategories\":\"\(top)\"}"
                        aiAnswer = await OnDeviceAIService.askReportQuestion(question: aiQuestion, summaryJSON: summaryJSON)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(aiQuestion.trimmingCharacters(in: .whitespaces).isEmpty || isAskingAI)
            }

            if let aiAnswer {
                Text(aiAnswer)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var breakdownCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(selectedType) by Category")
                    .font(.headline)
                Spacer()
                Picker("Type", selection: $selectedType) {
                    Text("Expense").tag("Expense")
                    Text("Income").tag("Income")
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Divider()

            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else if activeRows.isEmpty {
                ContentUnavailableView(
                    "No \(selectedType) Transactions",
                    systemImage: "calendar.badge.exclamationmark",
                    description: Text("No \(selectedType.lowercased()) entries found between \(startStr) and \(endStr).")
                )
            } else {
                let barColor: Color = selectedType == "Income" ? .green : .red
                ForEach(activeRows) { item in
                    let pct = activeTotal > 0 ? (item.total / activeTotal) : 0
                    HStack(spacing: 12) {
                        Image(systemName: CategoryIcon.symbolName(for: item.icon))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 32, height: 32)
                            .background(Color.accentColor.opacity(0.14), in: Circle())

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(item.name)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(privacy.mask(AppFormat.currency(item.total)))
                                    .font(.subheadline.weight(.bold))
                                    .foregroundStyle(barColor)
                                    .monospacedDigit()
                                Text("\(Int((pct * 100).rounded()))%")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .frame(width: 38, alignment: .trailing)
                            }
                            ProgressBarView(progress: pct, color: barColor, height: 7)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func startOfMonth(_ date: Date, cal: Calendar) -> Date {
        let comp = cal.dateComponents([.year, .month], from: date)
        return cal.date(from: comp) ?? date
    }

    private func endOfMonth(_ date: Date, cal: Calendar) -> Date {
        let start = startOfMonth(date, cal: cal)
        return cal.date(byAdding: DateComponents(month: 1, day: -1), to: start) ?? date
    }

    private func load() async {
        guard let userId = sessionStore.userId, let pool = database.pool else {
            isLoading = false
            return
        }
        isLoading = true
        defer { isLoading = false }

        do {
            rows = try await pool.read { db in
                let raw = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT COALESCE(category_name, 'Uncategorized') AS category_name,
                               MAX(category_app_icon) AS category_app_icon,
                               type,
                               COALESCE(SUM(amount), 0) AS total
                        FROM transactions
                        WHERE user_id = ? AND deleted = 0 AND date >= ? AND date <= ?
                        GROUP BY category_name, type
                        ORDER BY total DESC
                        """,
                    arguments: [userId, startStr, endStr]
                )
                return raw.compactMap { row in
                    let name = row["category_name"] as? String ?? "Uncategorized"
                    let icon = row["category_app_icon"] as? String
                    let type = row["type"] as? String ?? "Expense"
                    let total = row["total"] as? Double ?? 0
                    return CategoryTotal(name: name, icon: icon, type: type, total: total)
                }
            }
        } catch {
            rows = []
        }
    }
}
