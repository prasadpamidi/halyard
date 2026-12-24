#if canImport(FoundationModels)

    import Foundation
    import FoundationModels
    import Halyard
    @testable import HalyardApple
    import HalyardTesting
    import XCTest

    // MARK: - QueryResultDeviceTests

    /// Exact answers from tool results on Apple's on-device model: how
    /// often the query tool's answer holds the right number, and what a whole turn
    /// answers with and without the query tool.
    ///
    /// Mac only, about 16 minutes: `HALYARD_STRESS_DEVICE_REPORT=<path>
    /// bundle exec fastlane harness_stress deterministic:false
    /// suite:QueryResultDeviceTests`.
    @available(iOS 26.0, macOS 26.0, *)
    final class QueryResultDeviceTests: XCTestCase {
        // MARK: Internal

        override func setUpWithError() throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["HALYARD_RUN_STRESS_DEVICE"] == "1",
                "Runs a real model; set HALYARD_RUN_STRESS_DEVICE=1"
            )
            try XCTSkipUnless(SystemLanguageModel.default.isAvailable, "Requires an available on-device model")
        }

        func testFormOnDevice() async throws {
            var lines = ["## Query form on device", ""]
            var wrong: [String: Int] = [:]
            var asked: [String: Int] = [:]
            for question in QueryFormEval.questions {
                let text = try XCTUnwrap(QueryFormEval.results[question.result])
                let form = try XCTUnwrap(TableQueryForm(
                    XCTUnwrap(ResultTables(text: text)), timeZone: QueryFormEval.timeZone
                ))
                let tool = FoundationModelsQueryResultTool(
                    timeZone: QueryFormEval.timeZone, now: { QueryFormEval.now }
                )
                let expected = try XCTUnwrap(question.expected())
                let read = tool.details(question.text)
                asked[question.split, default: 0] += 1
                do {
                    let (picked, details) = try await tool.fill(form, question: question.text, details: read)
                    let columns = tool.columns(picked: picked, question: question.text, form: form)
                    let answer = try form.answer(columns: columns, details: details)
                    // The column has to be right too: two can share a value.
                    if !columns.contains(question.query.column) || !QueryFormEval.gives(expected, in: answer) {
                        wrong[question.split, default: 0] += 1
                        lines.append("- \(question.split) \"\(question.text)\": \(columns) \(details) -> \(answer)")
                    }
                } catch {
                    // The tool then answers with every column's figures.
                    let answer = try form.answer(
                        columns: tool.columns(picked: [], question: question.text, form: form), details: read
                    )
                    wrong[question.split, default: 0] += 1
                    lines.append(
                        "- \(question.split) \"\(question.text)\": \(String(describing: error).prefix(160)); "
                            + "fallback has the number: \(QueryFormEval.gives(expected, in: answer))"
                    )
                }
            }
            for (split, count) in asked.sorted(by: { $0.key < $1.key }) {
                lines.insert("\(split): \(count - wrong[split, default: 0]) of \(count) right", at: 1)
            }
            try Self.write(lines.joined(separator: "\n"))
            for (split, count) in asked {
                XCTAssertLessThanOrEqual(wrong[split, default: 0], count / 5, "\(split)")
            }
        }

        func testWholeTurnOnDevice() async throws {
            var lines = [
                "## Whole turns on device",
                "",
                "| Question | Right number | Tool | Right | Calls | ms | Answer |",
                "| --- | --- | --- | --- | --- | --- | --- |",
            ]
            var right = [false: 0, true: 0]
            let questions = QueryFormEval.questions.filter { $0.split == "holdout" && $0.result == "health" }.prefix(12)
            for question in questions {
                let expected = try XCTUnwrap(question.expected())
                for withTool in [false, true] {
                    let started = ContinuousClock.now
                    let (answer, calls) = await Self.turn(question, withTool: withTool)
                    let isRight = QueryFormEval.gives(expected, in: answer)
                    right[withTool, default: 0] += isRight ? 1 : 0
                    let elapsed = (ContinuousClock.now - started) / .milliseconds(1)
                    let shown = answer.prefix(220).replacingOccurrences(of: "\n", with: " ")
                        .replacingOccurrences(of: "|", with: "/")
                    lines.append(
                        "| \(question.text) | \(expected) | \(withTool ? "yes" : "no") | \(isRight ? "yes" : "NO") "
                            + "| \(calls.joined(separator: ", ")) | \(Int(elapsed)) | \(shown) |"
                    )
                }
            }
            lines.insert("Without: \(right[false] ?? 0), with: \(right[true] ?? 0), of \(questions.count)", at: 1)
            try Self.write(lines.joined(separator: "\n"))
            XCTAssertGreaterThan(right[true] ?? 0, right[false] ?? 0)
        }

        // MARK: Private

        /// Returns the month of data, whatever it is asked for.
        fileprivate struct HistoryTool: GenerableTool {
            @Generable
            struct Input: Codable, Sendable {
                @Guide(description: "How many days back to read.")
                var days: Int?
            }

            typealias Output = String

            static let name = "get_health_history"
            static let description = "Get the user's daily water, food, activity, sleep, readiness and weight records."
            static var inputSchema: JSONSchema {
                .object(properties: ["days": .integer(description: "How many days back to read.")])
            }

            func call(_: Input, context _: ToolContext) async throws -> String {
                QueryFormEval.results["health"] ?? ""
            }
        }

        private static func turn(_ question: QueryFormEval.Question, withTool: Bool) async -> (String, [String]) {
            var kits = [registerFoundationModelsTool(HistoryTool())]
            if withTool {
                kits.append(registerFoundationModelsTool(FoundationModelsQueryResultTool(
                    userMessage: question.text,
                    timeZone: QueryFormEval.timeZone,
                    now: { QueryFormEval.now }
                )))
            }
            let provider = FoundationModelsProvider(typedTools: kits.map(\.factory))
            let agent = Agent(config: AgentConfig(
                provider: provider,
                tools: kits.map(\.anyTool),
                systemPrompt: "You are a concise, helpful assistant with the user's own health records at hand. "
                    + "Today is 2026-12-20.",
                contextAssembler: DefaultContextAssembler()
            ))
            var answer = ""
            var calls: [String] = []
            do {
                for try await event in agent.stream(.messages([.user(question.text)])) {
                    switch event {
                    case let .textDelta(delta):
                        answer += delta
                    case let .toolCallRequested(call):
                        let asked = call.arguments.objectValue?["question"]?.stringValue
                        calls.append(asked.map { "\(call.name)(\($0))" } ?? call.name)
                    default:
                        break
                    }
                }
                return (answer, calls)
            } catch {
                return ("ERROR \(String(describing: error).prefix(160))", calls)
            }
        }

        private static func write(_ report: String) throws {
            print("\n" + report + "\n")
            guard let path = ProcessInfo.processInfo.environment["HALYARD_STRESS_DEVICE_REPORT"] else {
                return
            }
            let existing = (try? String(contentsOfFile: path, encoding: .utf8)).map { $0 + "\n\n" } ?? ""
            try (existing + report).write(toFile: path, atomically: true, encoding: .utf8)
        }
    }

#endif
