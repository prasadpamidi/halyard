import Foundation
import HalyardTesting
import Testing
@testable import Halyard

// MARK: - FollowUpCheckTests

@Suite("New topics leave the last task's tools behind (T6)")
struct FollowUpCheckTests {
    // MARK: Internal

    @Test("Messages that stand on their own", arguments: [
        "How are you doing", "Hey, how are you doing today?", "How\u{2019}s it going?", "Who are you?", "What can you do?",
        "Hi!", "Hello there", "Thanks!", "Thank you so much", "Good morning",
        "Tell me a fun fact", "What is photosynthesis?", "What's the capital of Japan?", "What's 15% of 80?",
        "Who wrote Romeo and Juliet?", "How many days are in a leap year?", "How do I say thank you in Spanish?",
        "Write a haiku about autumn", "Give me a quick dinner idea",
    ])
    func standsAlone(text: String) {
        #expect(!FollowUpCheck.couldFollowUp(text, task: Self.task))
    }

    @Test("Messages that lean on the task", arguments: [
        "And tomorrow?", "What about Osaka?", "Osaka?", "Why?", "in celsius please", "Yes, go ahead",
        "Will it rain there this weekend?", "Only the open ones", "Archive that one", "Tell me more",
        "Assign it to me and set it to high priority", "Show me the next page", "How did I do last week?",
        "Did I hit my goal?", "What can you do about it?", "Is Monday any better?",
        // Shares "fasting" with the reply.
        "How does fasting work?",
        // No English function word: another language, a bare value.
        "\u{00BF}Y qu\u{00E9} tal ma\u{00F1}ana por la tarde?", "82 kg",
    ])
    func leansOnTask(text: String) {
        #expect(FollowUpCheck.couldFollowUp(text, task: Self.task))
    }

    @Test("A statement after the assistant's question answers it; a new question doesn't")
    func answersQuestion() {
        let asked: [Message] = [.user("Book a table"), .assistant("Which restaurant would you like?")]
        #expect(FollowUpCheck.couldFollowUp("The Italian place near the harbour", task: asked))
        #expect(!FollowUpCheck.couldFollowUp("The Italian place near the harbour", task: Self.task))
        #expect(!FollowUpCheck.couldFollowUp("Tell me a fun fact", task: asked))
    }

    @Test("Small talk after a server's tool was used is offered none of its tools; a follow-up keeps them")
    func phoneChat() async {
        #expect(await Self.offered(after: "How are you doing").isEmpty)
        #expect(await Self.offered(after: "Tell me more about the second one").count == 5)
        // Off: what the phone did.
        #expect(await Self.offered(after: "How are you doing", dropsToolsOnNewTopic: false).count == 5)
    }

    @Test("A connected server nobody used is not offered to unrelated messages", arguments: [
        "How are you doing", "Tell me a fun fact", "Write a haiku about autumn",
    ])
    func connectedOnly(text: String) async {
        #expect(await Self.offered(messages: [.user(text)]).isEmpty)
    }

    @Test("A joke after a joke doesn't bring the task's tools back")
    func laterTurnsDoNotCount() async {
        let messages = Self.used + [.user("Tell me a joke"), .assistant("A joke about cats."), .user("Tell me a joke about dogs")]
        #expect(await Self.offered(messages: messages).isEmpty)
    }

    @Test("A new topic is answered without the server's turns; a follow-up gets them back")
    func historyOnNewTopic() async {
        let small: [Message] = [.user("I like jazz"), .assistant("Noted.")]
        let asked = small + Self.used + [.user("Tell me a fun fact")]
        #expect(await Self.request(asked).map(\.textContent) == ["I like jazz", "Noted.", "Tell me a fun fact"])

        let back = asked + [.assistant("Honey never spoils."), .user("Did I hit my water goal today?")]
        #expect(await Self.request(back).count == back.count)

        // Too old for the working set, but the message is about it.
        let chatter = (0..<4).flatMap { _ in [Message.user("Tell me a joke"), .assistant("A joke.")] }
        let late = Self.used + chatter + [.user("Explain how fasting works")]
        #expect(await Self.request(late).count == late.count)
    }

    @Test("Without tool steps, what was said stays and no result is left without its call")
    func toolStepsAside() async {
        // As FoundationModels turns are saved: text and calls together,
        // the results after.
        let messages: [Message] = [
            .user("What all can we do with Niora?"),
            .assistant("Quite a lot.", toolCalls: [ToolCall(id: "1", name: "niora__niora_explore", arguments: .object([:]))]),
            .tool(callId: "1", text: ConversationFixtures.gatewayCapabilities),
            .user("Tell me a fun fact"),
        ]
        let request = await Self.request(messages, history: .withoutToolSteps)
        #expect(request.map(\.textContent) == ["What all can we do with Niora?", "Quite a lot.", "Tell me a fun fact"])
        #expect(request.flatMap(\.toolCalls).isEmpty)
    }

    // MARK: Private

    private static func request(_ messages: [Message], history: NewTopicHistory = .withoutToolTurns) async -> [Message] {
        let assembled = await DefaultContextAssembler(
            unrankedFillLimit: 0,
            ranksToolsThatFit: true,
            newTopicHistory: history
        ).assemble(
            systemPrompt: nil,
            tools: ConversationFixtures.gatewayServer.map { AnyTool(definition: $0.definition, invoke: { _, _ in .null }) },
            state: AgentState(messages: messages),
            budget: ContextBudget(total: 8192, reservedForOutput: 1024, maxTools: 10)
        )
        return assembled.messages.filter { $0.role != .system }
    }

    private static let used: [Message] = [
        .user("What all can we do with Niora?"),
        .assistant("", toolCalls: [ToolCall(id: "1", name: "niora__niora_explore", arguments: .object([:]))]),
        .tool(callId: "1", text: ConversationFixtures.gatewayCapabilities),
        .assistant("Niora can schedule workouts, start and end fasting, log hydration and show weekly insights."),
    ]

    private static let task = used.filter { $0.role != .tool }

    private static func offered(after text: String, dropsToolsOnNewTopic: Bool = true) async -> [String] {
        await self.offered(messages: self.used + [.user(text)], dropsToolsOnNewTopic: dropsToolsOnNewTopic)
    }

    private static func offered(messages: [Message], dropsToolsOnNewTopic: Bool = true) async -> [String] {
        let assembled = await DefaultContextAssembler(
            unrankedFillLimit: 0,
            ranksToolsThatFit: true,
            dropsToolsOnNewTopic: dropsToolsOnNewTopic
        ).assemble(
            systemPrompt: "You are Avyra.",
            tools: ConversationFixtures.gatewayServer.map { AnyTool(definition: $0.definition, invoke: { _, _ in .null }) },
            state: AgentState(messages: messages),
            budget: ContextBudget(total: 8192, reservedForOutput: 1024, maxTools: 10)
        )
        return assembled.tools.map(\.name)
    }
}
