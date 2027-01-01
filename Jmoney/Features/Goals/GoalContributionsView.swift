import SwiftUI

/// Savings contributions sheet for a goal — native macOS port of
/// `src/components/goals/GoalContributionsModal.tsx`.
struct GoalContributionsView: View {
    @Environment(AppState.self) private var appState
    @Environment(SessionStore.self) private var sessionStore
    @Environment(DatabaseService.self) private var database
    @Environment(\.dismiss) private var dismiss

    let goalId: String
    let onEditGoal: (Goal) -> Void

    @State private var viewModel: GoalContributionsViewModel
    @State private var showCalculator = false
    @FocusState private var amountFocused: Bool

    init(goalId: String, onEditGoal: @escaping (Goal) -> Void) {
        self.goalId = goalId
        self.onEditGoal = onEditGoal
        _viewModel = State(initialValue: GoalContributionsViewModel(goalId: goalId))
    }

    private var currentGoal: Goal? {
        appState.goalsViewModel.goals.first { $0.id == goalId }
    }

    var body: some View {
        @Bindable var viewModel = viewModel

        VStack(spacing: 0) {
            header
            Divider()

            if let goal = currentGoal {
                summarySection(goal)
                    .padding(.horizontal, 20)
                    .padding(.top, 16)
                    .padding(.bottom, 12)
            }

            addContributionSection
                .padding(.horizontal, 20)
                .padding(.bottom, 12)

            if let error = viewModel.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }

            Divider()

            historySection

            Divider()

            HStack {
                if let goal = currentGoal {
                    Button {
                        onEditGoal(goal)
                    } label: {
                        Label("Edit Goal", systemImage: "pencil")
                    }
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
        }
        .frame(width: 480, height: 560)
        .task {
            await viewModel.load(pool: database.pool, userId: sessionStore.userId)
            amountFocused = true
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            goalLogo
            VStack(alignment: .leading, spacing: 2) {
                Text(currentGoal?.name ?? "Goal Contributions")
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .lineLimit(1)
                Text("Record deposits and view savings history")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var goalLogo: some View {
        if let logo = currentGoal?.logo, logo.hasPrefix("http"), let url = URL(string: logo) {
            AsyncImage(url: url) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                placeholderLogo
            }
            .frame(width: 34, height: 34)
            .clipShape(Circle())
        } else {
            placeholderLogo
        }
    }

    private var placeholderLogo: some View {
        Text("🎯")
            .font(.system(size: 16))
            .frame(width: 34, height: 34)
            .background(Circle().fill(Color(nsColor: .quaternaryLabelColor)))
    }

    // MARK: - Summary

    private func summarySection(_ goal: Goal) -> some View {
        let info = GoalService.cardInfo(goal)
        let accent: Color = info.isComplete ? .green : .accentColor

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Saved")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(AppFormat.currency(goal.currentAmount))
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.green)
                        .monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Target")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(AppFormat.currency(goal.goalAmount))
                        .font(.title3.weight(.semibold))
                        .monospacedDigit()
                }
            }
            ProgressBarView(progress: info.progress, color: accent, height: 10)
            HStack {
                Text("\(info.percentage)% Complete")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accent)
                    .monospacedDigit()
                Spacer()
                Text("\(AppFormat.currency(info.remaining)) left")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Add Form

    private var addContributionSection: some View {
        @Bindable var viewModel = viewModel

        return VStack(alignment: .leading, spacing: 8) {
            Text("Add Contribution")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                TextField("Amount", text: $viewModel.amountText, prompt: Text("₹0"))
                    .textFieldStyle(.roundedBorder)
                    .focused($amountFocused)
                    .onSubmit { add() }

                Button {
                    showCalculator = true
                } label: {
                    Image(systemName: "plus.forwardslash.minus")
                }
                .buttonStyle(.bordered)
                .help("Open calculator")
                .popover(isPresented: $showCalculator, arrowEdge: .bottom) {
                    AmountCalculatorPopover(initialValue: viewModel.amountText) { result in
                        viewModel.amountText = result
                        showCalculator = false
                    } onCancel: {
                        showCalculator = false
                    }
                }

                DatePicker("", selection: $viewModel.date, displayedComponents: [.date])
                    .labelsHidden()
                    .frame(width: 118)
            }

            HStack(spacing: 8) {
                TextField("Note (optional)", text: $viewModel.noteText, prompt: Text("e.g. Monthly saving"))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { add() }

                Button {
                    add()
                } label: {
                    if viewModel.isSaving {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Add", systemImage: "plus")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isSaving)
            }
        }
    }

    // MARK: - History

    @ViewBuilder
    private var historySection: some View {
        if viewModel.isLoading && viewModel.contributions.isEmpty {
            ProgressView("Loading history…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.contributions.isEmpty {
            ContentUnavailableView {
                Label("No Contributions Yet", systemImage: "banknote")
            } description: {
                Text("Add a savings deposit above to track your progress.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(viewModel.contributions) { item in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.note.flatMap { $0.isEmpty ? nil : $0 } ?? "Deposit")
                                .font(.body.weight(.medium))
                                .lineLimit(1)
                            Text(item.date)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }

                        Spacer()

                        Text("+\(AppFormat.currency(item.amount))")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(.green)
                            .monospacedDigit()

                        Button {
                            delete(item)
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help("Remove contribution")
                    }
                    .padding(.vertical, 2)
                }
            }
            .listStyle(.inset)
        }
    }

    // MARK: - Actions

    private func add() {
        Task {
            guard let added = await viewModel.addContribution(
                pool: database.pool,
                userId: sessionStore.userId
            ) else { return }
            appState.markDataChanged()
            let goalName = currentGoal?.name ?? "goal"
            appState.statusMessage = "Added \(AppFormat.currency(added)) to \(goalName)."
            appState.requestEntitySync(.goals)
        }
    }

    private func delete(_ item: GoalContribution) {
        Task {
            let deleted = await viewModel.deleteContribution(
                item,
                pool: database.pool,
                userId: sessionStore.userId
            )
            guard deleted else { return }
            appState.markDataChanged()
            appState.statusMessage = "Contribution removed."
            appState.requestEntitySync(.goals)
        }
    }
}
