import Foundation

/// Safe arithmetic expression evaluator for amount fields — port of
/// `src/components/common/AmountCalculatorModal.tsx` (no `eval`, standard
/// operator precedence for `×`/`÷` over `+`/`-`, drops trailing operators for
/// live preview).
enum AmountCalculator {
    static let operators: Set<Character> = ["+", "-", "×", "÷"]

    private enum Token {
        case number(Double)
        case op(Character)
    }

    static func evaluate(_ raw: String) -> Double? {
        let expr = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expr.isEmpty else { return nil }

        let normalized = expr
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")

        var tokens: [Token] = []
        let chars = Array(normalized)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == " " {
                i += 1
                continue
            }
            if (ch >= "0" && ch <= "9") || ch == "." {
                var numStr = ""
                while i < chars.count && ((chars[i] >= "0" && chars[i] <= "9") || chars[i] == ".") {
                    numStr.append(chars[i])
                    i += 1
                }
                guard let value = Double(numStr), value.isFinite else { return nil }
                tokens.append(.number(value))
                continue
            }
            if ch == "+" || ch == "-" || ch == "*" || ch == "/" {
                tokens.append(.op(ch))
                i += 1
                continue
            }
            return nil
        }

        // Drop trailing operators for live preview while typing.
        while case .op = tokens.last {
            tokens.removeLast()
        }
        guard !tokens.isEmpty else { return nil }

        // Handle leading unary minus and unary minus after binary operators (e.g. 5 * -2).
        var normalizedTokens: [Token] = []
        var idx = 0
        while idx < tokens.count {
            if case .op("-") = tokens[idx],
               (idx == 0 || { if case .op = tokens[idx - 1] { return true }; return false }()),
               idx + 1 < tokens.count,
               case .number(let n) = tokens[idx + 1] {
                normalizedTokens.append(.number(-n))
                idx += 2
                continue
            }
            normalizedTokens.append(tokens[idx])
            idx += 1
        }
        tokens = normalizedTokens
        guard !tokens.isEmpty else { return nil }
        if case .op = tokens[0] { return nil }

        // Pass 1: * and /
        var pass1: [Token] = [tokens[0]]
        var j = 1
        while j < tokens.count {
            guard j + 1 < tokens.count,
                  case .op(let op) = tokens[j],
                  case .number(let rhs) = tokens[j + 1]
            else { return nil }

            if op == "*" || op == "/" {
                guard case .number(let lhs) = pass1.removeLast() else { return nil }
                if op == "/" && rhs == 0 { return nil }
                pass1.append(.number(op == "*" ? lhs * rhs : lhs / rhs))
            } else {
                pass1.append(.op(op))
                pass1.append(.number(rhs))
            }
            j += 2
        }

        // Pass 2: + and -
        guard case .number(var result) = pass1[0] else { return nil }
        var k = 1
        while k < pass1.count {
            guard k + 1 < pass1.count,
                  case .op(let op) = pass1[k],
                  case .number(let rhs) = pass1[k + 1]
            else { return nil }
            result = op == "+" ? result + rhs : result - rhs
            k += 2
        }

        return result.isFinite ? result : nil
    }

    static func format(_ value: Double) -> String {
        let rounded = (value * 100).rounded() / 100
        if rounded == rounded.rounded(), rounded.magnitude < 1e15 {
            return String(Int(rounded))
        }
        return String(rounded)
    }

    /// Appends a keypad key to the current expression, matching the RN modal's
    /// rules (replacing consecutive operators, preventing multiple decimals in
    /// the current number segment).
    static func apply(key: String, to expression: String) -> String {
        switch key {
        case "C":
            return ""
        case "⌫":
            return expression.isEmpty ? "" : String(expression.dropLast())
        case ".":
            let segments = expression.split(
                omittingEmptySubsequences: false,
                whereSeparator: { operators.contains($0) }
            )
            let currentSegment = segments.last.map(String.init) ?? ""
            if currentSegment.contains(".") { return expression }
            if expression.isEmpty || (expression.last.map { operators.contains($0) } ?? false) {
                return expression + "0."
            }
            return expression + "."
        default:
            if key.count == 1, let ch = key.first, operators.contains(ch) {
                if expression.isEmpty {
                    return ch == "-" ? "-" : ""
                }
                if let last = expression.last, operators.contains(last) {
                    return String(expression.dropLast()) + key
                }
            }
            return expression + key
        }
    }
}
