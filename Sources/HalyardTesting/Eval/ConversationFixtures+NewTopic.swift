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
    public static let gatewayCapabilities: String = {
        let rows = [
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
        let items = rows
            .map {
                "    {\n      \"id\": \"\($0.0)\",\n      \"kind\": \"read\",\n      \"summary\": \"\($0.1)\"\n    }"
            }
        return "{\n  \"capabilities\": [\n" + items.joined(separator: ",\n") + "\n  ],\n  \"total\": \(rows.count)\n}"
    }()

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
            output: ["text": .string(verb == "explore" ? self.gatewayCapabilities : "ok from niora_\(verb)")]
        )
    }
}
