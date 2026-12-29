import Foundation
import Logging

private let recallLogger = Logger(label: "com.halyard.agent.recall")

// MARK: - RAGMiddleware

/// Retrieves memories relevant to the latest user message and injects
/// them into the agent's state as a system message before the first
/// step runs.
///
/// Only fires on `state.stepCount == 0` so multi-step tool-calling runs
/// don't accumulate retrieval context across iterations.
///
/// Memories help an answer but aren't needed for one: when the store
/// fails or is too slow, the turn goes on without them.
public final class RAGMiddleware: AgentMiddleware, @unchecked Sendable {
    // MARK: Lifecycle

    /// - Parameters:
    ///   - recallTimeout: How long to wait for the store before going on
    ///     without memories. `nil` waits as long as it takes, which is
    ///     fine on the device; set it for a store across a network.
    ///   - onRecallFailure: Told why a turn went on without memories:
    ///     the store's error, or `AgentError.timeout`.
    public init(
        memoryStore: any MemoryStore,
        namespace: [String],
        topK: Int = 5,
        minimumScore: Float? = nil,
        instructionPrefix: String = "Relevant memories that may help:",
        recallTimeout: Duration? = nil,
        onRecall: (@Sendable ([MemoryMatch]) -> Void)? = nil,
        onRecallFailure: (@Sendable (any Error) -> Void)? = nil
    ) {
        self.memoryStore = memoryStore
        self.namespace = namespace
        self.topK = topK
        self.minimumScore = minimumScore
        self.instructionPrefix = instructionPrefix
        self.recallTimeout = recallTimeout
        self.onRecall = onRecall
        self.onRecallFailure = onRecallFailure
    }

    // MARK: Public

    public func beforeStep(_ state: AgentState) async throws -> AgentState {
        guard state.stepCount == 0 else {
            return state
        }
        guard let userText = Self.lastUserText(in: state.messages),
              !userText.isEmpty else {
            return state
        }

        guard let candidates = try await self.recall(userText) else {
            return state
        }
        // Recall only what relates to the turn, when the caller has
        // calibrated a floor.
        //
        // Defaults to `nil` — off — on purpose. The right value is a
        // property of the embedder, not of this file: cosine
        // distributions differ enough between models that a number
        // tuned for one silently returns nothing for another, and a
        // memory system that recalls nothing looks identical to one
        // with an empty store. Callers that know their embedder pass a
        // floor; nobody inherits a guess.
        //
        // `recall` returns the top *k* by similarity, which is not the
        // same as "relevant" — with a small store it returns the same
        // handful every time regardless of the question. In the field
        // that meant "user lives in Berlin" was injected into a
        // fasting-status query, on every turn, forever.
        //
        // Unrelated memories are not free. They cost budget, they
        // invite the model to weave them into answers, and they make
        // the recall UI meaningless because it always says the same
        // thing.
        let relevant = self.minimumScore.map { floor in
            candidates.filter { $0.score >= floor }
        } ?? candidates
        guard !relevant.isEmpty else {
            return state
        }
        let matches = relevant
        // Surface what was recalled so callers (UI inspectors, logs)
        // can see the retrieval result without having to re-issue the
        // query themselves.
        self.onRecall?(matches)

        let context = matches
            .map { "- \($0.item.content)" }
            .joined(separator: "\n")
        let memoryMessage = Message.system(
            "\(self.instructionPrefix)\n\(context)",
            metadata: [Self.recalledFactsKey: .array(matches.map { .string($0.item.content) })]
        )

        var newState = state
        // Drop the blocks this middleware wrote on earlier turns.
        //
        // Recall is per-turn context, not an instruction, and it was
        // accumulating without limit: every turn inserted a fresh block
        // and the assembler preserves system messages by design — it
        // cannot tell a recalled-memory block from the instructions it
        // must never trim.
        //
        // Seen in a trace: one prompt carried "## Recalled memories"
        // twice, listing the same two facts in different orders,
        // because each turn had re-retrieved and re-inserted them. Two
        // blocks disagree about nothing and still cost tokens and
        // credibility; by turn ten there would have been ten.
        newState.messages.removeAll { message in
            message.role == .system && message.textContent.hasPrefix(self.instructionPrefix)
        }
        let insertionIndex = Self.lastUserMessageIndex(in: newState.messages) ?? newState.messages.count
        newState.messages.insert(memoryMessage, at: insertionIndex)
        return newState
    }

    // MARK: Internal

    /// The facts recalled for the latest user message.
    ///
    /// Read only from the system messages right before it: a block from
    /// an earlier turn stays in the thread when a later one recalls
    /// nothing.
    static func recalledFacts(in messages: [Message]) -> [String] {
        guard let latest = lastUserMessageIndex(in: messages) else {
            return []
        }
        return messages[..<latest].reversed().prefix { $0.role == .system }.flatMap { message -> [String] in
            guard case let .array(facts)? = message.metadata[Self.recalledFactsKey] else {
                return []
            }
            return facts.compactMap { fact in
                if case let .string(text) = fact {
                    text
                } else {
                    nil
                }
            }
        }
    }

    // MARK: Private

    /// Marks the block this middleware wrote, so the context assembler
    /// can tell what is known about the user from other instructions.
    private static let recalledFactsKey = "halyard.recalled_facts"

    private let memoryStore: any MemoryStore
    private let namespace: [String]
    private let topK: Int
    private let minimumScore: Float?
    private let instructionPrefix: String
    private let recallTimeout: Duration?
    private let onRecall: (@Sendable ([MemoryMatch]) -> Void)?
    private let onRecallFailure: (@Sendable (any Error) -> Void)?

    private static func lastUserText(in messages: [Message]) -> String? {
        messages.last(where: { $0.role == .user })?.textContent
    }

    private static func lastUserMessageIndex(in messages: [Message]) -> Int? {
        messages.lastIndex(where: { $0.role == .user })
    }

    /// What the store has for `query`, or `nil` when it failed or took
    /// too long. Throws only when the run itself was cancelled.
    private func recall(_ query: String) async throws -> [MemoryMatch]? {
        let ask: @Sendable () async throws -> [MemoryMatch] = { [memoryStore, namespace, topK] in
            try await memoryStore.recall(query: query, namespace: namespace, topK: topK, filter: nil)
        }
        do {
            guard let recallTimeout else {
                return try await ask()
            }
            return try await ToolInvocationPipeline.run(ask, timeout: recallTimeout)
        } catch {
            try Task.checkCancellation()
            // The type only: a store's error can quote the user's message.
            recallLogger.warning(
                "recall failed; going on without memories",
                metadata: ["error": "\(type(of: error))"]
            )
            self.onRecallFailure?(error)
            return nil
        }
    }
}
