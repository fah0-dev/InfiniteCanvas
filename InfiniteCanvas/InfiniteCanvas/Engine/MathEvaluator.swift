import Foundation

/// Evaluates arithmetic and financial expressions written in English or Arabic-Indic digits
/// (`+`, `-`, `*`, `×`, `/`, `÷`, `%`, `^`, parentheses and thousand separators).
enum MathEvaluator {
    /// Evaluates a pure arithmetic expression such as `"(18,000 - 6,500) / 18,000 * 100"` or `"٤٥٠٠ * ١٢"`.
    static func evaluate(_ raw: String) -> Double? {
        let normalized = normalize(raw)
        guard !normalized.isEmpty else { return nil }
        var parser = Parser(normalized)
        guard let value = parser.parseExpression(),
              parser.isAtEnd,
              value.isFinite else {
            return nil
        }
        return value
    }

    /// Formats a calculated number cleanly (up to 2 decimal places, thousand separators, no trailing `.00`).
    static func format(_ value: Double) -> String {
        guard value.isFinite else { return "" }
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = abs(value - value.rounded()) < 1e-9 ? 0 : 2
        return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    /// Completes any line ending with `=` (e.g. `"Rent: 4500 * 12 ="` -> `"Rent: 4500 * 12 = 54,000"`).
    /// Also updates an already-solved `"expr = oldAnswer"` if the user changed `expr` and left `=` at the end.
    static func resolveEquations(in text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var changed = false
        let updated = lines.map { line -> String in
            let trimmedRight = line.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            guard trimmedRight.hasSuffix("=") || trimmedRight.hasSuffix("＝") else { return line }
            let withoutEquals = String(trimmedRight.dropLast())
            guard let exprSlice = extractTrailingExpression(from: withoutEquals),
                  let value = evaluate(exprSlice),
                  containsOperator(exprSlice) else {
                return line
            }
            changed = true
            return "\(trimmedRight) \(format(value))"
        }
        return changed ? updated.joined(separator: "\n") : text
    }

    /// Extracts and evaluates an expression recognized from handwriting (with or without a trailing `=`).
    static func evaluateHandwriting(_ recognized: String) -> (expression: String, formattedResult: String, value: Double)? {
        for rawLine in recognized.components(separatedBy: .newlines) {
            var cleaned = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if cleaned.hasSuffix("=") || cleaned.hasSuffix("＝") {
                cleaned = String(cleaned.dropLast()).trimmingCharacters(in: .whitespaces)
            } else if let eqIndex = cleaned.firstIndex(of: "=") {
                cleaned = String(cleaned[..<eqIndex]).trimmingCharacters(in: .whitespaces)
            }
            if let slice = extractTrailingExpression(from: cleaned),
               containsOperator(slice),
               let value = evaluate(slice) {
                return (slice.trimmingCharacters(in: .whitespaces), format(value), value)
            }
        }
        return nil
    }

    // MARK: Normalization

    private static func normalize(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count)
        let scalars = Array(input.unicodeScalars)
        for index in scalars.indices {
            let scalar = scalars[index]
            switch scalar.value {
            // Arabic-Indic digits ٠..٩
            case 0x0660...0x0669:
                if let ascii = UnicodeScalar(0x30 + (scalar.value - 0x0660)) { out.append(Character(ascii)) }
            // Extended Arabic-Indic digits ۰..۹
            case 0x06F0...0x06F9:
                if let ascii = UnicodeScalar(0x30 + (scalar.value - 0x06F0)) { out.append(Character(ascii)) }
            case 0x066B: // Arabic decimal separator ٫
                out.append(".")
            case 0x066C, 0x060C, 0x002C, 0x005F: // Thousand separators (٬ ، , _)
                continue
            case 0x00D7, 0x2715, 0x22C5: // × ✕ ⋅
                out.append("*")
            case 0x00F7, 0x2215: // ÷ ∕
                out.append("/")
            case 0x2212, 0x2013, 0x2014: // − – —
                out.append("-")
            case 0x066A: // Arabic percent ٪
                out.append("%")
            default:
                let ch = Character(scalar)
                if ch == "x" || ch == "X" {
                    // Treat `x` between numbers/spaces as multiplication (common in OCR).
                    let prevIsMath = index > 0 && isDigitOrClose(scalars[index - 1])
                    let nextIsMath = index + 1 < scalars.count && isDigitOrOpen(scalars[index + 1])
                    if prevIsMath || nextIsMath {
                        out.append("*")
                        continue
                    }
                }
                if !ch.isWhitespace {
                    out.append(ch)
                }
            }
        }
        return out
    }

    private static func isDigitOrClose(_ s: UnicodeScalar) -> Bool {
        CharacterSet.decimalDigits.contains(s) || s == ")" || s == " "
    }

    private static func isDigitOrOpen(_ s: UnicodeScalar) -> Bool {
        CharacterSet.decimalDigits.contains(s) || s == "(" || s == " "
    }

    private static func containsOperator(_ text: String) -> Bool {
        let norm = normalize(text)
        // Must have an operator after the first character (so a plain negative number `-5=` doesn't trigger).
        return norm.dropFirst().contains { "+-*/^%".contains($0) }
    }

    private static func extractTrailingExpression(from line: String) -> String? {
        // Walk backwards from the end collecting valid math characters so labels like `"Total: 120 + 80"` work.
        let allowed = CharacterSet(charactersIn: "0123456789٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹.,٫٬،+-*×✕/÷−–%^()xX ")
        var scalars = Array(line.unicodeScalars)
        while let last = scalars.last, CharacterSet.whitespaces.contains(last) {
            scalars.removeLast()
        }
        var start = scalars.count
        while start > 0, allowed.contains(scalars[start - 1]) {
            start -= 1
        }
        let candidate = String(String.UnicodeScalarView(scalars[start...])).trimmingCharacters(in: .whitespaces)
        return candidate.isEmpty ? nil : candidate
    }

    // MARK: Recursive-descent parser

    private struct Parser {
        private let chars: [Character]
        private var index = 0

        init(_ text: String) {
            self.chars = Array(text)
        }

        var isAtEnd: Bool { index >= chars.count }

        mutating func parseExpression() -> Double? {
            guard var lhs = parseTerm() else { return nil }
            while index < chars.count {
                let op = chars[index]
                guard op == "+" || op == "-" else { break }
                index += 1
                guard let rhs = parseTerm(relativeTo: lhs) else { return nil }
                lhs = op == "+" ? lhs + rhs : lhs - rhs
            }
            return lhs
        }

        private mutating func parseTerm(relativeTo subtotal: Double? = nil) -> Double? {
            guard var lhs = parsePower() else { return nil }
            // parsePower already divided by 100. Only standalone percentages
            // after + or - are relative to the running subtotal.
            if let subtotal, index > 0, chars[index - 1] == "%",
               index == chars.count || "+-)".contains(chars[index]) {
                lhs *= subtotal
            }
            while index < chars.count {
                let op = chars[index]
                guard op == "*" || op == "/" else { break }
                index += 1
                guard let rhs = parsePower() else { return nil }
                if op == "/" {
                    guard rhs != 0 else { return nil }
                    lhs /= rhs
                } else {
                    lhs *= rhs
                }
            }
            return lhs
        }

        private mutating func parsePower() -> Double? {
            guard var base = parseUnary() else { return nil }
            while index < chars.count, chars[index] == "%" {
                index += 1
                base /= 100
            }
            if index < chars.count, chars[index] == "^" {
                index += 1
                guard let exponent = parsePower() else { return nil }
                base = pow(base, exponent)
            }
            return base
        }

        private mutating func parseUnary() -> Double? {
            guard index < chars.count else { return nil }
            if chars[index] == "+" {
                index += 1
                return parseUnary()
            }
            if chars[index] == "-" {
                index += 1
                guard let val = parseUnary() else { return nil }
                return -val
            }
            return parsePrimary()
        }

        private mutating func parsePrimary() -> Double? {
            guard index < chars.count else { return nil }
            if chars[index] == "(" {
                index += 1
                guard let inner = parseExpression(), index < chars.count, chars[index] == ")" else {
                    return nil
                }
                index += 1
                return inner
            }
            let start = index
            var dotCount = 0
            while index < chars.count {
                let ch = chars[index]
                if ch.isASCII && ch.isNumber {
                    index += 1
                } else if ch == "." {
                    dotCount += 1
                    if dotCount > 1 { return nil }
                    index += 1
                } else {
                    break
                }
            }
            guard index > start else { return nil }
            return Double(String(chars[start..<index]))
        }
    }
}
