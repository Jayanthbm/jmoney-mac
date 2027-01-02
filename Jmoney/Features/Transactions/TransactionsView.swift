import GRDB
import SwiftUI

/// Transactions — the native equivalent of the RN transactions tab.
///
/// The mobile layout maps onto Mac as: a toolbar search field (⌘F focuses it),
/// toolbar filter buttons whose sheets become popovers, a context menu per row
/// (the RN long-press actions), and ⌫ to delete the selection (the RN swipe
/// action). The filtered net chip opens the last-5-months breakdown.
struct TransactionsView: View {
    @Environment(AppState.self) private var appState
    @Environment(SessionStore.self) private var sessionStore
    @Environment(DatabaseService.self) private var database
    @Environment(SyncService.self) private var syncService

    private var viewModel: TransactionsViewModel {
        appState.transactionsViewModel
    }
    @State private var searchText = ""
    @State private var isSearchPresented = false
    @State private var selection: Transaction.ID?
    @State private var activePopover: FilterPopover?
    @State private var showStatistics = false
    @State private var showAIFilterPopover = false
    @State private var aiFilterText = ""
    @State private var lastAIFilterQuery: String?
    @State private var isParsingAIFilter = false
    @State private var pendingDeletion: Transaction?

    private enum FilterPopover: String, Identifiable {
        case date, category, payee, group

        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if viewModel.isLoading && viewModel.page.sections.isEmpty {
                ProgressView("Loading transactions…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let message = viewModel.errorMessage, viewModel.page.sections.isEmpty {
                errorState(message)
            } else if viewModel.page.sections.isEmpty {
                emptyState
            } else {
                listContent
            }
        }
        .navigationTitle("Transactions")
        .searchable(
            text: $searchText,
            isPresented: $isSearchPresented,
            prompt: "Search transactions"
        )
        .toolbar { toolbarContent }
        .onChange(of: appState.searchRequestID) { _, _ in
            isSearchPresented = true
        }
        .onChange(of: appState.dataRevision) { _, _ in
            Task { await reload() }
        }
        .onChange(of: appState.transactionFilterRequestID) { _, _ in
            Task { await applyRequestedFilters() }
        }
        // Phase 16: Data > Sync Transactions (the toolbar button's menu twin).
        .onChange(of: appState.sectionSyncRequestID) { _, _ in
            guard appState.selectedSection == .transactions else { return }
            appState.requestTransactionSync(isPartial: true)
        }
        .task {
            // Phase 15: hand the shell state over so reloads can record the live
            // filter set for File > Export's "what's on screen" option.
            viewModel.appState = appState
            await viewModel.loadLookups(pool: database.pool, userId: sessionStore.userId)
            // A click-through from a category or payee row arrives before the first
            // load, so it is consumed here rather than in a second pass.
            if let request = appState.consumeRequestedTransactionFilters() {
                apply(request)
            }
            await reload()
            await runAutoSyncIfNeeded()
        }
        .task(id: searchText) {
            // The RN hook debounces 300 ms; the guard keeps first appearance from
            // issuing a second identical query.
            guard searchText != viewModel.filters.search else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, searchText != viewModel.filters.search else { return }
            viewModel.setSearch(searchText)
            await reload()
        }
        .alert(
            "Delete Transaction?",
            isPresented: Binding(
                get: { pendingDeletion != nil },
                set: { if !$0 { pendingDeletion = nil } }
            ),
            presenting: pendingDeletion
        ) { transaction in
            Button("Delete", role: .destructive) { delete(transaction) }
            Button("Cancel", role: .cancel) {}
        } message: { transaction in
            Text("\"\(AppFormat.currency(transaction.amount))\(transaction.description.map { " · \($0)" } ?? "")\" will be removed from your ledger.")
        }
    }

    // MARK: - List

    private var listContent: some View {
        VStack(spacing: 0) {
            if viewModel.filters.hasEntityOrDateFilter || viewModel.filters.hasSearch {
                filterSummaryBar
            }

            if let lastAIFilterQuery, !lastAIFilterQuery.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                    Text("AI search: \"\(lastAIFilterQuery)\"")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.06))
                .overlay(alignment: .bottom) {
                    Divider()
                }
            }

            GeometryReader { geometry in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 20) {
                        ForEach(viewModel.page.sections) { section in
                            VStack(alignment: .leading, spacing: 10) {
                                TransactionDayHeader(section: section)
                                    .padding(.horizontal, 4)

                                let columns = geometry.size.width >= 700
                                    ? [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
                                    : [GridItem(.flexible())]

                                LazyVGrid(columns: columns, spacing: 10) {
                                    ForEach(section.transactions) { transaction in
                                        TransactionRow(transaction: transaction)
                                            .onTapGesture(count: 2) {
                                                appState.editTransaction(transaction)
                                            }
                                            .contextMenu { rowMenu(for: transaction) }
                                    }
                                }
                            }
                        }
                    }
                    .padding(16)
                }
            }
            .onDeleteCommand { requestDeletion(for: selection) }
        }
    }

    private var filterSummaryBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle.fill")
                    .foregroundStyle(Color.accentColor)
                Text(viewModel.filterSummaryText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .accessibilityLabel("Active filters: \(viewModel.filterSummaryText)")

            Spacer(minLength: 8)

            if !viewModel.page.sections.isEmpty {
                Button {
                    showStatistics = true
                    Task {
                        await viewModel.loadStatistics(
                            pool: database.pool, userId: sessionStore.userId
                        )
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text("\(viewModel.page.totalFiltered >= 0 ? "+" : "")\(AppFormat.currency(viewModel.page.totalFiltered))")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(viewModel.page.totalFiltered >= 0 ? Color.green : Color.red)
                            .monospacedDigit()
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.thinMaterial, in: Capsule())
                }
                .buttonStyle(.borderless)
                .help("Show the last 5 months for these filters")
                .accessibilityLabel("Filtered net")
                .accessibilityValue(
                    "net \(viewModel.page.totalFiltered >= 0 ? "increased" : "decreased") \(AppFormat.currency(viewModel.page.totalFiltered))"
                )
                .popover(isPresented: $showStatistics, arrowEdge: .bottom) {
                    FilteredStatsPopover(
                        statistics: viewModel.statistics,
                        isLoading: viewModel.isLoadingStatistics
                    )
                }
            }

            Button("Clear All") {
                clearAllFilters()
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1),
            alignment: .bottom
        )
    }

    @ViewBuilder
    private func rowMenu(for transaction: Transaction) -> some View {
        Button("Edit…") { appState.editTransaction(transaction) }

        Button("Duplicate…") {
            let clone = QuickTransaction(
                id: "clone-\(transaction.id)",
                name: transaction.categoryName ?? "Duplicate",
                type: transaction.type,
                amount: transaction.amount,
                categoryId: transaction.categoryId,
                payeeId: transaction.payeeId,
                description: transaction.description,
                userId: transaction.userId,
                productLink: transaction.productLink,
                priority: 0,
                identifier: nil,
                syncStatus: 1,
                deleted: 0
            )
            appState.beginTransaction(from: clone)
        }

        Divider()

        Button("Filter by Category") {
            if let categoryId = transaction.categoryId {
                viewModel.setSelected(categoryIds: [categoryId])
                Task { await reload() }
            }
        }
        .disabled(transaction.categoryId == nil)

        Button("Filter by Payee") {
            if let payeeId = transaction.payeeId {
                viewModel.setSelected(payeeIds: [payeeId])
                Task { await reload() }
            }
        }
        .disabled(transaction.payeeId == nil)

        Divider()

        Button("Delete…", role: .destructive) { pendingDeletion = transaction }
    }

    private func requestDeletion(for id: Transaction.ID?) {
        guard let id,
              let transaction = viewModel.transactions.first(where: { $0.id == id })
        else { return }
        pendingDeletion = transaction
    }

    private func delete(_ transaction: Transaction) {
        Task {
            let deleted = await viewModel.delete(
                transaction, pool: database.pool, userId: sessionStore.userId
            )
            guard deleted else { return }
            if selection == transaction.id { selection = nil }
            appState.markDataChanged()
            appState.statusMessage = "Transaction deleted."
            // The RN transactions screen's delete handler fires
            // `syncTransactions(userId, true)` fire-and-forget.
            appState.requestTransactionSync(isPartial: true)
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup {
            if OnDeviceAIService.isActive() {
                Button {
                    showAIFilterPopover = true
                } label: {
                    Label("AI Filter", systemImage: "sparkles")
                }
                .help("Natural-language filter (e.g. food last month)")
                .popover(isPresented: $showAIFilterPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Ask AI to Filter")
                            .font(.headline)
                        TextField("e.g. food over 500 last month", text: $aiFilterText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 260)
                        HStack {
                            Spacer()
                            Button(isParsingAIFilter ? "…" : "Apply") {
                                Task {
                                    isParsingAIFilter = true
                                    defer { isParsingAIFilter = false }
                                    await applyNaturalLanguageFilter(aiFilterText)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(aiFilterText.trimmingCharacters(in: .whitespaces).isEmpty || isParsingAIFilter)
                        }
                    }
                    .padding(14)
                }
            }

            filterButton(
                .date,
                title: "Date",
                systemImage: "calendar",
                count: (viewModel.filters.startDate != nil || viewModel.filters.endDate != nil) ? 1 : 0
            ) {
                DateRangeFilterPopover(
                    startDate: viewModel.filters.startDate,
                    endDate: viewModel.filters.endDate
                ) { start, end in
                    viewModel.setDateRange(start: start, end: end)
                    Task { await reload() }
                }
            }

            filterButton(
                .category,
                title: "Category",
                systemImage: "square.grid.2x2",
                count: viewModel.filters.categoryIds.count
            ) {
                MultiSelectFilterPopover(
                    title: "Categories",
                    searchPrompt: "Search categories…",
                    items: viewModel.lookups.categories.map {
                        .init(id: $0.id, name: $0.name)
                    },
                    selection: viewModel.filters.categoryIds
                ) { selection in
                    viewModel.setSelected(categoryIds: selection)
                    Task { await reload() }
                }
            }

            filterButton(
                .payee,
                title: "Payee",
                systemImage: "person",
                count: viewModel.filters.payeeIds.count
            ) {
                MultiSelectFilterPopover(
                    title: "Payees",
                    searchPrompt: "Search payees…",
                    items: viewModel.lookups.payees.map { .init(id: $0.id, name: $0.name) },
                    selection: viewModel.filters.payeeIds
                ) { selection in
                    viewModel.setSelected(payeeIds: selection)
                    Task { await reload() }
                }
            }

            filterButton(
                .group,
                title: "Groups",
                systemImage: "folder",
                count: viewModel.filters.groupIds.count
            ) {
                MultiSelectFilterPopover(
                    title: "Groups",
                    searchPrompt: "Search groups…",
                    items: viewModel.lookups.groups.map { .init(id: $0.id, name: $0.name) },
                    selection: viewModel.filters.groupIds
                ) { selection in
                    viewModel.setSelected(groupIds: selection)
                    Task { await reload() }
                }
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            // The RN header's manual sync: `syncTransactions(userId, manual)`,
            // which is the partial pull.
            Button {
                appState.requestTransactionSync(isPartial: true)
            } label: {
                Label("Sync Transactions", systemImage: "arrow.triangle.2.circlepath")
            }
            .help("Sync Transactions")

            // The RN screen's bolt FAB, beside the add FAB.
            Button {
                appState.showQuickTransactionPicker = true
            } label: {
                Label("Quick Transaction", systemImage: "bolt")
            }
            .help("Quick Transaction (⌘⇧N)")

            Button {
                appState.beginNewTransaction()
            } label: {
                Label("New Transaction", systemImage: "plus")
            }
            .help("New Transaction (⌘N)")
        }
    }

    @ViewBuilder
    private func filterButton<Content: View>(
        _ popover: FilterPopover,
        title: String,
        systemImage: String,
        count: Int,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        Button {
            activePopover = popover
        } label: {
            Label(count > 0 ? "\(title) (\(count))" : title, systemImage: systemImage)
        }
        .help(count > 0 ? "\(title) filter — \(count) active" : "\(title) filter")
        .popover(isPresented: popoverBinding(popover), arrowEdge: .bottom) {
            content()
        }
    }

    private func popoverBinding(_ popover: FilterPopover) -> Binding<Bool> {
        Binding(
            get: { activePopover == popover },
            set: { if !$0 { activePopover = nil } }
        )
    }

    // MARK: - States

    @ViewBuilder
    private func errorState(_ message: String) -> some View {
        ContentUnavailableView {
            Label("Couldn't load transactions", systemImage: "exclamationmark.triangle")
        } description: {
            Text(message)
        } actions: {
            Button("Try Again") { Task { await reload() } }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if viewModel.filters.hasSearch {
            ContentUnavailableView {
                Label("No Results Found", systemImage: "magnifyingglass")
            } description: {
                Text("Try adjusting your filters or search query.")
            } actions: {
                Button("Clear Search") {
                    searchText = ""
                    viewModel.setSearch("")
                    Task { await reload() }
                }
            }
        } else if viewModel.filters.hasEntityOrDateFilter {
            ContentUnavailableView {
                Label("No Transactions", systemImage: "tray")
            } description: {
                Text("No transactions match the active filters.")
            } actions: {
                Button("Clear All Filters") { clearAllFilters() }
            }
        } else {
            ContentUnavailableView {
                Label("No Transactions", systemImage: "tray")
            } description: {
                Text("Start tracking your finances by adding your first transaction.")
            } actions: {
                Button("Add Transaction") { appState.beginNewTransaction() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - Actions

    private func applyNaturalLanguageFilter(_ rawQuery: String) async {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        let lower = query.lowercased()

        // Always start from a clean filter slate so prior queries don't leak in.
        viewModel.clearFilters()
        searchText = ""

        // 1. Match ONLY categories / payees / groups explicitly mentioned in the query.
        let matchedCatIds = viewModel.lookups.categories
            .filter { !$0.name.isEmpty && lower.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: $0.name.lowercased()) + #"\b"#, options: .regularExpression) != nil }
            .map(\.id)
        if !matchedCatIds.isEmpty {
            viewModel.setSelected(categoryIds: matchedCatIds)
        }

        let matchedPayeeIds = viewModel.lookups.payees
            .filter { !$0.name.isEmpty && lower.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: $0.name.lowercased()) + #"\b"#, options: .regularExpression) != nil }
            .map(\.id)
        if !matchedPayeeIds.isEmpty {
            viewModel.setSelected(payeeIds: matchedPayeeIds)
        }

        let matchedGroupIds = viewModel.lookups.groups
            .filter { !$0.name.isEmpty && lower.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: $0.name.lowercased()) + #"\b"#, options: .regularExpression) != nil }
            .map(\.id)
        if !matchedGroupIds.isEmpty {
            viewModel.setSelected(groupIds: matchedGroupIds)
        }

        // 2. Match explicit amount bounds ("over 500", "above 500", ">= 500", "under 1000", "below 1000").
        var minAmount: Double?
        var maxAmount: Double?
        if let range = lower.range(of: #"(?:over|above|more than|greater than|>=?)\s*₹?\s*(\d+(?:\.\d{1,2})?)"#, options: .regularExpression),
           let numRange = lower[range].range(of: #"\d+(?:\.\d{1,2})?"#, options: .regularExpression) {
            minAmount = Double(lower[numRange])
        }
        if let range = lower.range(of: #"(?:under|below|less than|<=?)\s*₹?\s*(\d+(?:\.\d{1,2})?)"#, options: .regularExpression),
           let numRange = lower[range].range(of: #"\d+(?:\.\d{1,2})?"#, options: .regularExpression) {
            maxAmount = Double(lower[numRange])
        }
        if minAmount != nil || maxAmount != nil {
            viewModel.setAmountRange(min: minAmount, max: maxAmount)
        }

        // 3. Match explicit date phrases ONLY — never default to today.
        let cal = Calendar.current
        let now = Date()
        let fmt = { (d: Date) in AppFormat.yearMonthDay(d) }
        if lower.contains("today") {
            let d = fmt(now)
            viewModel.setDateRange(start: d, end: d)
        } else if lower.contains("yesterday") {
            if let y = cal.date(byAdding: .day, value: -1, to: now) {
                let d = fmt(y)
                viewModel.setDateRange(start: d, end: d)
            }
        } else if lower.contains("last month") {
            if let thisMonthStart = cal.date(from: cal.dateComponents([.year, .month], from: now)),
               let lastMonthStart = cal.date(byAdding: .month, value: -1, to: thisMonthStart),
               let lastMonthEnd = cal.date(byAdding: .day, value: -1, to: thisMonthStart) {
                viewModel.setDateRange(start: fmt(lastMonthStart), end: fmt(lastMonthEnd))
            }
        } else if lower.contains("this month") {
            if let thisMonthStart = cal.date(from: cal.dateComponents([.year, .month], from: now)),
               let nextMonthStart = cal.date(byAdding: .month, value: 1, to: thisMonthStart),
               let thisMonthEnd = cal.date(byAdding: .day, value: -1, to: nextMonthStart) {
                viewModel.setDateRange(start: fmt(thisMonthStart), end: fmt(thisMonthEnd))
            }
        } else if lower.contains("last year") {
            let y = cal.component(.year, from: now) - 1
            viewModel.setDateRange(start: "\(y)-01-01", end: "\(y)-12-31")
        } else if lower.contains("this year") {
            let y = cal.component(.year, from: now)
            viewModel.setDateRange(start: "\(y)-01-01", end: "\(y)-12-31")
        } else if lower.contains("last 7 days") || lower.contains("last week") {
            if let start = cal.date(byAdding: .day, value: -7, to: now) {
                viewModel.setDateRange(start: fmt(start), end: fmt(now))
            }
        }

        // 4. Fallback: if nothing structured matched at all, use plain text search.
        if matchedCatIds.isEmpty && matchedPayeeIds.isEmpty && matchedGroupIds.isEmpty
            && minAmount == nil && maxAmount == nil
            && viewModel.filters.startDate == nil && viewModel.filters.endDate == nil {
            searchText = query
            viewModel.setSearch(query)
        }

        lastAIFilterQuery = query
        aiFilterText = ""
        showAIFilterPopover = false
        await reload()
    }

    private func reload() async {
        await viewModel.load(pool: database.pool, userId: sessionStore.userId)
    }

    /// `useTransactionSync`'s focus check, run on appearance.
    ///
    /// ⚠️ Deliberate deviation: the source calls `syncTransactions(userId, manual)`
    /// where the function's second parameter is `isPartial`, so its *automatic*
    /// path (`manual === false`) is the **force resync** — every focus of the
    /// transactions screen deletes the local ledger and re-downloads all of it.
    /// That is almost certainly an argument swap (the name and the
    /// `needsTransactionSync` gate both describe a partial pull), and reproducing
    /// it would make a screen switch cost a full re-download. The automatic path
    /// therefore performs the partial sync the code intends; the manual button
    /// above matches the source exactly. See DATA_ARCHITECTURE.md §8.
    private func runAutoSyncIfNeeded() async {
        guard let pool = database.pool, let userId = sessionStore.userId else { return }
        let remoteAhead = await syncService.needsTransactionSync(userId: userId, writer: pool)
        let lastSync = SyncPreference.lastSyncTimestamp(entity: .transactions, userId: userId)
        guard
            SyncPolicy.needsTransactionAutoSync(
                needsTransactionSync: remoteAhead,
                lastTransactionTimestamp: lastSync
            )
        else { return }
        appState.requestTransactionSync(isPartial: true)
    }

    /// Applies a filter handed over by another section (a category or payee row's
    /// click) — the macOS equivalent of the RN route's `initialSelectedCats` /
    /// `initialSelectedPayees` params. The request is consumed once, so it cannot
    /// re-apply on a later visit.
    private func applyRequestedFilters() async {
        guard let request = appState.consumeRequestedTransactionFilters() else { return }
        apply(request)
        await reload()
    }

    private func apply(_ request: AppState.TransactionFilterRequest) {
        if !request.categoryIds.isEmpty {
            viewModel.setSelected(categoryIds: request.categoryIds)
        }
        if !request.payeeIds.isEmpty {
            viewModel.setSelected(payeeIds: request.payeeIds)
        }
    }

    private func clearAllFilters() {
        viewModel.clearFilters()
        searchText = ""
        lastAIFilterQuery = nil
        Task { await reload() }
    }
}
