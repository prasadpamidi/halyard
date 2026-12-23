import Foundation

// MARK: - ArithmeticParser

/// Works out a sum written the way people and models write one: `18% of
/// 247`, `$184.60 / 4`, `1,234 × 5`, `2(3 + 4)`.
///
/// Anything else throws. `NSExpression`, used before, raises an exception
/// Swift can't catch when it can't read its input, which ends the host app,
/// and it can call Objective-C methods the input names.
struct ArithmeticParser {
    // MARK: Lifecycle

    init(_ source: String) {
        self.chars = Array(source.lowercased())
    }

    // MARK: Internal

    static func evaluate(_ source: String) throws -> Double {
        guard source.count <= self.lengthLimit else {
            throw CalculatorToolError.evaluationFailed
        }
        var parser = ArithmeticParser(source)
        let value = try parser.expression()
        // "12 + 30 =" is a finished sum.
        _ = parser.take("=")
        parser.skipSpace()
        guard parser.index == parser.chars.count, value.isFinite else {
            throw CalculatorToolError.evaluationFailed
        }
        return value
    }

    // MARK: Private

    private struct Operand {
        var value: Double
        /// A bare percentage, as in the `10%` of `200 + 10%`.
        var isPercent = false
    }

    private static let lengthLimit = 2000
    private static let depthLimit = 64
    private static let constants = ["pi": Double.pi, "π": Double.pi, "e": M_E]

    private let chars: [Character]
    private var index = 0
    private var depth = 0
    /// In `max(1,200)` the comma separates; in `1,200` it groups digits.
    private var isInArguments = false

    private static func call(_ name: String, _ arguments: [Double]) throws -> Double {
        switch (name, arguments.count) {
        case ("min", 1...): return arguments.min() ?? 0
        case ("max", 1...): return arguments.max() ?? 0
        case ("abs", 1): return abs(arguments[0])
        case ("sqrt", 1): return arguments[0].squareRoot()
        case ("round", 1): return arguments[0].rounded()
        case ("floor", 1): return arguments[0].rounded(.down)
        case ("ceil", 1): return arguments[0].rounded(.up)
        case ("ln", 1): return log(arguments[0])
        case ("log", 1), ("log10", 1): return log10(arguments[0])
        case ("exp", 1): return exp(arguments[0])
        case ("pow", 2): return pow(arguments[0], arguments[1])
        default: throw CalculatorToolError.evaluationFailed
        }
    }

    private mutating func expression() throws -> Double {
        self.depth += 1
        defer { self.depth -= 1 }
        guard self.depth <= Self.depthLimit else {
            throw CalculatorToolError.evaluationFailed
        }
        var total = try self.term().value
        while true {
            let sign: Double
            if self.take("+") {
                sign = 1
            } else if self.take("-") || self.take("−") || self.take("–") {
                sign = -1
            } else {
                return total
            }
            let next = try self.term()
            // "200 + 10%" adds ten percent of the 200.
            total += sign * (next.isPercent ? total * next.value : next.value)
        }
    }

    private mutating func term() throws -> Operand {
        var product = try self.signed()
        while true {
            if self.peek() == "*", self.peek(1) == "*" {
                return product
            }
            if self.take("*") || self.take("×") || self.take("·") || self.takeTimes() || self.takeWord("of") {
                product = try Operand(value: product.value * self.signed().value)
            } else if self.take("/") || self.take("÷") {
                product = try Operand(value: product.value / self.signed().value)
            } else if self.take("%") {
                product = try Operand(value: product.value.truncatingRemainder(dividingBy: self.signed().value))
            } else if self.startsImpliedFactor() {
                product = try Operand(value: product.value * self.signed().value)
            } else {
                return product
            }
        }
    }

    /// Binds looser than a power: `-2 ^ 2` is -4.
    private mutating func signed() throws -> Operand {
        var sign = 1.0
        while true {
            if self.take("-") || self.take("−") {
                sign = -sign
            } else if !self.take("+") {
                break
            }
        }
        var operand = try self.power()
        operand.value *= sign
        return operand
    }

    private mutating func power() throws -> Operand {
        self.depth += 1
        defer { self.depth -= 1 }
        guard self.depth <= Self.depthLimit else {
            throw CalculatorToolError.evaluationFailed
        }
        var operand = try Operand(value: self.atom())
        if self.takePower() {
            operand = try Operand(value: pow(operand.value, self.signed().value))
        }
        if self.peek() == "%", !self.percentIsRemainder() {
            _ = self.take("%")
            operand = Operand(value: operand.value / 100, isPercent: true)
        }
        return operand
    }

    private mutating func atom() throws -> Double {
        while self.take("$") || self.take("€") || self.take("£") { }
        guard let next = self.peek() else {
            throw CalculatorToolError.evaluationFailed
        }
        if next == "(" {
            return try self.parenthesized()
        }
        if next.isASCIIDigit || next == "." {
            return try self.number()
        }
        let name = self.word()
        if let constant = Self.constants[name] {
            return constant
        }
        guard !name.isEmpty, self.peek() == "(" else {
            throw CalculatorToolError.evaluationFailed
        }
        return try Self.call(name, self.arguments())
    }

    private mutating func parenthesized() throws -> Double {
        let outer = self.isInArguments
        self.isInArguments = false
        defer { self.isInArguments = outer }
        _ = self.take("(")
        let value = try self.expression()
        guard self.take(")") else {
            throw CalculatorToolError.evaluationFailed
        }
        return value
    }

    private mutating func arguments() throws -> [Double] {
        let outer = self.isInArguments
        self.isInArguments = true
        defer { self.isInArguments = outer }
        _ = self.take("(")
        var values = try [self.expression()]
        while self.take(",") {
            try values.append(self.expression())
        }
        guard self.take(")") else {
            throw CalculatorToolError.evaluationFailed
        }
        return values
    }

    private mutating func number() throws -> Double {
        self.skipSpace()
        var text = self.digits()
        while !self.isInArguments, !text.isEmpty, self.character() == ",", self.groupFollows() {
            self.index += 1
            text += self.digits()
        }
        if self.character() == "." {
            self.index += 1
            text += "." + self.digits()
        }
        if self.character() == "e" {
            var exponent = "e"
            var offset = 1
            if let sign = self.character(1), sign == "-" || sign == "+" {
                exponent.append(sign)
                offset = 2
            }
            if self.character(offset)?.isASCIIDigit == true {
                self.index += offset
                text += exponent + self.digits()
            }
        }
        // Double(".5") is fine; "." and "1..2" are not.
        guard let value = Double(text), self.character() != "." else {
            throw CalculatorToolError.evaluationFailed
        }
        return value
    }

    private mutating func digits() -> String {
        let start = self.index
        while self.character()?.isASCIIDigit == true {
            self.index += 1
        }
        return String(self.chars[start..<self.index])
    }

    /// Whether the comma here is followed by exactly three digits.
    private func groupFollows() -> Bool {
        (1...3).allSatisfy { self.character($0)?.isASCIIDigit == true } && self.character(4)?.isASCIIDigit != true
    }

    private mutating func word() -> String {
        self.skipSpace()
        let start = self.index
        while let next = self.character(), next.isLetter || (next.isASCIIDigit && self.index > start) {
            self.index += 1
        }
        return String(self.chars[start..<self.index])
    }

    /// `10 % 3` is a remainder. `10%`, `10% * 3` and `10% of 3` are
    /// percentages.
    private func percentIsRemainder() -> Bool {
        var next = self.position() + 1
        while next < self.chars.count, self.chars[next].isWhitespace {
            next += 1
        }
        guard next < self.chars.count else {
            return false
        }
        let isOf = self.chars[next] == "o" && next + 1 < self.chars.count && self.chars[next + 1] == "f"
        let isTimes = self.chars[next] == "x"
        return self.chars[next].isASCIIDigit || self.chars[next] == "(" || self.chars[next] == "."
            || (self.chars[next].isLetter && !isOf && !isTimes)
    }

    /// `2(3 + 4)` and `2 pi`, but not `2 3`.
    private func startsImpliedFactor() -> Bool {
        guard let next = self.peek() else {
            return false
        }
        return next == "(" || next.isLetter
    }

    private mutating func takePower() -> Bool {
        if self.take("^") {
            return true
        }
        guard self.peek() == "*", self.peek(1) == "*" else {
            return false
        }
        self.index = self.position() + 2
        return true
    }

    /// `6 x 7`.
    private mutating func takeTimes() -> Bool {
        guard self.peek() == "x", self.peek(1)?.isLetter != true else {
            return false
        }
        return self.take("x")
    }

    private mutating func takeWord(_ word: String) -> Bool {
        let start = self.index
        if self.word() == word {
            return true
        }
        self.index = start
        return false
    }

    private mutating func take(_ character: Character) -> Bool {
        guard self.peek() == character else {
            return false
        }
        self.index = self.position() + 1
        return true
    }

    private mutating func skipSpace() {
        self.index = self.position()
    }

    /// The next character that isn't a space, or one after it.
    private func peek(_ offset: Int = 0) -> Character? {
        let position = self.position() + offset
        return position < self.chars.count ? self.chars[position] : nil
    }

    private func character(_ offset: Int = 0) -> Character? {
        self.index + offset < self.chars.count ? self.chars[self.index + offset] : nil
    }

    private func position() -> Int {
        var position = self.index
        while position < self.chars.count, self.chars[position].isWhitespace {
            position += 1
        }
        return position
    }
}

extension Character {
    fileprivate var isASCIIDigit: Bool {
        "0"..."9" ~= self
    }
}
