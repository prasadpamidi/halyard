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
        #expect(await Self.offered(after: "How are you doing", leavesTask: false).count == 5)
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

    @Test("A follow-up's request is the same with the rule on or off", arguments: [
        "Did I hit my water goal today?", "Show me my fasting stats",
    ])
    func followUpUntouched(text: String) async {
        let messages = Self.used + [.user(text)]
        let on = await Self.assemble(messages)
        let off = await Self.assemble(messages, leavesTask: false)
        #expect(on.messages.map(\.textContent) == off.messages.map(\.textContent))
        #expect(on.tools.map(\.name) == off.tools.map(\.name))
        #expect(on.tools.count == 5)
    }

    @Test("A question a recalled fact answers stands on its own", arguments: [
        "Where do I live?", "Where do I liven", "What city do I live in?", "Do you know where I live?",
        "What's my name?", "Can you tell me my name", "Who am I?", "Where do I work?", "Where does my sister live?",
        "What do I like?", "Can I eat gluten?",
    ])
    func answeredByFact(text: String) {
        #expect(!FollowUpCheck.couldFollowUp(text, task: Self.task, knownFacts: Self.facts))
        // Nothing recalled: the server may know.
        #expect(FollowUpCheck.couldFollowUp(text, task: Self.task))
    }

    @Test("A question the recalled facts don't answer still reaches the server", arguments: [
        "Did I hit my water goal?", "Did I drink water?", "How much water have I had?", "What's my weight?", "What's my home workout?",
        "How did I sleep?", "What's my goal?", "Where do I live according to that?", "Do I need to drink more water today?",
        "What's my training program?",
    ])
    func notAnsweredByFact(text: String) {
        #expect(FollowUpCheck.couldFollowUp(text, task: Self.task, knownFacts: Self.facts))
    }

    @Test("Somebody else's fact doesn't answer a question about the user")
    func othersFact() {
        let facts = ["The user's sister lives in Denver"]
        #expect(FollowUpCheck.couldFollowUp("Where do I live?", task: Self.task, knownFacts: facts))
        #expect(!FollowUpCheck.couldFollowUp("Where does my sister live?", task: Self.task, knownFacts: facts))
    }

    @Test("Only the facts recalled for this message count")
    func recalledForThisMessage() async throws {
        let memory = InMemoryMemoryStore(facts: ["The user lives in Oslo"])
        let recall = RAGMiddleware(memoryStore: memory, namespace: ["user"], instructionPrefix: "## Facts")
        let asked = try await recall.beforeStep(AgentState(messages: Self.used + [.user("Where do I live?")]))
        let request = await Self.assemble(asked.messages)
        #expect(request.tools.isEmpty)
        #expect(request.messages.filter { $0.role != .system }.map(\.textContent) == ["Where do I live?"])
        #expect(request.messages.contains { $0.textContent.contains("lives in Oslo") })

        // The block is left over from an earlier message.
        let later = asked.messages + [.assistant("Oslo."), .user("Where do I live?")]
        #expect(RAGMiddleware.recalledFacts(in: later).isEmpty)
        #expect(await Self.assemble(later).tools.count == 5)
    }

    // MARK: Private

    /// Returns every fact for any query.
    private struct InMemoryMemoryStore: MemoryStore {
        let facts: [String]

        func remember(_ item: MemoryItem, namespace: [String]) async throws -> MemoryRef {
            MemoryRef(id: item.id, namespace: namespace)
        }

        func recall(query _: String, namespace _: [String], topK _: Int, filter _: VectorFilter?) async throws -> [MemoryMatch] {
            self.facts.map { MemoryMatch(item: MemoryItem(content: $0), score: 1) }
        }

        func forget(id _: String, namespace _: [String]) async throws {}

        func list(namespace _: [String], limit _: Int) async throws -> [MemoryItem] {
            self.facts.map { MemoryItem(content: $0) }
        }
    }

    private static let facts = [
        "The user's name is Sam", "The user lives in Oslo", "The user works at Acme", "The user's weight is 80 kg",
        "The user's sister lives in Denver", "The user likes jazz", "The user can't eat gluten",
        "The user wants to drink more water",
    ]

    private static func request(_ messages: [Message]) async -> [Message] {
        await self.assemble(messages).messages.filter { $0.role != .system }
    }

    private static func assemble(_ messages: [Message], leavesTask: Bool = true) async -> AssembledContext {
        await DefaultContextAssembler(
            unrankedFillLimit: 0,
            ranksToolsThatFit: true,
            leavesTaskOnNewTopic: leavesTask
        ).assemble(
            systemPrompt: "You are Avyra.",
            tools: ConversationFixtures.gatewayServer.map { AnyTool(definition: $0.definition, invoke: { _, _ in .null }) },
            state: AgentState(messages: messages),
            budget: ContextBudget(total: 8192, reservedForOutput: 1024, maxTools: 10)
        )
    }

    private static let used: [Message] = [
        .user("What all can we do with Niora?"),
        .assistant("", toolCalls: [ToolCall(id: "1", name: "niora__niora_explore", arguments: .object([:]))]),
        .tool(callId: "1", text: ConversationFixtures.gatewayCapabilities),
        .assistant("Niora can schedule workouts, start and end fasting, log hydration and show weekly insights."),
    ]

    private static let task = used.filter { $0.role != .tool }

    private static func offered(after text: String, leavesTask: Bool = true) async -> [String] {
        await self.offered(messages: self.used + [.user(text)], leavesTask: leavesTask)
    }

    private static func offered(messages: [Message], leavesTask: Bool = true) async -> [String] {
        await self.assemble(messages, leavesTask: leavesTask).tools.map(\.name)
    }
}
