import Foundation
import Halyard

// MARK: - TopicRoutingEval

/// Scores a `TopicRouter` on `evals/topic-routing.json`: messages sent
/// after a server was used, labelled by hand with whether they need it.
///
/// Contexts are split. Rules, prompts and thresholds are tuned on "dev";
/// "holdout" is only scored. The two mistakes are counted apart, because
/// they don't cost the same: a lost follow-up can't be answered, while a
/// kept new topic is answered with the server in the way.
public enum TopicRoutingEval {
    // MARK: Public

    public struct Context: Codable, Sendable {
        public let id: String
        public let split: String
        public let server: String
        public let tools: [String: String]
        public let user: String
        public let assistant: String
        public let facts: [String]
        /// What tables the tools returned, as the assembler outlines them.
        public let data: [String]?
        public let cases: [Case]

        public func request(for item: Case) -> TopicRequest {
            TopicRequest(
                message: item.text,
                exchange: [.user(self.user), .assistant(self.assistant)],
                tools: self.tools.sorted { $0.key < $1.key }.map { name, description in
                    ToolDefinition(
                        name: name,
                        description: description,
                        inputSchema: .object(properties: [:], required: [])
                    )
                },
                knownFacts: self.facts,
                data: self.data ?? []
            )
        }
    }

    public struct Case: Codable, Sendable {
        public let kind: String
        public let label: String
        public let text: String

        public var expected: TopicDecision {
            self.label == "keep" ? .continuesTask : .newTopic
        }
    }

    public struct Outcome: Codable, Sendable {
        public let router: String
        public let context: String
        public let split: String
        public let kind: String
        public let label: String
        public let text: String
        /// `nil` when the router couldn't tell.
        public let decision: String?
        public let milliseconds: Double

        public var isRight: Bool {
            self.decision == (self.label == "keep" ? TopicDecision.continuesTask : .newTopic).rawValue
        }
    }

    public static func load(from url: URL) throws -> [Context] {
        try JSONDecoder().decode([Context].self, from: Data(contentsOf: url))
    }

    public static func run(_ router: some TopicRouter, name: String, on contexts: [Context]) async -> [Outcome] {
        let clock = ContinuousClock()
        var outcomes: [Outcome] = []
        for context in contexts {
            for item in context.cases {
                let started = clock.now
                let decision = await router.route(context.request(for: item))
                outcomes.append(Outcome(
                    router: name,
                    context: context.id,
                    split: context.split,
                    kind: item.kind,
                    label: item.label,
                    text: item.text,
                    decision: decision?.rawValue,
                    milliseconds: (clock.now - started) / .milliseconds(1)
                ))
            }
        }
        return outcomes
    }

    /// One row per router and split, then what each got wrong.
    public static func report(_ outcomes: [Outcome]) -> String {
        var lines = [
            "| Router | Split | Follow-ups lost | New topics kept | Undecided | Median ms | Slowest tenth ms |",
            "| --- | --- | --- | --- | --- | --- | --- |",
        ]
        for router in self.names(outcomes) {
            for split in ["dev", "holdout"] {
                let rows = outcomes.filter { $0.router == router && $0.split == split }
                let keep = rows.filter { $0.label == "keep" }
                let leave = rows.filter { $0.label == "leave" }
                let times = rows.map(\.milliseconds).sorted()
                guard !times.isEmpty else {
                    continue
                }
                lines.append(
                    "| \(router) | \(split) | \(keep.filter { !$0.isRight && $0.decision != nil }.count) of \(keep.count) "
                        + "| \(leave.filter { !$0.isRight && $0.decision != nil }.count) of \(leave.count) "
                        + "| \(rows.filter { $0.decision == nil }.count) "
                        + "| \(Int(times[times.count / 2])) | \(Int(times[times.count * 9 / 10])) |"
                )
            }
        }
        for router in self.names(outcomes) {
            lines += ["", "Wrong, \(router):", ""]
            lines += outcomes.filter { $0.router == router && !$0.isRight }
                .map {
                    "- \($0.split) · \($0.context) · \($0.kind) · needs \($0.label) · \($0.decision ?? "undecided"): \($0.text)"
                }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Private

    private static func names(_ outcomes: [Outcome]) -> [String] {
        outcomes.reduce(into: []) { names, outcome in
            if !names.contains(outcome.router) {
                names.append(outcome.router)
            }
        }
    }
}
