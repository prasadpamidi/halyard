import Halyard
import HalyardTools
import XCTest

final class CalculatorToolTests: XCTestCase {
    func testBasicArithmetic() async throws {
        let tool = CalculatorTool()
        let output = try await tool.call(
            CalculatorTool.Input(expression: "2 + 3 * 4"),
            context: ToolContext()
        )
        XCTAssertEqual(output.result, 14)
        XCTAssertEqual(output.formatted, "14")
    }

    func testParenthesesAffectPrecedence() async throws {
        let tool = CalculatorTool()
        let output = try await tool.call(
            CalculatorTool.Input(expression: "(2 + 3) * 4"),
            context: ToolContext()
        )
        XCTAssertEqual(output.result, 20)
    }

    func testDivisionProducesDouble() async throws {
        let tool = CalculatorTool()
        let output = try await tool.call(
            CalculatorTool.Input(expression: "7 / 2"),
            context: ToolContext()
        )
        XCTAssertEqual(output.result, 3.5)
    }

    func testCaretIsRewrittenToExponent() async throws {
        // The tool maps `^` → `**` so model-natural exponent syntax
        // works without authors having to know NSExpression's spelling.
        let tool = CalculatorTool()
        let output = try await tool.call(
            CalculatorTool.Input(expression: "2 ^ 10"),
            context: ToolContext()
        )
        XCTAssertEqual(output.result, 1024)
    }

    func testSqrtBuiltIn() async throws {
        let tool = CalculatorTool()
        let output = try await tool.call(
            CalculatorTool.Input(expression: "sqrt(16)"),
            context: ToolContext()
        )
        XCTAssertEqual(output.result, 4)
    }

    func testPiConstant() async throws {
        let tool = CalculatorTool()
        let output = try await tool.call(
            CalculatorTool.Input(expression: "pi * 2"),
            context: ToolContext()
        )
        XCTAssertEqual(output.result, .pi * 2, accuracy: 1e-12)
    }

    func testEmptyExpressionThrows() async {
        let tool = CalculatorTool()
        do {
            _ = try await tool.call(
                CalculatorTool.Input(expression: "   "),
                context: ToolContext()
            )
            XCTFail("expected throw")
        } catch CalculatorToolError.emptyExpression {
            // expected
        } catch {
            XCTFail("unexpected: \(error)")
        }
    }

    func testFormattedTrimsTrailingZeros() async throws {
        let tool = CalculatorTool()
        let output = try await tool.call(
            CalculatorTool.Input(expression: "100 / 4"),
            context: ToolContext()
        )
        XCTAssertEqual(output.result, 25)
        XCTAssertEqual(output.formatted, "25")
    }

    /// Apple's model wrote "18% of 247". `NSExpression` raises an exception
    /// Swift can't catch, so the host app was killed.
    func testSumsAsPeopleWriteThem() async throws {
        let sums: [(String, Double)] = [
            ("18% of 247", 44.46), ("18% * 247", 44.46), ("200 + 10%", 220), ("200 - 10%", 180), ("(5 + 5)%", 0.1),
            ("10 % 3", 1), ("$184.60 * 1.2 / 4", 55.38), ("1,234 * 5,678", 7_006_652), ("6 × 7 ÷ 2", 21), ("6 x 7", 42),
            ("2(3 + 4)", 14), ("2 pi", .pi * 2), ("12 + 30 =", 42), ("9 − 4", 5), (".5 + 1e3", 1000.5),
        ]
        for (sum, expected) in sums {
            let output = try await self.calculate(sum)
            XCTAssertEqual(output.result, expected, accuracy: 1e-9, sum)
        }
    }

    func testPrecedence() async throws {
        let sums: [(String, Double)] = [
            ("-2 ^ 2", -4), ("2 ^ 3 ^ 2", 512), ("2 ** -1", 0.5), ("10 - 4 - 3", 3), ("100 / 10 / 2", 5), ("--3", 3),
            ("2 + 3 * 4 ^ 2", 50),
        ]
        for (sum, expected) in sums {
            let output = try await self.calculate(sum)
            XCTAssertEqual(output.result, expected, accuracy: 1e-9, sum)
        }
    }

    func testFunctions() async throws {
        let sums: [(String, Double)] = [
            ("min(3, 1, 2)", 1), ("max(1,200)", 200), ("abs(-4)", 4), ("round(2.6)", 3), ("floor(2.6)", 2), ("ceil(2.1)", 3),
            ("ln(e)", 1), ("log(1000)", 3), ("SQRT(16) + 1", 5), ("pow(2, 5)", 32),
        ]
        for (sum, expected) in sums {
            let output = try await self.calculate(sum)
            XCTAssertEqual(output.result, expected, accuracy: 1e-9, sum)
        }
    }

    func testWhatIsNotASumIsAnErrorNotACrash() async {
        let notSums = [
            "total revenue", "2 +", "(2 + 3", "2 + 3)", "1 / 0", "0 / 0", "sqrt(-1)", "sqrt()", "min()", "1..2", "%", "2 = 2", "%@",
            "FUNCTION('a', 'uppercaseString')", "SELF", "9 ^ 9 ^ 9", "\"2\" + 2", "{1, 2}",
            String(repeating: "(", count: 20000), String(repeating: "-", count: 20000) + "x", String(repeating: "2^", count: 20000) + "2",
        ]
        for text in notSums {
            do {
                let output = try await self.calculate(text)
                XCTFail("\(text.prefix(40)) gave \(output.formatted)")
            } catch {}
        }
    }

    func testLargeResultsKeepEveryDigit() async throws {
        let output = try await self.calculate("1234 * 5678")
        XCTAssertEqual(output.formatted, "7006652")
        let cents = try await self.calculate("0.1 + 0.2")
        XCTAssertEqual(cents.formatted, "0.3")
    }

    private func calculate(_ expression: String) async throws -> CalculatorTool.Output {
        try await CalculatorTool().call(CalculatorTool.Input(expression: expression), context: ToolContext())
    }
}
