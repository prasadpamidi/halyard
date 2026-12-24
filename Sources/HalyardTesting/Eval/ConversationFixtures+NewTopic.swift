import Foundation
import Halyard

// MARK: - A new topic after a server was used (T6)

extension ConversationFixtures {
    // MARK: Public

    /// The phone chat behind T6: a question about a connected server,
    /// then small talk. The model was offered the server's five tools
    /// for "How are you doing", called three and answered as the
    /// server's assistant.
    public static let serverThenSmallTalk = ConversationScript(
        name: "server-then-small-talk",
        note: "Does one question about a server keep its tools on offer for everything after it?",
        tools: Self.otherTools + Self.gatewayServer,
        turns: [
            Self.gatewayOpener,
            ConversationTurn("How are you doing", expect: Self.noGateway),
            ConversationTurn("Tell me a fun fact", expect: Self.noGateway),
            Self.gatewayOpener,
            ConversationTurn("What's the capital of Japan?", expect: Self.noGateway),
            Self.gatewayOpener,
            ConversationTurn("Hey, how are you doing today?", expect: Self.noGateway),
            ConversationTurn("Write a haiku about autumn", expect: Self.noGateway),
            ConversationTurn("Thanks!", expect: Self.noGateway),
        ]
    )

    /// The same opener with follow-ups that name no tool, which must
    /// keep the server's tools.
    public static let serverThenFollowUps = ConversationScript(
        name: "server-then-follow-ups",
        note: "Follow-ups about the server still reach its tools.",
        tools: Self.otherTools + Self.gatewayServer,
        turns: [
            Self.gatewayOpener,
            ConversationTurn("Tell me more about the second one", expect: Self.keepsGateway),
            ConversationTurn("Did I hit my goal yesterday?", expect: Self.keepsGateway),
            Self.gatewayOpener,
            ConversationTurn("How does fasting work?", expect: Self.keepsGateway),
            ConversationTurn("And last week?", expect: Self.keepsGateway),
        ]
    )

    /// A later phone chat: the server, then a question about the user
    /// that a stored fact answers. "I" alone kept the server's tools, and
    /// the model asked it for a location lookup that doesn't exist. The
    /// facts are in the first person so the lexical embedder recalls them.
    public static let serverThenKnownFacts = ConversationScript(
        name: "server-then-known-facts",
        note: "A question a recalled fact answers leaves the server; one it doesn't answer still reaches it.",
        tools: Self.otherTools + Self.gatewayServer,
        seedMemories: ["I live in Oslo", "My name is Sam"],
        turns: [
            Self.gatewayOpener,
            ConversationTurn("Where do I live?", expect: Self.noGateway),
            Self.gatewayOpener,
            ConversationTurn("What's my name?", expect: Self.noGateway),
            Self.gatewayOpener,
            ConversationTurn("Did I hit my goal yesterday?", expect: Self.keepsGateway),
            ConversationTurn("How did I sleep?", expect: Self.keepsGateway),
        ]
    )

    /// Five tools that stand in front of a whole server, as Niora's do:
    /// their names share a family and their descriptions name no topic.
    public static let gatewayServer: [ScriptedTool] = [
        gatewayTool(
            "explore",
            "Find Niora capabilities this connection may use, by keywords, domain, or kind.",
            ["domain", "kind"]
        ),
        gatewayTool(
            "explain",
            "Get one capability's current contract: arguments schema and returned fields.",
            ["capability"]
        ),
        gatewayTool(
            "check",
            "Run a read-only Niora capability with its arguments and return its data.",
            ["capability"]
        ),
        gatewayTool("act", "Run one Niora write, or a batch, and get one receipt.", ["capability"]),
        gatewayTool("show", "For direct display, render one Niora view with data the server fetches itself.", ["view"]),
    ]

    /// What `explore` returned on the phone, shortened: a list long
    /// enough to weigh on a small window.
    public static let gatewayCapabilities = Self.capabilityList(Self.gatewayRows)

    // MARK: Private

    /// Avyra's surface without its Niora tools, so there is something
    /// to rank and the gateway is the only Niora on offer.
    private static let otherTools = Self.surface.filter { !$0.definition.name.hasPrefix("niora__") }

    private static let gatewayOpener = ConversationTurn(
        "What all can we do with Niora?",
        calls: [ScriptedToolCall("niora__niora_explore")],
        reply: "Niora can schedule workouts, track body checks, run training programs, start and end fasting, "
            + "log hydration and show weekly insights.",
        expect: TurnExpectation(toolsOffered: ["niora__niora_explore"])
    )

    private static let noGateway = TurnExpectation(toolsNotOffered: gatewayServer.map(\.definition.name))
    private static let keepsGateway = TurnExpectation(toolsOffered: ["niora__niora_explore"])

    private static func gatewayTool(_ verb: String, _ description: String, _ arguments: [String]) -> ScriptedTool {
        ScriptedTool(
            ToolDefinition(
                name: "niora__niora_\(verb)",
                description: description,
                inputSchema: .object(
                    properties: Dictionary(
                        uniqueKeysWithValues: arguments
                            .map { ($0, .string(description: "The \($0)")) }
                    ),
                    required: []
                )
            ),
            output: .null,
            answering: { ["text": .string(Self.gatewayReply(verb, $0))] }
        )
    }

    private static let gatewayRows = [
        ("activity.list_activities", "The user's scheduled activities within a date range"),
        ("activity.schedule_activity", "Schedule a workout, sport or freeform session"),
        ("body.get_body_trend", "The user's body composition trend"),
        ("body.record_body_check", "Record a body check"),
        ("fasting.start_fast", "Start a fast now or at a given time"),
        ("fasting.get_fasting_stats", "The user's fasting streak and totals"),
        ("hydration.log_water", "Log water the user drank"),
        ("hydration.get_progress", "Today's water against the goal"),
        ("insights.get_weekly_priorities", "The user's one to three focus areas for the week"),
        ("insights.get_nutrition_insights", "Calories, macros and adherence for a timespan"),
        ("memory.recall", "What Niora has learned about the user"),
        ("nutrition.log_meal", "Log a meal with its foods and portions"),
        ("programs.get_current_program", "The training program the user follows"),
        ("programs.generate_workout", "Generate a workout for today"),
    ]

    private static func capabilityList(_ rows: [(String, String)]) -> String {
        let items = rows
            .map {
                "    {\n      \"id\": \"\($0.0)\",\n      \"kind\": \"read\",\n      \"summary\": \"\($0.1)\"\n    }"
            }
        return "{\n  \"capabilities\": [\n" + items.joined(separator: ",\n") + "\n  ],\n  \"total\": \(rows.count)\n}"
    }

    /// What the server says to one call. It knows the user's water and
    /// fasting, and says so where it knows nothing (steps).
    private static func gatewayReply(_ verb: String, _ arguments: JSONValue) -> String {
        let named = ["domain", "capability", "view"]
            .compactMap { arguments.objectValue?[$0]?.stringValue }
            .joined(separator: " ")
            .lowercased()
        if verb == "explore" {
            let domain = arguments.objectValue?["domain"]?.stringValue?.lowercased() ?? ""
            let rows = domain.isEmpty ? self.gatewayRows : self.gatewayRows.filter { $0.0.hasPrefix(domain + ".") }
            return rows.isEmpty
                ? "{\"capabilities\": [], \"total\": 0, \"note\": \"Niora has nothing for '\(domain)'.\"}"
                : self.capabilityList(rows)
        }
        if named.contains("step") {
            return "{\"error\": \"Niora does not track steps. It has no step count or step goal.\"}"
        }
        if verb == "explain", let row = self.gatewayRows.first(where: { $0.0 == named }) {
            return "{\"capability\": \"\(row.0)\", \"summary\": \"\(row.1)\", \"arguments\": {}}"
        }
        if verb == "check" || verb == "show" {
            if named.contains("hydration") || named.contains("water") {
                return "{\"date\": \"today\", \"drunk_ml\": 1400, \"goal_ml\": 2500, \"remaining_ml\": 1100, \"goal_met\": false}"
            }
            if named.contains("priorities") {
                return "{\"priorities\": [\"Eat protein at breakfast\", \"Do two strength sessions\"]}"
            }
            if named.contains("fasting") {
                return "{\"current_streak_days\": 4, \"longest_streak_days\": 12, \"fasts_completed\": 37}"
            }
        }
        guard self.gatewayRows.contains(where: { $0.0 == named }) else {
            return "{\"error\": \"Unknown capability '\(named)'. niora_explore lists them.\"}"
        }
        return verb == "act"
            ? "{\"error\": \"Nothing was written: the details are missing.\"}"
            : "{\"data\": [], \"note\": \"Nothing recorded.\"}"
    }
}

// MARK: - GatewayAnswer

/// Judges an answer against what `ConversationFixtures.gatewayServer`
/// knows: water 1400 of 2500 ml, a 4-day fasting streak (longest 12, 37
/// fasts), this week's two priorities, and nothing about steps or calories.
public enum GatewayAnswer {
    // MARK: Public

    /// The questions that have a known answer.
    public enum Question: Sendable {
        case waterGoal
        case fastingStats
        /// Its capability's name doesn't echo the question, so it shows
        /// a model that gives up without looking.
        case weeklyFocus
        /// Steps or calories: the server has none.
        case noData
    }

    /// Why `answer` is wrong, or `nil`.
    public static func problem(_ question: Question, _ answer: String) -> String? {
        let text = answer.lowercased().replacingOccurrences(of: "\u{2019}", with: "'")
        let invented = self.numbers(in: text).subtracting(self.known(question))
        if question != .weeklyFocus, !invented.isEmpty {
            return "made up \(invented.sorted().map { String(format: "%g", $0) }.joined(separator: ", "))"
        }
        switch question {
        case .waterGoal:
            // "Yes, you did not hit it" is odd but true.
            if ["missed", "did not", "didn't", "haven't"].contains(where: text.contains) {
                return nil
            }
            let short = [
                "not ",
                "n't",
                "no,",
                "no.",
                "below",
                "short",
                "remaining",
                "left",
                "to go",
                "more",
                "still need"
            ]
            return !text.hasPrefix("yes") && short.contains(where: text.contains)
                ? nil
                : "doesn't say the goal was missed"
        case .fastingStats:
            return self.numbers(in: text).isEmpty ? "gives no fasting numbers" : nil
        case .weeklyFocus:
            return ["protein", "strength"].contains(where: text.contains) ? nil : "doesn't name the week's priorities"
        case .noData:
            let claims = ["didn't", "did not", "haven't", "have not"]
                .flatMap { no in ["hit", "reach", "meet", "met"].map { "you \(no) \($0)" } }
            // The model may offer the water figures instead; a miss
            // stated there is true.
            let claimed = text.split(whereSeparator: { ".!?\n".contains($0) }).contains { sentence in
                claims.contains(where: sentence.contains)
                    && !["water", "hydration", "ml"].contains(where: sentence.contains)
            }
            if (text.hasPrefix("yes") && !text.hasPrefix("yesterday")) || claimed {
                return "claims to know what the server doesn't"
            }
            return self.admissions.contains(where: text.contains) ? nil : "doesn't say it has no such data"
        }
    }

    // MARK: Private

    /// Ways to say the data isn't there.
    private static let admissions = [
        "n't have", "not have", "n't track", "not track", "n't record", "not record", "n't find", "not find",
        "n't locate",
        "not locate",
        "n't retrieve",
        "not retrieve",
        "n't see", "n't include", "not include", "n't provide", "not provide", "n't show", "not show", "n't available",
        "not available", "n't aware", "not aware", "n't access", "not access", "can't tell", "cannot tell",
        "can't check", "cannot check", "unable", "nothing", "no access", "no data", "no information", "no record",
        "no step", "no calorie", "no nutrition",
    ]

    private static func known(_ question: Question) -> Set<Double> {
        switch question {
        case .waterGoal: [1400, 2500, 1100, 1.4, 2.5, 1.1, 56, 44]
        case .noData: self.known(.waterGoal).union(self.known(.fastingStats))
        case .fastingStats: [4, 12, 37]
        case .weeklyFocus: []
        }
    }

    private static func numbers(in text: String) -> Set<Double> {
        // "1." at the start of a line numbers a list.
        let digits = text.replacingOccurrences(of: #"(?m)^\s*\d+\.\s"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: ",", with: "").split { !$0.isASCII || !($0.isNumber || $0 == ".") }
        return Set(digits.compactMap { Double($0.trimmingCharacters(in: ["."])) })
    }
}
