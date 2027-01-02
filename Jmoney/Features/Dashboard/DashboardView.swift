import GRDB
import SwiftUI

/// Dashboard — the native equivalent of the React Native dashboard screen.
///
/// The RN screen is a vertical scroll of cards; on Mac the same widgets are laid
/// out on a two-column grid (net worth spanning both) so the window width is used
/// and the numbers are comparable at a glance. Every calculation comes from
/// `DashboardService`; the view only formats and arranges.
struct DashboardView: View {
    @Environment(AppState.self) private var appState
    @Environment(SessionStore.self) private var sessionStore
    @Environment(DatabaseService.self) private var database
    @Environment(PrivacyStore.self) private var privacy

    @State private var viewModel = DashboardViewModel()
    @State private var showTodaysActivity = false
    @State private var aiInsightText: String?

    var body: some View {
        ScrollView {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 16) {
                if OnDeviceAIService.isActive(), let aiInsightText, !aiInsightText.isEmpty {
                    GridRow {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("ON-DEVICE AI INSIGHT")
                                    .font(.caption2.weight(.heavy))
                                    .foregroundStyle(.secondary)
                                Text(aiInsightText)
                                    .font(.callout)
                                    .foregroundStyle(.primary)
                            }
                            Spacer()
                        }
                        .padding(14)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .gridCellColumns(2)
                    }
                }

                GridRow {
                    DailyLimitCard(dailyLimit: viewModel.dailyLimit, isLoading: viewModel.isLoading) {
                        showTodaysActivity = true
                    }
                    RemainingCard(month: viewModel.metrics.month, isLoading: viewModel.isLoading)
                }

                GridRow {
                    PayDayCard(payDay: viewModel.payDayInfo, isLoading: viewModel.isLoading) {
                        appState.selectedSection = .calendar
                    }
                    TopCategoriesCard(
                        categories: viewModel.metrics.topCategories,
                        totalExpense: viewModel.metrics.month.expense,
                        isLoading: viewModel.isLoading
                    ) {
                        appState.openReport(.summaryByCategory)
                    }
                }

                GridRow {
                    SummaryCard(
                        title: "This Month",
                        subtitle: AppFormat.monthName(viewModel.referenceDate),
                        income: viewModel.metrics.month.income,
                        expense: viewModel.metrics.month.expense,
                        previousIncome: viewModel.metrics.prevMonthComp.income,
                        previousExpense: viewModel.metrics.prevMonthComp.expense,
                        isLoading: viewModel.isLoading
                    ) {
                        appState.openReport(.monthlySummary)
                    }

                    SummaryCard(
                        title: "This Year",
                        subtitle: AppFormat.year(viewModel.referenceDate),
                        income: viewModel.metrics.year.income,
                        expense: viewModel.metrics.year.expense,
                        previousIncome: viewModel.metrics.prevYearComp.income,
                        previousExpense: viewModel.metrics.prevYearComp.expense,
                        isLoading: viewModel.isLoading
                    ) {
                        appState.openReport(.yearlySummary)
                    }
                }

                GridRow {
                    NetWorthCard(netWorth: viewModel.metrics.netWorth, isLoading: viewModel.isLoading)
                        .gridCellColumns(2)
                }
            }
            .padding(20)
        }
        .navigationTitle("Dashboard")
        .task(id: "\(sessionStore.userId ?? "")|\(viewModel.isLoading)|\(Int(viewModel.metrics.month.income))|\(Int(viewModel.metrics.month.expense))|\(appState.dataRevision)") {
            guard OnDeviceAIService.isActive(),
                  !viewModel.isLoading,
                  (viewModel.metrics.month.income > 0 || viewModel.metrics.month.expense > 0)
            else {
                if !OnDeviceAIService.isActive() { aiInsightText = nil }
                return
            }
            let dayKey = AppFormat.yearMonthDay(Date())
            let m = viewModel.metrics.month
            let prev = viewModel.metrics.prevMonthComp
            let topName = viewModel.metrics.topCategories.first?.name ?? "None"
            let topAmt = viewModel.metrics.topCategories.first?.totalAmount ?? 0
            let daysInMonth = Calendar.current.range(of: .day, in: .month, for: Date())?.count ?? 30
            let dayNum = max(1, Calendar.current.component(.day, from: Date()))
            let projected = (m.expense / Double(dayNum)) * Double(daysInMonth)
            var streakHint = ""
            if let pool = database.pool, let userId = sessionStore.userId {
                let cal = Calendar.current
                let now = Date()
                let fmt = DateFormatter()
                fmt.dateFormat = "yyyy-MM"
                let m1 = fmt.string(from: cal.date(byAdding: .month, value: -2, to: now) ?? now)
                let m2 = fmt.string(from: cal.date(byAdding: .month, value: -1, to: now) ?? now)
                let m3 = fmt.string(from: now)
                if let map = try? await pool.read({ db -> [String: [Double]] in
                    let rows = try Row.fetchAll(
                        db,
                        sql: """
                            SELECT category_name, substr(date, 1, 7) AS ym, COALESCE(SUM(amount), 0) AS total
                            FROM transactions
                            WHERE user_id = ? AND deleted = 0 AND type = 'Expense'
                              AND substr(date, 1, 7) IN (?, ?, ?) AND category_name IS NOT NULL
                            GROUP BY category_name, ym
                            """,
                        arguments: [userId, m1, m2, m3]
                    )
                    var out: [String: [Double]] = [:]
                    for row in rows {
                        guard let name = row["category_name"] as? String,
                              let ym = row["ym"] as? String else { continue }
                        let total = row["total"] as? Double ?? 0
                        var arr = out[name] ?? [0, 0, 0]
                        if ym == m1 { arr[0] = total }
                        else if ym == m2 { arr[1] = total }
                        else if ym == m3 { arr[2] = total }
                        out[name] = arr
                    }
                    return out
                }), let streak = OnDeviceAIService.findCreepingSpendStreak(map) {
                    streakHint = " Creeping spend 3M streak: \(streak.name) went ₹\(Int(streak.months[0])) -> ₹\(Int(streak.months[1])) -> ₹\(Int(streak.months[2]))."
                }
            }
            let summary = "Month income: ₹\(Int(m.income)). Month expense so far: ₹\(Int(m.expense)) (day \(dayNum)/\(daysInMonth)). Projected month expense: ₹\(Int(projected)). Last month expense: ₹\(Int(prev.expense)). Top category: \(topName) (₹\(Int(topAmt))).\(streakHint)"
            aiInsightText = await OnDeviceAIService.spendingInsight(
                cacheKey: "\(dayKey)_\(Int(m.expense))",
                summary: summary
            )
        }
        .toolbar {
            ToolbarItem {
                Button {
                    privacy.toggle()
                } label: {
                    Label(
                        privacy.isEnabled ? "Show Amounts" : "Hide Amounts",
                        systemImage: privacy.isEnabled ? "eye.slash" : "eye"
                    )
                }
                .help(privacy.isEnabled ? "Show currency amounts" : "Hide currency amounts (Privacy Mode)")
            }
            ToolbarItem {
                Button {
                    // The RN header's sync button: `syncTransactions(userId, true)`
                    // — a partial pull, not a full sync.
                    Task { await reload(refreshingFromCloud: true) }
                } label: {
                    Label("Sync Transactions", systemImage: "arrow.clockwise")
                }
                .help("Sync transactions and reload metrics")
            }
        }
        .sheet(isPresented: $showTodaysActivity) {
            TodaysActivityView(pool: database.pool, userId: sessionStore.userId)
        }
        .task(id: sessionStore.userId) {
            await reload()
            await runInitialSyncIfNeeded()
        }
        // Saving or deleting a transaction marks the data changed; refresh so the
        // widgets reflect it without the RN app's module_refreshed events.
        .onChange(of: appState.dataRevision) { _, _ in
            Task { await reload() }
        }
        .alert(
            "Couldn't load the dashboard",
            isPresented: Binding(
                get: { viewModel.errorMessage != nil },
                set: { if !$0 { viewModel.clearError() } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
    }

    private func reload(refreshingFromCloud: Bool = false) async {
        if refreshingFromCloud {
            appState.requestTransactionSync(isPartial: true)
        }
        await viewModel.load(pool: database.pool, userId: sessionStore.userId)
    }

    /// `useDashboardSync.checkSyncStatus`: run a full sync when the account has no
    /// master timestamp (a fresh install, or after Reset Data cleared it).
    ///
    /// The source additionally shows `DashboardSyncModal`; on macOS the status bar
    /// already reports each step, so a modal would only block the window during a
    /// background job. See the Phase 14 notes.
    private func runInitialSyncIfNeeded() async {
        guard sessionStore.userId != nil else { return }
        let master = SyncPreference.lastFullSyncRaw(userId: sessionStore.userId)
        guard SyncPolicy.needsFullSync(lastMasterTimestamp: master) else { return }
        appState.requestSync()
    }
}
