#if canImport(FoundationModels)

    import Foundation
    import FoundationModels
    import Halyard
    @testable import HalyardApple
    import HalyardTesting
    import XCTest

    // MARK: - TopicRoutingDeviceTests

    /// Scores the ways to decide whether a message still belongs to the
    /// server used before it (T6) on `evals/topic-routing.json`: the word
    /// rules, and Apple's on-device model answering a closed question in
    /// several wordings. Sentence-embedding similarity was measured too and
    /// dropped: it ranked a follow-up above a new topic little better than
    /// chance (0.44 to 0.59 for each signal).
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
            // Variants are compared on "dev" alone, and only the best one is
            // scored on the held-out servers. A lost follow-up can't be
            // answered, so it counts twice.
            let contexts = try TopicRoutingEval.load(from: Self.dataset)
            let dev = contexts.filter { $0.split == "dev" }
            let heldOut = contexts.filter { $0.split == "holdout" }
            var outcomes = await TopicRoutingEval.run(RuleTopicRouter(), name: "word rules", on: contexts)
            var best: (name: String, prompt: Prompt, cost: Int)?
            for (name, prompt) in Self.variants {
                let scored = await TopicRoutingEval.run(FoundationModelsTopicRouter(prompt: prompt), name: name, on: dev)
                outcomes += scored
                let cost = scored.filter { !$0.isRight }.reduce(0) { $0 + ($1.label == "keep" ? 2 : 1) }
                if cost < best?.cost ?? .max {
                    best = (name, prompt, cost)
                }
            }
            if let best {
                outcomes += await TopicRoutingEval.run(
                    FoundationModelsTopicRouter(prompt: best.prompt), name: best.name, on: heldOut
                )
            }
            let report = "## Topic routing on device (T6)\n\n" + TopicRoutingEval.report(outcomes)
            print("\n" + report + "\n")
            try Self.write(report, records: outcomes, suffix: "decisions")
        }

        // MARK: Private

        private typealias Prompt = FoundationModelsTopicRouter.Prompt

        /// Finer answers than `needs`: chat and writing each get a name of
        /// their own, so neither has to be filed under "service".
        private static let kinds = """
        You sort messages in a chat app. The user just used a connected service. Pick the kind of their \
        new message. It may be in any language or misspelled.
        personal_fact: a question about the user that a known fact answers, such as their name, home, job \
        or family.
        small_talk: a greeting, thanks, goodbye, or a remark to the assistant.
        general_knowledge: a question about the world that has the same answer for everyone.
        writing_or_ideas: asks for a text, joke, recipe, plan or ideas unrelated to the service.
        service_data: asks for or changes something the service holds for this user.
        follow_up: only makes sense after the last exchange, such as a short reply, a correction or \
        "and the other one?".
        """

        private static let examples = """


        Examples, after a question to a library service about a borrowed book:
        "when is it due" is follow_up. "the blue one" is follow_up. "did I pay the fine" is service_data. \
        "renew everything" is service_data. "what's my job" is personal_fact. "cheers mate" is small_talk. \
        "how old is the sun" is general_knowledge. "who wrote that song about rain" is general_knowledge. \
        "write a poem about trains" is writing_or_ideas.
        """

        private static let kindChoices: [(answer: String, decision: TopicDecision)] = [
            ("personal_fact", .newTopic), ("small_talk", .newTopic), ("general_knowledge", .newTopic),
            ("writing_or_ideas", .newTopic), ("service_data", .continuesTask), ("follow_up", .continuesTask),
        ]

        /// `kinds` with the lookups a service does for anyone (weather,
        /// departures) named under "service_data", where the first version
        /// filed them under general knowledge.
        private static let lookups = """
        You sort messages in a chat app. The user just used a connected service. Pick the kind of their \
        new message. It may be in any language or misspelled.
        personal_fact: a question about the user that a known fact answers, such as their name, home, job \
        or family.
        small_talk: a greeting, thanks, goodbye, or a remark to the assistant.
        general_knowledge: a question about the world that the service's tools don't look up.
        writing_or_ideas: asks for a text, joke, recipe, plan or ideas unrelated to the service.
        service_data: something the service's tools can look up or change, such as this user's data, or \
        the same lookup for another place, day or item.
        follow_up: only makes sense after the last exchange, such as a short reply, a correction or \
        "and the other one?".
        """

        private static let variants: [(String, Prompt)] = [
            ("says what first", Prompt(
                instructions: TopicRoutingDeviceTests.kinds + TopicRoutingDeviceTests.examples,
                choices: TopicRoutingDeviceTests.kindChoices,
                writesFirst: "What the new message asks for, in under eight words"
            )),
            ("lookups", Prompt(
                instructions: TopicRoutingDeviceTests.lookups + TopicRoutingDeviceTests.examples,
                choices: TopicRoutingDeviceTests.kindChoices,
                writesFirst: "What the new message asks for, in under eight words"
            )),
            ("lookups, shorter", Prompt(
                instructions: TopicRoutingDeviceTests.lookups + TopicRoutingDeviceTests.examples,
                choices: TopicRoutingDeviceTests.kindChoices,
                writesFirst: "What the new message asks for, in under four words"
            )),
        ]

        private static let dataset = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("evals/topic-routing.json")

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
