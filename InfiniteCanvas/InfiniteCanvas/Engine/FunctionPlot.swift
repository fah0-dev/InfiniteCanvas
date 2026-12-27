import Foundation

/// Parses and samples functions of `x`, such as `f(x) = x^2 - 3`, `√(x+1)` or `2^x`.
enum FunctionPlot {
    typealias Function = (Double) -> Double

    /// Returns `nil` when the text is not a function this parser understands.
    static func compile(_ raw: String) -> Function? {
        var text = normalize(raw)
        if let equals = text.firstIndex(of: "=") {
            let name = String(text[..<equals])
            let isName = (name.count == 1 && name.first?.isLetter == true)
                || (name.count == 4 && name.first?.isLetter == true && name.hasSuffix("(x)"))
            guard isName else { return nil }
            text = String(text[text.index(after: equals)...])
        }
        guard !text.isEmpty, text.count <= 200 else { return nil }
        var parser = Parser(characters: Array(text))
        guard let function = parser.expression(), parser.index == parser.characters.count else { return nil }
        return function
    }

    static func normalize(_ raw: String) -> String {
        var text = raw.lowercased()
        let replacements = [
            ("جذر", "√"), ("س", "x"), ("×", "*"), ("·", "*"), ("÷", "/"), ("−", "-"), ("–", "-"),
            ("**", "^"), ("²", "^2"), ("³", "^3"), ("٫", "."), ("π", "pi"),
        ]
        for (from, to) in replacements {
            text = text.replacingOccurrences(of: from, with: to)
        }
        var result = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0660...0x0669: result += String(scalar.value - 0x0660)
            case 0x06F0...0x06F9: result += String(scalar.value - 0x06F0)
            default:
                if !scalar.properties.isWhitespace { result.unicodeScalars.append(scalar) }
            }
        }
        return result
    }

    /// Splits the curve into continuous pieces that stay inside `-range...range` on both axes.
    static func segments(of function: Function, range: Double, samples: Int = 600) -> [[(x: Double, y: Double)]] {
        var result: [[(x: Double, y: Double)]] = []
        var current: [(x: Double, y: Double)] = []
        var previous: (x: Double, y: Double)?

        func finish() {
            if current.count > 1 { result.append(current) }
            current = []
        }

        // The point where the line from `inside` to `outside` leaves the visible square.
        func edge(from inside: (x: Double, y: Double), to outside: (x: Double, y: Double)) -> (x: Double, y: Double) {
            let limit = outside.y > 0 ? range : -range
            let fraction = (limit - inside.y) / (outside.y - inside.y)
            return (inside.x + (outside.x - inside.x) * fraction, limit)
        }

        for step in 0...samples {
            let x = -range + 2 * range * Double(step) / Double(samples)
            let y = function(x)
            guard y.isFinite else {
                finish()
                previous = nil
                continue
            }
            let point = (x: x, y: y)
            let visible = abs(y) <= range
            // A very large jump is an asymptote, not part of the curve.
            let connected = previous.map { abs($0.y - y) < range * 1.5 } ?? false
            if visible {
                if current.isEmpty, connected, let previous, abs(previous.y) > range {
                    current.append(edge(from: point, to: previous))
                } else if !connected {
                    finish()
                }
                current.append(point)
            } else {
                if connected, let last = current.last {
                    current.append(edge(from: last, to: point))
                }
                finish()
            }
            previous = point
        }
        finish()
        return result
    }

    private struct Parser {
        let characters: [Character]
        var index = 0
        var openBars = 0

        var next: Character? { index < characters.count ? characters[index] : nil }

        mutating func take(_ word: String) -> Bool {
            let letters = Array(word)
            guard index + letters.count <= characters.count,
                  Array(characters[index..<(index + letters.count)]) == letters else { return false }
            index += letters.count
            return true
        }

        mutating func expression() -> Function? {
            guard var value = term() else { return nil }
            while true {
                let left = value
                if take("+") {
                    guard let right = term() else { return nil }
                    value = { left($0) + right($0) }
                } else if take("-") {
                    guard let right = term() else { return nil }
                    value = { left($0) - right($0) }
                } else {
                    return value
                }
            }
        }

        mutating func term() -> Function? {
            guard var value = unary() else { return nil }
            while true {
                let left = value
                if take("*") {
                    guard let right = unary() else { return nil }
                    value = { left($0) * right($0) }
                } else if take("/") {
                    guard let right = unary() else { return nil }
                    value = { left($0) / right($0) }
                } else if startsImplicitFactor {
                    // `2x`, `3(x+1)`, `x√x`
                    guard let right = unary() else { return nil }
                    value = { left($0) * right($0) }
                } else {
                    return value
                }
            }
        }

        var startsImplicitFactor: Bool {
            guard let next else { return false }
            if next == "|" { return openBars == 0 }
            return next.isASCII && (next.isNumber || next.isLetter) || next == "(" || next == "√" || next == "∛"
        }

        mutating func unary() -> Function? {
            if take("-") {
                guard let value = unary() else { return nil }
                return { -value($0) }
            }
            if take("+") { return unary() }
            return power()
        }

        mutating func power() -> Function? {
            guard let base = primary() else { return nil }
            guard take("^") else { return base }
            guard let exponent = unary() else { return nil }
            return { pow(base($0), exponent($0)) }
        }

        mutating func parenthesized() -> Function? {
            guard take("("), let value = expression(), take(")") else { return nil }
            return value
        }

        mutating func radicand() -> Function? {
            next == "(" ? parenthesized() : power()
        }

        mutating func primary() -> Function? {
            if take("√") {
                guard let value = radicand() else { return nil }
                return { sqrt(value($0)) }
            }
            if take("∛") {
                guard let value = radicand() else { return nil }
                return { cbrt(value($0)) }
            }
            if next == "(" { return parenthesized() }
            if take("|") {
                openBars += 1
                let value = expression()
                openBars -= 1
                guard let value, take("|") else { return nil }
                return { Swift.abs(value($0)) }
            }
            let functions: [(String, Function)] = [
                ("sqrt", { sqrt($0) }), ("cbrt", { cbrt($0) }), ("abs", { Swift.abs($0) }),
                ("exp", { exp($0) }), ("ln", { log($0) }), ("log2", { log2($0) }),
                ("log", { log10($0) }), ("sin", { sin($0) }), ("cos", { cos($0) }),
                ("tan", { tan($0) }),
            ]
            for (name, apply) in functions {
                guard take(name + "(") else { continue }
                index -= 1
                guard let value = parenthesized() else { return nil }
                return { apply(value($0)) }
            }
            if take("pi") { return { _ in Double.pi } }
            if take("e") { return { _ in M_E } }
            if take("x") { return { $0 } }

            var digits = ""
            while let next, next.isASCII, next.isNumber || next == "." {
                digits.append(next)
                index += 1
            }
            guard let number = Double(digits) else { return nil }
            return { _ in number }
        }
    }
}
