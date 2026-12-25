@testable import Halyard
import Testing

/// In a reopened chat Apple's model saw each answer before its lookup, and
/// answered the next question without one.
@Suite("Answer order")
struct AnswerOrderTests {
    // MARK: Internal

    @Test("A provider-run turn reads question, calls, results, answer")
    func providerRun() {
        let history: [Message] = [
            .user("How much water today?"),
            .assistant("1,250 ml.", toolCalls: [Self.call("a"), Self.call("b")]),
            .tool(callId: "a", text: "1250"),
            .tool(callId: "b", text: "3000"),
            .user("Thanks"),
            .assistant("You're welcome."),
        ]
        let ordered = AnswerOrder.answersLast(in: history)
        #expect(ordered.map(\.role) == [.user, .assistant, .tool, .tool, .assistant, .user, .assistant])
        #expect(ordered[1].toolCalls.map(\.id) == ["a", "b"])
        #expect(ordered[1].textContent.isEmpty)
        #expect(ordered[4].textContent == "1,250 ml.")
        #expect(ordered[4].toolCalls.isEmpty)
        #expect(AnswerOrder.answersLast(in: ordered) == ordered)
    }

    @Test("The last turn before the prompt is finished too")
    func lastTurn() {
        let history: [Message] = [
            .user("Water?"), .assistant("1,250 ml.", toolCalls: [Self.call("a")]), .tool(callId: "a", text: "1250"),
        ]
        #expect(AnswerOrder.answersLast(in: history).last?.textContent == "1,250 ml.")
    }

    @Test("Text before a call the agent ran stays before it")
    func agentRun() {
        let history: [Message] = [
            .user("Water?"),
            .assistant("Let me check.", toolCalls: [Self.call("a")]),
            .tool(callId: "a", text: "1250"),
            .assistant("1,250 ml."),
        ]
        #expect(AnswerOrder.answersLast(in: history) == history)
    }

    @Test("A call without its result, or without text, is left alone")
    func nothingToMove() {
        let history: [Message] = [
            .user("Water?"),
            .assistant("Hm.", toolCalls: [Self.call("a")]),
            .user("And?"),
            .assistant("", toolCalls: [Self.call("b")]),
            .tool(callId: "b", text: "1250"),
        ]
        #expect(AnswerOrder.answersLast(in: history) == history)
    }

    // MARK: Private

    private static func call(_ id: String) -> ToolCall {
        ToolCall(id: id, name: "lookup", arguments: .object([:]))
    }
}
