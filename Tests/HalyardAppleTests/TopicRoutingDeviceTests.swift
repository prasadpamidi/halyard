#if canImport(FoundationModels)

    import Foundation
    import FoundationModels
    import Halyard
    import HalyardApple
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
            let routed = await TopicRoutingEval.run(FoundationModelsTopicRouter(), name: "on-device model", on: contexts)
            let outcomes = await TopicRoutingEval.run(RuleTopicRouter(), name: "word rules", on: contexts) + routed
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
