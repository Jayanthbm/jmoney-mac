import SwiftUI

/// Transaction editor sheet (⌘N / File > New Transaction, or editing a row).
///
/// Port of `app/add-transaction.tsx`. Behaviour preserved:
/// * the Expense/Income control is hidden when editing — the type of an existing
///   transaction cannot be changed;
/// * switching the type re-applies the default category ("general" / "salary",
///   matched case-insensitively by name);
/// * the same validation rules and messages.
///
/// Deviation: the RN screen surfaces only the *first* validation error as a toast.
/// Here every error is shown inline next to its field, which is the native macOS
/// treatment; the rules and messages are identical.
///
/// A quick-transaction template (`⌘⇧N` / the bolt button) opens this same sheet with
/// `.template`, which prefills the fields exactly as the source's `quickTransaction`
/// route param does — including the quirks: no product link, no group, no default
/// category fallback, and the date left at now.
///
/// Location tagging (Phase 18; closes the Phase 7 item): a new transaction gets
/// the source's "Include Location" row — on by default, capturing on toggle-on
/// with the last-known fallback and the progressive-accuracy ladder — and an
/// existing transaction gets the edit row + sheet (GPS update, manual
/// "lat, lng" entry, remove). The saved value follows the source's
/// `location?.latitude || null` idiom, so a literal `0` coordinate stores as NULL.
struct TransactionEditorView: View {
    @Environment(AppState.self) private var appState
    @Environment(SessionStore.self) private var sessionStore
    @Environment(DatabaseService.self) private var database
    @Environment(\.dismiss) private var dismiss

    let target: TransactionEditorTarget

    @State private var viewModel: TransactionEditorViewModel
    @State private var showAmountCalculator = false
    @State private var hoveredDescription: String?
    @State private var aiQuickText = ""
    @State private var aiQuickStatus: String?
    @State private var isParsingAI = false
    @FocusState private var amountFocused: Bool

    init(target: TransactionEditorTarget) {
        self.target = target
        let mode: TransactionEditorViewModel.Mode = target.transaction.map { .edit($0) } ?? .new
        _viewModel = State(initialValue: TransactionEditorViewModel(
            mode: mode,
            template: target.template
        ))
    }

    var body: some View {
        @Bindable var viewModel = viewModel

        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color.accentColor.opacity(0.15))
                        .frame(width: 32, height: 32)
                    Image(systemName: viewModel.isEditing ? "pencil.line" : "plus.circle.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
                
                VStack(alignment: .leading, spacing: 2) {
                    Text(viewModel.isEditing ? "Edit Transaction" : "New Transaction")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                    Text(viewModel.isEditing ? "Update transaction details" : "Add a financial record to your ledger")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            Form {
                if OnDeviceAIService.isActive(), !viewModel.isEditing {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("ON-DEVICE AI QUICK ENTRY", systemImage: "sparkles")
                                .font(.caption2.weight(.heavy))
                                .foregroundStyle(Color.accentColor)

                            HStack(spacing: 8) {
                                TextField("Quick Entry", text: $aiQuickText, prompt: Text("e.g. coffee 180 starbucks"))
                                    .labelsHidden()
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit { runAIQuickFill() }

                                Button {
                                    runAIQuickFill()
                                } label: {
                                    if isParsingAI {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Text("Fill")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(aiQuickText.trimmingCharacters(in: .whitespaces).isEmpty || isParsingAI)
                            }

                            if let aiQuickStatus {
                                Text(aiQuickStatus)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                if viewModel.typeIsEditable {
                    Picker("Type", selection: typeBinding) {
                        Text("Expense").tag("Expense")
                        Text("Income").tag("Income")
                    }
                    .pickerStyle(.segmented)
                }

                if OnDeviceAIService.isActive(),
                   viewModel.type == "Expense",
                   let cat = viewModel.selectedCategory,
                   let parsedAmt = Double(viewModel.amountText.trimmingCharacters(in: .whitespaces)),
                   parsedAmt > 0 {
                    let peers = viewModel.recentTransactions.filter {
                        $0.type == "Expense" && $0.categoryId == cat.id && $0.id != target.transaction?.id
                    }
                    if peers.count >= 3 {
                        let avg = peers.reduce(0.0) { $0 + $1.amount } / Double(peers.count)
                        if let notice = OnDeviceAIService.detectSpendAnomaly(
                            amount: parsedAmt,
                            categoryAvg90d: avg,
                            categoryName: cat.name
                        ) {
                            Label(notice, systemImage: "sparkles")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }

                DatePicker(
                    "Date & Time",
                    selection: $viewModel.date,
                    displayedComponents: [.date, .hourAndMinute]
                )

                Picker("Payee", selection: payeeBinding) {
                    Text("None").tag(String?.none)
                    ForEach(viewModel.lookups.payees) { payee in
                        Text(payee.name).tag(Optional(payee.id))
                    }
                }

                Picker("Category", selection: categoryBinding) {
                    Text("Select a category…").tag(String?.none)
                    ForEach(viewModel.categoriesForPicker) { category in
                        Text(category.name).tag(Optional(category.id))
                    }
                }
                if let message = viewModel.categoryError {
                    fieldError(message)
                }
                if viewModel.suggestedCategories.count >= 2 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            Text("Suggested:")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            ForEach(viewModel.suggestedCategories) { cat in
                                Button(cat.name) {
                                    viewModel.select(categoryId: cat.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .tint(viewModel.selectedCategoryId == cat.id ? .accentColor : nil)
                            }
                        }
                    }
                }

                Picker("Group", selection: groupBinding) {
                    Text("None").tag(String?.none)
                    ForEach(viewModel.lookups.groups) { group in
                        Text(group.name).tag(Optional(group.id))
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Amount")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("Amount", text: $viewModel.amountText, prompt: Text("0.00"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .focused($amountFocused)
                        Button {
                            showAmountCalculator = true
                        } label: {
                            Image(systemName: "plus.forwardslash.minus")
                        }
                        .buttonStyle(.bordered)
                        .help("Open calculator")
                        .popover(isPresented: $showAmountCalculator, arrowEdge: .bottom) {
                            AmountCalculatorPopover(initialValue: viewModel.amountText) { result in
                                viewModel.amountText = result
                                showAmountCalculator = false
                            } onCancel: {
                                showAmountCalculator = false
                            }
                        }
                    }
                }
                if let message = viewModel.amountError {
                    fieldError(message)
                }
                if !viewModel.recentAmountsForSelectedPayee.isEmpty {
                    HStack(spacing: 6) {
                        Text("Recent:")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        ForEach(viewModel.recentAmountsForSelectedPayee, id: \.self) { recent in
                            Button(AppFormat.currency(recent)) {
                                viewModel.amountText = recent == recent.rounded()
                                    ? String(Int(recent))
                                    : String(recent)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }
                }
                if let warning = viewModel.duplicateWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Description")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Description", text: $viewModel.descriptionText, prompt: Text("What was this for?"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                }
                if let message = viewModel.descriptionError {
                    fieldError(message)
                }
                if !viewModel.recentDescriptionsForSelectedPayee.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("Recent:")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            ForEach(viewModel.recentDescriptionsForSelectedPayee, id: \.self) { recent in
                                Button {
                                    viewModel.descriptionText = recent
                                } label: {
                                    Text(recent)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .frame(maxWidth: 140, alignment: .leading)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                                .onHover { hovering in
                                    hoveredDescription = hovering ? recent : nil
                                }
                            }
                        }
                        if let hovered = hoveredDescription {
                            Text(hovered)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("Product Link")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Product Link", text: $viewModel.productLinkText, prompt: Text("https://…"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                }

                if !viewModel.isEditing {
                    newLocationRow
                } else {
                    editLocationRow
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            if let message = viewModel.saveErrorMessage {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Glass Action Footer Bar
            HStack {
                if !viewModel.typeIsEditable {
                    Text("Type cannot be changed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(viewModel.saveButtonTitle) { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .tint(.accentColor)
                    .disabled(viewModel.isSaving)
                    .overlay(alignment: .trailing) {
                        if viewModel.isSaving {
                            ProgressView().controlSize(.small).offset(x: -6)
                        }
                    }
            }
            .padding(16)
            .background(.ultraThinMaterial)
            .overlay(
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 1),
                alignment: .top
            )
        }
        .background(.regularMaterial)
        .frame(width: 480, height: 550)
        .sheet(isPresented: $viewModel.isPresentingLocationEditor) {
            locationEditorSheet
        }
        .task(id: sessionStore.userId) {
            await viewModel.load(pool: database.pool, userId: sessionStore.userId)
            if !viewModel.isEditing { amountFocused = true }
        }
    }

    // MARK: - Location UI

    /// The source's new-mode "Include Location" row: label + source, the coords
    /// tappable through to Google Maps, and the capture toggle.
    private var newLocationRow: some View {
        LabeledContent {
            Toggle("Include", isOn: Binding(
                get: { viewModel.includeLocation },
                set: { _ in Task { await toggleLocation() } }
            ))
            .toggleStyle(.switch)
            .disabled(viewModel.isFetchingLocation)
            .labelsHidden()
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Include Location\(viewModel.locationSourceSuffix)")
                if let location = viewModel.location, viewModel.includeLocation,
                   let url = LocationGate.mapsURL(latitude: location.latitude, longitude: location.longitude) {
                    Text(LocationGate.display(location.latitude, location.longitude, digits: 4))
                        .font(.caption)
                        .foregroundStyle(.tint)
                        .monospacedDigit()
                        .onTapGesture { NSWorkspace.shared.open(url) }
                }
            }
        }
    }

    /// The edit-mode row (`TransactionLocationEditRow`): the saved pair (or "No
    /// location set") and the Edit button that opens the sheet.
    private var editLocationRow: some View {
        LabeledContent("Location") {
            HStack(spacing: 8) {
                if let location = viewModel.location {
                    Text(LocationGate.display(location.latitude, location.longitude, digits: 6))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                } else {
                    Text("No location set").foregroundStyle(.secondary)
                }
                Button("Edit…") { viewModel.presentLocationEditor() }
            }
        }
    }

    /// The `LocationEditSheet` menu, as a macOS sheet: GPS update, manual
    /// coordinates, remove.
    private var locationEditorSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Edit Location").font(.headline)
            Button {
                Task { await viewModel.updateLocationFromGPS(pool: database.pool) }
            } label: {
                Label("Update from GPS", systemImage: "location.fill")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(viewModel.isFetchingLocation)
            .overlay(alignment: .trailing) {
                if viewModel.isFetchingLocation {
                    ProgressView().controlSize(.small)
                }
            }

            Divider()

            TextField("Latitude, Longitude", text: $viewModel.manualCoordinatesText)
                .onSubmit { applyManualLocation() }
            if viewModel.manualLocationError {
                Text("Enter coordinates as \"latitude, longitude\" — two numbers.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            Button("Enter Coordinates") { applyManualLocation() }

            Divider()

            Button(role: .destructive) {
                viewModel.removeLocation()
                viewModel.isPresentingLocationEditor = false
            } label: {
                Label("Remove Location", systemImage: "location.slash")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(viewModel.location == nil)

            HStack {
                Spacer()
                Button("Done") { viewModel.isPresentingLocationEditor = false }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private func applyManualLocation() {
        if viewModel.applyManualLocation(viewModel.manualCoordinatesText) {
            viewModel.isPresentingLocationEditor = false
        }
    }

    private func toggleLocation() async {
        let wasIncluded = viewModel.includeLocation
        await viewModel.toggleLocation(on: database.pool)
        if !wasIncluded, !viewModel.includeLocation {
            appState.statusMessage = viewModel.location == nil
                ? "Permission to access location was denied"
                : "Failed to get current location. Please try again."
        }
        viewModel.isPresentingLocationEditor = false
    }

    // MARK: - Bindings

    private var typeBinding: Binding<String> {
        Binding(
            get: { viewModel.type },
            set: { viewModel.changeType(to: $0) }
        )
    }

    private var categoryBinding: Binding<String?> {
        Binding(
            get: { viewModel.selectedCategoryId.flatMap { $0.isEmpty ? nil : $0 } },
            set: { viewModel.select(categoryId: $0) }
        )
    }

    private var payeeBinding: Binding<String?> {
        Binding(
            get: { viewModel.selectedPayeeId.flatMap { $0.isEmpty ? nil : $0 } },
            set: { viewModel.select(payeeId: $0) }
        )
    }

    private var groupBinding: Binding<String?> {
        Binding(
            get: { viewModel.selectedGroupId.flatMap { $0.isEmpty ? nil : $0 } },
            set: { viewModel.select(groupId: $0) }
        )
    }

    // MARK: - Actions

    private func fieldError(_ message: String) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(.red)
    }

    private func runAIQuickFill() {
        let trimmed = aiQuickText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isParsingAI else { return }

        aiQuickStatus = nil
        let amountMatch = trimmed.range(of: #"\d+(?:\.\d{1,2})?"#, options: .regularExpression)
        let parsedAmount: Double? = amountMatch.flatMap { Double(trimmed[$0]) }.flatMap { $0 > 0 ? $0 : nil }

        // 1. Instant local extraction (<1ms, zero UI hang)
        let lower = trimmed.lowercased()
        let isIncome = lower.range(of: #"\b(salary|refund|cashback|bonus|dividend|received|income)\b"#, options: .regularExpression) != nil
        var note = trimmed
        if let amountMatch, parsedAmount != nil {
            note.removeSubrange(amountMatch)
        }

        // Extract relative date phrases and strip them from the description note
        let cal = Calendar.current
        if let range = note.range(of: #"\bday before yesterday\b"#, options: [.regularExpression, .caseInsensitive]) {
            if let d = cal.date(byAdding: .day, value: -2, to: Date()) { viewModel.date = d }
            note.removeSubrange(range)
        } else if let range = note.range(of: #"\b(\d+)\s+days?\s+ago\b"#, options: [.regularExpression, .caseInsensitive]) {
            let matchStr = String(note[range])
            if let numRange = matchStr.range(of: #"\d+"#, options: .regularExpression),
               let days = Int(matchStr[numRange]),
               let d = cal.date(byAdding: .day, value: -days, to: Date()) {
                viewModel.date = d
            }
            note.removeSubrange(range)
        } else if let range = note.range(of: #"\byesterday\b"#, options: [.regularExpression, .caseInsensitive]) {
            if let d = cal.date(byAdding: .day, value: -1, to: Date()) { viewModel.date = d }
            note.removeSubrange(range)
        } else if let range = note.range(of: #"\btoday\b"#, options: [.regularExpression, .caseInsensitive]) {
            viewModel.date = Date()
            note.removeSubrange(range)
        } else {
            viewModel.date = Date()
        }

        note = note.replacingOccurrences(of: "₹", with: "")
            .replacingOccurrences(of: ",", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        viewModel.type = isIncome ? "Income" : "Expense"
        if let amount = parsedAmount {
            viewModel.amountText = amount.rounded() == amount ? String(Int(amount)) : String(amount)
        }
        viewModel.descriptionText = note.isEmpty ? (isIncome ? "Income" : "Expense") : note

        let noteLower = note.lowercased()
        if let payeeMatch = viewModel.lookups.payees.first(where: { noteLower.contains($0.name.lowercased()) }) {
            viewModel.select(payeeId: payeeMatch.id)
            // Strip redundant "<from|at|to|via|by> <Payee>" or bare "<Payee>" from Description
            let escaped = NSRegularExpression.escapedPattern(for: payeeMatch.name)
            if let range = note.range(
                of: #"(?:\b(?:from|at|to|via|by)\s+)?"# + escaped + #"\b[,:\-\s]*"#,
                options: [.regularExpression, .caseInsensitive]
            ) {
                let cleaned = note.replacingCharacters(in: range, with: " ")
                    .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",-:;")))
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if !cleaned.isEmpty {
                    note = cleaned
                    viewModel.descriptionText = cleaned
                }
            }
        }
        if let catMatch = viewModel.lookups.categories.first(where: {
            $0.type == viewModel.type && noteLower.contains($0.name.lowercased())
        }) {
            viewModel.select(categoryId: catMatch.id)
            aiQuickText = ""
            aiQuickStatus = parsedAmount == nil
                ? "Filled details · enter an amount."
                : "Filled from quick entry."
            return
        }

        // 2. Ask on-device AI off the main thread ONLY for category when unmatched
        let candidateCategories = viewModel.lookups.categories
            .filter { $0.type == viewModel.type }
            .prefix(20)
            .map(\.name)
        let queryText = note.isEmpty ? trimmed : note
        let hadAmount = parsedAmount != nil
        isParsingAI = true
        aiQuickText = ""
        aiQuickStatus = hadAmount ? "Amount & note filled. Matching category…" : "Details filled. Matching category…"

        Task.detached {
            let suggested = await OnDeviceAIService.suggestCategoryForUnseen(
                text: queryText,
                categories: Array(candidateCategories)
            )
            await MainActor.run {
                if let suggested,
                   let match = viewModel.lookups.categories.first(where: { $0.name.caseInsensitiveCompare(suggested) == .orderedSame }) {
                    viewModel.select(categoryId: match.id)
                    aiQuickStatus = hadAmount
                        ? "Filled · suggested category: \(match.name)"
                        : "Filled · suggested category: \(match.name) (enter an amount)"
                } else {
                    aiQuickStatus = hadAmount ? "Filled amount & note." : "Filled details · enter an amount."
                }
                isParsingAI = false
            }
        }
    }

    private func save() {
        Task {
            let saved = await viewModel.save(
                pool: database.pool,
                userId: sessionStore.userId
            )
            guard saved else { return }
            appState.markDataChanged()
            appState.statusMessage = "Transaction saved."
            // The RN add-transaction screen's save handler fires
            // `syncTransactions(userId, true)` — the partial pull — fire-and-forget.
            appState.requestTransactionSync(isPartial: true)
            dismiss()
        }
    }
}
