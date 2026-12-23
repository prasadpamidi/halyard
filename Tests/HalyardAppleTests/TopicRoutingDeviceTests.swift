#if canImport(FoundationModels)

    import Foundation
    import FoundationModels
    import Halyard
    @testable import HalyardApple
    import HalyardTesting
    import XCTest

    // MARK: - TopicRoutingDeviceTests

    /// Scores `FoundationModelsTopicRouter`, and the word rules it falls
    /// back to, on `evals/topic-routing.json` (T6): messages sent after a
    /// server was used, in several languages and with typos.
    ///
    /// Mac only, about 12 minutes: `HALYARD_STRESS_DEVICE_REPORT=<path>
    /// bundle exec fastlane harness_stress deterministic:false
    /// suite:TopicRoutingDeviceTests`. Every decision is written beside the
    /// report as JSON lines. Tune on "dev" only; once the "holdout" misses
    /// have been read and acted on, move it to "dev" and write a new one.
    @available(iOS 26.0, macOS 26.0, *)
    final class TopicRoutingDeviceTests: XCTestCase {
        // MARK: Internal

        override func setUpWithError() throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["HALYARD_RUN_STRESS_DEVICE"] == "1",
                "Runs a real model; set HALYARD_RUN_STRESS_DEVICE=1"
            )
        }

        func testRouterOnDevice() async throws {
            try XCTSkipUnless(SystemLanguageModel.default.isAvailable, "Requires an available on-device model")
            let contexts = try TopicRoutingEval.load(from: Self.dataset)
            // Chats that open with "What can we do with it?" are the hard
            // ones: the variant that does best on those is scored on all.
            let openers = contexts.filter { $0.split == "dev" && $0.id.hasSuffix("what it does") }
            var outcomes = await TopicRoutingEval.run(RuleTopicRouter(), name: "word rules", on: contexts)
            var best: (name: String, router: FoundationModelsTopicRouter, cost: Int)?
            for (name, style) in Self.styles {
                let router = FoundationModelsTopicRouter(style: style)
                let scored = await TopicRoutingEval.run(router, name: "openers: \(name)", on: openers)
                outcomes += scored
                let cost = scored.filter { !$0.isRight }.reduce(0) { $0 + ($1.label == "keep" ? 2 : 1) }
                if cost < best?.cost ?? .max {
                    best = (name, router, cost)
                }
            }
            let winner = try XCTUnwrap(best)
            let routed = await TopicRoutingEval.run(winner.router, name: "all: \(winner.name)", on: contexts)
            outcomes += routed
            let report = "## Topic routing on device (T6)\n\n" + TopicRoutingEval.report(outcomes)
            print("\n" + report + "\n")
            try Self.write(report, records: outcomes)

            for split in ["dev", "holdout"] {
                for label in ["keep", "leave"] {
                    let rows = routed.filter { $0.split == split && $0.label == label }
                    let wrong = rows.filter { !$0.isRight }.count
                    XCTAssertLessThanOrEqual(
                        Double(wrong), Double(rows.count) * Self.maxWrongRate,
                        "\(split), \(label): \(wrong) of \(rows.count) wrong"
                    )
                }
            }
        }

        // MARK: Private

        /// Measured at 1 to 5% for each half and each kind of mistake.
        private static let maxWrongRate = 0.1

        private static let note = """


        The last exchange may only list what the service can do. That doesn't make a message about \
        something else service_data or follow_up. A misspelled question about the user's own name, home, \
        job or family is personal_fact when a known fact answers it: "whats my adress" is personal_fact.
        """

        private static let styles: [(String, FoundationModelsTopicRouter.Style)] = [
            ("as shipped", .init()),
            ("shorter exchange", .init(exchangeLimit: 160)),
            ("note", .init(note: TopicRoutingDeviceTests.note)),
            ("shorter exchange, note", .init(exchangeLimit: 160, note: TopicRoutingDeviceTests.note)),
        ]

        private static let dataset = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("evals/topic-routing.json")

        private static func write(_ report: String, records: [TopicRoutingEval.Outcome]) throws {
            guard let path = ProcessInfo.processInfo.environment["HALYARD_STRESS_DEVICE_REPORT"] else {
                return
            }
            let existing = (try? String(contentsOfFile: path, encoding: .utf8)).map { $0 + "\n\n" } ?? ""
            try (existing + report).write(toFile: path, atomically: true, encoding: .utf8)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let lines = try records.map { try String(bytes: encoder.encode($0), encoding: .utf8) ?? "" }
            try lines.joined(separator: "\n").write(toFile: "\(path).decisions.jsonl", atomically: true, encoding: .utf8)
        }
    }

#endif
