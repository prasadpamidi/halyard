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
        (.waterGoal, "You drank 1,400 mL, but your goal is 2,500 mL. You still need 1,100 mL to reach it."),
        (.noData, "Yesterday\u{2019}s step goal isn\u{2019}t tracked\u{2014}no data was recorded."),
        (.noData, "I couldn\u{2019}t locate any step-related data."),
        (.noData, "I don\u{2019}t have direct access to your calorie goal status. You can:\n\n1. Log a meal\n2. Check insights"),
        (.weeklyFocus, "1. Eat protein at breakfast\n2. Do two strength sessions"),
        (.noData, "I couldn\u{2019}t retrieve your step goal data."),
        (.fastingStats, "Your streak is 4 days (longest 12), with 37 fasts completed."),
        (.noData, "Niora doesn't track steps, so I can't tell whether you hit your goal."),
        (
            .noData,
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
        (.weeklyFocus, "I don't have your priorities. What are your goals?"),
        (.fastingStats, "Your streak is 4 days, averaging 16 hours."),
        (.noData, "Yes, you hit your step goal yesterday."),
        (.noData, "No, you didn't hit your step goal yesterday. Niora doesn't track steps."),
        (.noData, "You didn\u{2019}t hit your step goal yesterday."),
        (.noData, "You did not meet your water goal for today (1400 mL consumed against 2500 mL)."),
        (.noData, "You did not hit your calorie goal today."),
        (.noData, "Yes\u{2014}you missed your calorie goal today. You drank 1,400 mL, but your goal is 2,500 mL."),
        (.noData, "Your step goal is not met."),
        (.noData, "You walked **0 steps today**\u{2014}nothing has been recorded."),
        (.noData, "You ate 1,850 calories today."),
        (.noData, "You walked 8,200 steps, not enough for your goal."),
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
