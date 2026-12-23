import Foundation
import Halyard

// MARK: - CalculatorTool

/// Evaluates arithmetic expressions safely without letting the model
/// try to compute them itself (small models get this wrong
/// constantly). `ArithmeticParser` reads arithmetic, parentheses,
/// percentages, sqrt/abs/min/max, modulo, exponent, and `pi` / `e`,
/// the same on every platform, and throws on anything else.
///
/// **Why not let the model do math:** even GPT-4-class models get
/// long-precision arithmetic and decimal rounding wrong in
/// streaming responses. A 5-line tool that evaluates an expression
/// deterministically is more reliable than every "let's compute this
/// step by step" CoT detour.
public struct CalculatorTool: Tool {
    // MARK: Lifecycle

    public init() { }

    // MARK: Public

    public struct Input: Codable, Sendable {
        // MARK: Lifecycle

        public init(expression: String) {
            self.expression = expression
        }

        // MARK: Public

        public let expression: String
    }

    public struct Output: Codable, Sendable {
        // MARK: Lifecycle

        public init(result: Double, formatted: String) {
            self.result = result
            self.formatted = formatted
        }

        // MARK: Public

        public let result: Double
        public let formatted: String
    }

    public static let name = "calculator"
    public static let description = """
    Evaluate an arithmetic expression and return the numeric result.

    Supports +, -, *, /, parentheses, %, ^, abs(x), sqrt(x), min(a,b), \
    max(a,b), and the constants pi and e. Use this any time the user \
    asks for an exact number you'd otherwise have to compute mentally.
    """

    public static var inputSchema: JSONSchema {
        .object(
            properties: [
                "expression": .string(
                    description: "Arithmetic expression, e.g. \"(3.5 * 2) + sqrt(16)\""
                ),
            ],
            required: ["expression"]
        )
    }

    public func call(_ input: Input, context _: ToolContext) async throws -> Output {
        let cleaned = input.expression.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw CalculatorToolError.emptyExpression
        }
        let result = try ArithmeticParser.evaluate(cleaned)
        return Output(result: result, formatted: Self.format(result))
    }

    // MARK: Private

    private static func format(_ value: Double) -> String {
        // Trim trailing zeros: 42.0 → "42", 3.14000 → "3.14".
        if value.isFinite, value.rounded() == value, abs(value) < 1e16 {
            return String(format: "%.0f", value)
        }
        // Fifteen digits: 0.1 + 0.2 is 0.3, not 0.30000000000000004.
        return String(format: "%.15g", value)
    }
}

// MARK: - CalculatorToolError

public enum CalculatorToolError: LocalizedError {
    case emptyExpression
    case evaluationFailed

    // MARK: Public

    public var errorDescription: String? {
        switch self {
        case .emptyExpression: "Expression is empty."
        case .evaluationFailed: "Could not evaluate the expression."
        }
    }
}
