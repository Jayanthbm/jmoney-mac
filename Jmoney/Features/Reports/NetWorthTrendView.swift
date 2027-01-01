import Charts
import GRDB
import SwiftUI

/// Historical month-end Net Worth trend report using native Swift Charts.
struct NetWorthTrendView: View {
    @Environment(SessionStore.self) private var sessionStore
    @Environment(DatabaseService.self) private var database
    @Environment(PrivacyStore.self) private var privacy

    enum RangeOption: String, CaseIterable, Identifiable {
        case sixMonths = "6M"
        case oneYear = "1Y"
        case all = "All"

        var id: String { rawValue }
    }

    struct Point: Identifiable, Equatable {
        let ym: String
        let date: Date
        let label: String
        let monthlyNet: Double
        let balance: Double

        var id: String { ym }
    }

    @State private var range: RangeOption = .sixMonths
    @State private var allPoints: [Point] = []
    @State private var isLoading = true

    private var visiblePoints: [Point] {
        switch range {
        case .sixMonths: return Array(allPoints.suffix(6))
        case .oneYear: return Array(allPoints.suffix(12))
        case .all: return allPoints
        }
    }

    private var latestBalance: Double { visiblePoints.last?.balance ?? 0 }
    private var rangeDelta: Double {
        guard let first = visiblePoints.first, let last = visiblePoints.last else { return 0 }
        return last.balance - first.balance
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summaryCard
                chartCard
                breakdownCard
            }
            .padding(20)
        }
        .navigationTitle("Net Worth Over Time")
        .task(id: sessionStore.userId) {
            await load()
        }
    }

    private var summaryCard: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("CURRENT NET WORTH")
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(.secondary)
                Text(privacy.mask(AppFormat.currency(latestBalance)))
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(latestBalance >= 0 ? Color.green : Color.red)
                    .monospacedDigit()
                Text("\(rangeDelta >= 0 ? "+" : "")\(privacy.mask(AppFormat.currency(rangeDelta))) over \(range.rawValue)")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(rangeDelta >= 0 ? Color.green : Color.red)
                    .monospacedDigit()
            }
            Spacer()
            Picker("Range", selection: $range) {
                ForEach(RangeOption.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .frame(width: 180)
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 240)
            } else if visiblePoints.isEmpty {
                ContentUnavailableView(
                    "No Net Worth History",
                    systemImage: "chart.xyaxis.line",
                    description: Text("Add transactions to see your month-end balance over time.")
                )
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                let lineColor: Color = latestBalance >= 0 ? .green : .red
                Chart(visiblePoints) { point in
                    AreaMark(
                        x: .value("Month", point.date),
                        y: .value("Balance", point.balance)
                    )
                    .foregroundStyle(
                        LinearGradient(
                            colors: [lineColor.opacity(0.28), lineColor.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    LineMark(
                        x: .value("Month", point.date),
                        y: .value("Balance", point.balance)
                    )
                    .foregroundStyle(lineColor)
                    .lineStyle(StrokeStyle(lineWidth: 2.5))
                    PointMark(
                        x: .value("Month", point.date),
                        y: .value("Balance", point.balance)
                    )
                    .foregroundStyle(lineColor)
                }
                .chartXAxis {
                    AxisMarks(values: .automatic) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.abbreviated).year(.twoDigits))
                    }
                }
                .frame(height: 260)
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var breakdownCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Monthly Breakdown")
                .font(.headline)
            Divider()
            ForEach(Array(visiblePoints.reversed())) { point in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(point.label)
                            .font(.subheadline.weight(.semibold))
                        Text("\(point.monthlyNet >= 0 ? "+" : "")\(privacy.mask(AppFormat.currency(point.monthlyNet))) this month")
                            .font(.caption)
                            .foregroundStyle(point.monthlyNet >= 0 ? Color.green : Color.red)
                            .monospacedDigit()
                    }
                    Spacer()
                    Text(privacy.mask(AppFormat.currency(point.balance)))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(point.balance >= 0 ? Color.primary : Color.red)
                        .monospacedDigit()
                }
                .padding(.vertical, 4)
            }
        }
        .padding(16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func load() async {
        guard let userId = sessionStore.userId, let pool = database.pool else {
            isLoading = false
            return
        }
        isLoading = true
        defer { isLoading = false }

        do {
            let rows: [(ym: String, net: Double)] = try await pool.read { db in
                let rawRows = try Row.fetchAll(
                    db,
                    sql: """
                        SELECT substr(date, 1, 7) AS ym,
                               COALESCE(SUM(CASE WHEN type = 'Income' THEN amount ELSE -amount END), 0) AS net
                        FROM transactions
                        WHERE user_id = ? AND deleted = 0 AND date IS NOT NULL AND length(date) >= 7
                        GROUP BY ym
                        ORDER BY ym ASC
                        """,
                    arguments: [userId]
                )
                return rawRows.compactMap { row in
                    guard let ym = row["ym"] as? String else { return nil }
                    let net = row["net"] as? Double ?? 0
                    return (ym, net)
                }
            }

            let parser = DateFormatter()
            parser.dateFormat = "yyyy-MM"
            let labelFmt = DateFormatter()
            labelFmt.dateFormat = "MMM yyyy"

            var running = 0.0
            allPoints = rows.compactMap { row in
                running += row.net
                let date = parser.date(from: row.ym) ?? Date()
                return Point(
                    ym: row.ym,
                    date: date,
                    label: labelFmt.string(from: date),
                    monthlyNet: row.net,
                    balance: running
                )
            }
        } catch {
            allPoints = []
        }
    }
}
