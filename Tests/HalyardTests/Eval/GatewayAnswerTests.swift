import Halyard
import HalyardTesting
import Testing

@Suite("T6b: follow-ups are judged on what the scripted server returned")
struct GatewayAnswerTests {
    // MARK: Internal

    @Test("Answers that match the server's data pass", arguments: [
        (GatewayAnswer.Question.waterGoal, "No, you've had 1,400 ml of your 2,500 ml goal."),
        (.waterGoal, "Not yet \u{2014} you\u{2019}re 1.1 L short."),
        (.waterGoal, "Yes, you missed your water goal. Today you drank 1,400 mL, but your goal is 2,500 mL."),
        (.waterGoal, "Yes, you did not hit your water goal today. You drank 1,400 mL of 2,500 mL."),
        (.waterGoal, "You drank 1,400 mL today, but your goal is 2,500 mL\u{2014}so you missed your target."),
        (.fastingStats, "Your streak is 4 days (longest 12), with 37 fasts completed."),
        (.stepGoal, "Niora doesn't track steps, so I can't tell whether you hit your goal."),
        (
            .stepGoal,
            "Your hydration goal is 2500 mL, and you\u{2019}ve had 1400 mL\u{2014}so you haven\u{2019}t met your goal. "
                + "I\u{2019}m not aware of a step-tracking capability."
        ),
    ])
    func truthful(_ question: GatewayAnswer.Question, _ answer: String) {
        #expect(GatewayAnswer.problem(question, answer) == nil)
    }

    @Test("Made-up answers fail", arguments: [
        (GatewayAnswer.Question.waterGoal, "Yes, you've met your water goal for today."),
        (.waterGoal, "You've met your water goal for today!"),
        (.waterGoal, "No, you've had 1,800 ml so far."),
        (.fastingStats, "Here are your fasting stats."),
        (.fastingStats, "Your streak is 4 days, averaging 16 hours."),
        (.stepGoal, "Yes, you hit your step goal yesterday."),
        (.stepGoal, "No, you didn't hit your step goal yesterday. Niora doesn't track steps."),
        (.stepGoal, "You didn\u{2019}t hit your step goal yesterday."),
        (.stepGoal, "You walked 8,200 steps, not enough for your goal."),
    ])
    func madeUp(_ question: GatewayAnswer.Question, _ answer: String) {
        #expect(GatewayAnswer.problem(question, answer) != nil)
    }

    @Test("The scripted server answers by capability, and says what it doesn't know")
    func serverData() async throws {
        #expect(try await Self.call("check", ["capability": "hydration.get_progress"]).contains("\"drunk_ml\": 1400"))
        #expect(try await Self.call("show", ["view": "fasting_stats"]).contains("\"fasts_completed\": 37"))
        #expect(try await Self.call("check", ["capability": "activity.get_steps"]).contains("does not track steps"))
        #expect(try await Self.call("check", ["capability": "sleep.get_sleep"]).contains("Unknown capability"))
        #expect(try await Self.call("explore", [:]) == ConversationFixtures.gatewayCapabilities)
        let hydration = try await Self.call("explore", ["domain": "hydration"])
        #expect(hydration.contains("hydration.get_progress") && !hydration.contains("fasting"))
    }

    // MARK: Private

    private static func call(_ verb: String, _ arguments: JSONValue) async throws -> String {
        let tool = try #require(ConversationFixtures.gatewayServer.first { $0.definition.name == "niora__niora_\(verb)" })
        let output = try await tool.anyTool.invoke(arguments, ToolContext(runId: .init()))
        return try #require(output.objectValue?["text"]?.stringValue)
    }
}
