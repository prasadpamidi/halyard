import Foundation
@testable import Halyard
import HalyardTesting
import Testing

// MARK: - TopicRouteTests

@Suite("A router decides whether a message left the task (T6)")
struct TopicRouteTests {
    // MARK: Internal

    @Test("The router overrides the word rules, both ways")
    func routerDecides() async {
        // The rules keep this one: they don't know Spanish.
        let leaves = await Self.assemble("¿Dónde vivo ahora mismo?", with: StubRouter(.newTopic))
        #expect(leaves.tools.isEmpty)
        #expect(leaves.messages.map(\.textContent) == ["¿Dónde vivo ahora mismo?"])
        #expect(leaves.allocation.topicDecision == .newTopic)

        // The rules leave on this one.
        let stays = await Self.assemble("Tell me a fun fact", with: StubRouter(.continuesTask))
        #expect(stays.tools.count == 5)
        #expect(stays.messages.count == Self.used.count + 1)
    }

    @Test("Without an answer in time the word rules decide")
    func fallsBack() async {
        let unsure = await Self.assemble("Tell me a fun fact", with: StubRouter(nil))
        #expect(unsure.tools.isEmpty)
        #expect(unsure.allocation.topicDecision == nil)

        let route = TopicRoute()
        let slow = StubRouter(.newTopic, delay: .seconds(30))
        await route.decide(TopicRequest(message: "hi", exchange: [], tools: []), with: slow, timeout: .milliseconds(20))
        #expect(route.decision == nil)
    }

    @Test("Asked once a turn, with what was said and the task's tools")
    func asksOnce() async throws {
        let router = StubRouter(.continuesTask)
        let budget = TurnBudget(limits: .device, maxSteps: 4)
        await TurnBudget.$current.withValue(budget) {
            _ = await Self.assemble("Tell me a fun fact", with: router)
            _ = await Self.assemble("Tell me a fun fact", with: router)
        }
        let requests = router.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.message == "Tell me a fun fact")
        #expect(request.exchange.allSatisfy { $0.role != .tool })
        #expect(request.tools.count == 5)
        // The summary keeps its one call before the answer (M5).
        #expect(budget.admitHidden("summarize"))
    }

    /// "What was August?" after a reply that was only a chart.
    @Test("It sees which rows and columns came back, and none of their values")
    func seesTheData() async throws {
        let router = StubRouter(.continuesTask)
        let rows = ["07", "08", "09", "10", "11", "12"].map { #"{"month":"2026-\#($0)","orders":232,"revenue":19750}"# }
        _ = await Self.assemble("What was August?", with: router, history: [
            .user("Show revenue per month"),
            .assistant("", toolCalls: [ToolCall(id: "1", name: "niora__niora_check", arguments: .object([:]))]),
            .tool(callId: "1", text: #"{"months":[\#(rows.joined(separator: ","))]}"#),
            .assistant("", toolCalls: [ToolCall(id: "2", name: "visualize", arguments: .object([:]))]),
            .tool(callId: "2", text: "Chart shown."),
            .assistant("A line chart showing monthly revenue is available."),
        ])
        let request = try #require(router.requests.first)
        #expect(request.data == ["months: 6 rows, 2026-07 to 2026-12, with month, orders, revenue"])

        _ = await Self.assemble("Tell me a fun fact", with: router)
        #expect(router.requests.last?.data.isEmpty == true)
    }

    @Test("Not asked when it can't matter or the turn allows no hidden calls")
    func notAsked() async {
        let router = StubRouter(.newTopic)
        // No server was used.
        _ = await Self.assemble("Tell me a fun fact", with: router, history: [])
        // The message matches one of the server's tools.
        _ = await Self.assemble("Explain one Niora capability", with: router)
        await TurnBudget.$current.withValue(TurnBudget(limits: TurnLimits(hiddenCalls: 0), maxSteps: 4)) {
            _ = await Self.assemble("Tell me a fun fact", with: router)
        }
        #expect(router.requests.isEmpty)
    }

    // MARK: Private

    private final class StubRouter: TopicRouter, @unchecked Sendable {
        // MARK: Lifecycle

        init(_ decision: TopicDecision?, delay: Duration? = nil) {
            self.decision = decision
            self.delay = delay
        }

        // MARK: Internal

        var requests: [TopicRequest] {
            self.lock.withLock { self.seen }
        }

        func route(_ request: TopicRequest) async -> TopicDecision? {
            self.lock.withLock { self.seen.append(request) }
            if let delay {
                try? await Task.sleep(for: delay)
            }
            return self.decision
        }

        // MARK: Private

        private let decision: TopicDecision?
        private let delay: Duration?
        private let lock = NSLock()
        private var seen: [TopicRequest] = []
    }

    private static let used: [Message] = [
        .user("What all can we do with Niora?"),
        .assistant("", toolCalls: [ToolCall(id: "1", name: "niora__niora_explore", arguments: .object([:]))]),
        .tool(callId: "1", text: ConversationFixtures.gatewayCapabilities),
        .assistant("Niora can schedule workouts, start and end fasting, log hydration and show weekly insights."),
    ]

    private static func assemble(
        _ text: String,
        with router: any TopicRouter,
        history: [Message] = used
    ) async -> AssembledContext {
        await DefaultContextAssembler(unrankedFillLimit: 0, ranksToolsThatFit: true, topicRouter: router).assemble(
            systemPrompt: nil,
            tools: ConversationFixtures.gatewayServer.map { AnyTool(definition: $0.definition, invoke: { _, _ in .null }) },
            state: AgentState(messages: history + [.user(text)]),
            budget: ContextBudget(total: 8192, reservedForOutput: 1024, maxTools: 10)
        )
    }
}
