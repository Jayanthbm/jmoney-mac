import SwiftUI

/// Compact macOS calculator popover for amount fields — port of
/// `src/components/common/AmountCalculatorModal.tsx`.
struct AmountCalculatorPopover: View {
    let initialValue: String
    let onApply: (String) -> Void
    let onCancel: () -> Void

    @State private var expression: String

    private static let rows: [[String]] = [
        ["C", "÷", "×", "⌫"],
        ["7", "8", "9", "-"],
        ["4", "5", "6", "+"],
        ["1", "2", "3", "="],
        ["0", "."],
    ]

    init(
        initialValue: String,
        onApply: @escaping (String) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.initialValue = initialValue
        self.onApply = onApply
        self.onCancel = onCancel
        _expression = State(initialValue: initialValue.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var previewValue: Double? {
        AmountCalculator.evaluate(expression)
    }

    private var previewText: String {
        guard let value = previewValue else { return expression.isEmpty ? "0" : "Invalid" }
        return AmountCalculator.format(value)
    }

    var body: some View {
        VStack(spacing: 10) {
            // Display
            VStack(alignment: .trailing, spacing: 4) {
                Text(expression.isEmpty ? " " : expression)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)

                Text(previewText)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Keypad
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(Self.rows, id: \.self) { row in
                    GridRow {
                        ForEach(row, id: \.self) { key in
                            keyButton(key)
                        }
                    }
                }
            }

            Divider()

            HStack {
                Button("Cancel", role: .cancel, action: onCancel)
                Spacer()
                Button("Use Amount") {
                    guard let value = previewValue else { return }
                    onApply(AmountCalculator.format(value))
                }
                .buttonStyle(.borderedProminent)
                .disabled(previewValue == nil)
            }
        }
        .padding(14)
        .frame(width: 248)
    }

    private func keyButton(_ key: String) -> some View {
        let isOperator = key.count == 1 && (key.first.map { AmountCalculator.operators.contains($0) } ?? false)
        let isAction = key == "C" || key == "⌫"
        let isEquals = key == "="
        let isZero = key == "0"

        return Button {
            handlePress(key)
        } label: {
            Text(key)
                .font(.system(size: 16, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity)
                .frame(height: 36)
        }
        .buttonStyle(.bordered)
        .tint(isEquals ? .accentColor : (isOperator ? .orange : (isAction ? .secondary : nil)))
        .gridCellColumns(isZero ? 2 : 1)
        .accessibilityLabel(accessibilityLabel(for: key))
    }

    private func accessibilityLabel(for key: String) -> String {
        switch key {
        case "C": return "Clear"
        case "⌫": return "Backspace"
        case "÷": return "Divide"
        case "×": return "Multiply"
        case "+": return "Add"
        case "-": return "Subtract"
        case "=": return "Equals"
        case ".": return "Decimal point"
        default: return key
        }
    }

    private func handlePress(_ key: String) {
        if key == "=" {
            if let value = previewValue {
                expression = AmountCalculator.format(value)
            }
            return
        }
        expression = AmountCalculator.apply(key: key, to: expression)
    }
}
