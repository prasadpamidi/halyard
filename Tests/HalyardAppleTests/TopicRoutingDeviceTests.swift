#if canImport(FoundationModels)

    import Foundation
    import FoundationModels
    import Halyard
    import HalyardApple
    import HalyardTesting
    import XCTest

    // MARK: - TopicRoutingDeviceTests

    /// Scores the ways to decide whether a message still belongs to the
    /// server used before it (T6) on `evals/topic-routing.json`: the word
    /// rules, and Apple's on-device model answering one closed question.
    /// Also writes Apple's sentence-embedding similarities for the same
    /// messages, so a cut-off for matching by meaning can be chosen on the
    /// "dev" half and checked on the held-out half.
    ///
    /// Mac only: `HALYARD_STRESS_DEVICE_REPORT=<path> bundle exec fastlane
    /// harness_stress deterministic:false suite:TopicRoutingDeviceTests`.
    /// Every decision is written beside the report as JSON lines.
    @available(iOS 26.0, macOS 26.0, *)
    final class TopicRoutingDeviceTests: XCTestCase {
        // MARK: Internal

        override func setUpWithError() throws {
            try XCTSkipUnless(
                ProcessInfo.processInfo.environment["HALYARD_RUN_STRESS_DEVICE"] == "1",
                "Runs a real model; set HALYARD_RUN_STRESS_DEVICE=1"
            )
        }

        func testRoutersOnDevice() async throws {
            try XCTSkipUnless(SystemLanguageModel.default.isAvailable, "Requires an available on-device model")
            let contexts = try TopicRoutingEval.load(from: Self.dataset)
            var outcomes = await TopicRoutingEval.run(RuleTopicRouter(), name: "word rules", on: contexts)
            outcomes += await TopicRoutingEval.run(
                FoundationModelsTopicRouter(prompt: .needs), name: "model: what it needs", on: contexts
            )
            outcomes += await TopicRoutingEval.run(
                FoundationModelsTopicRouter(prompt: .standsAlone), name: "model: stands alone", on: contexts
            )
            let report = "## Topic routing on device (T6)\n\n" + TopicRoutingEval.report(outcomes)
            print("\n" + report + "\n")
            try Self.write(report, records: outcomes, suffix: "decisions")
        }

        func testSimilaritiesOnDevice() async throws {
            let embedder = try XCTUnwrap(NLContextualEmbedder(), "Apple ships no contextual embedding for English here")
            try await embedder.prepare()
            var rows: [Similarity] = []
            for context in try TopicRoutingEval.load(from: Self.dataset) {
                let texts = [context.user, context.assistant]
                    + context.tools.sorted { $0.key < $1.key }.map { "\(context.server): \($0.value)" }
                let server = try await embedder.embed(texts)
                let facts = try await embedder.embed(context.facts)
                for item in context.cases {
                    let message = try await embedder.embed(item.text)
                    rows.append(Similarity(
                        context: context.id,
                        split: context.split,
                        kind: item.kind,
                        label: item.label,
                        text: item.text,
                        user: Self.cosine(message, server[0]),
                        assistant: Self.cosine(message, server[1]),
                        tools: server.dropFirst(2).map { Self.cosine(message, $0) }.max() ?? 0,
                        facts: facts.map { Self.cosine(message, $0) }.max() ?? 0
                    ))
                }
            }
            try Self.write(nil, records: rows, suffix: "similarities")
        }

        // MARK: Private

        private struct Similarity: Encodable {
            let context: String
            let split: String
            let kind: String
            let label: String
            let text: String
            let user: Double
            let assistant: Double
            let tools: Double
            let facts: Double
        }

        private static let dataset = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("evals/topic-routing.json")

        private static func cosine(_ lhs: [Float], _ rhs: [Float]) -> Double {
            let dot = zip(lhs, rhs).reduce(0) { $0 + Double($1.0) * Double($1.1) }
            let size = { (vector: [Float]) in vector.reduce(0) { $0 + Double($1) * Double($1) }.squareRoot() }
            let scale = size(lhs) * size(rhs)
            return scale > 0 ? dot / scale : 0
        }

        private static func write(_ report: String?, records: [some Encodable], suffix: String) throws {
            guard let path = ProcessInfo.processInfo.environment["HALYARD_STRESS_DEVICE_REPORT"] else {
                return
            }
            if let report {
                let existing = (try? String(contentsOfFile: path, encoding: .utf8)).map { $0 + "\n\n" } ?? ""
                try (existing + report).write(toFile: path, atomically: true, encoding: .utf8)
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let lines = try records.map { try String(bytes: encoder.encode($0), encoding: .utf8) ?? "" }
            try lines.joined(separator: "\n").write(toFile: "\(path).\(suffix).jsonl", atomically: true, encoding: .utf8)
        }
    }

#endif
