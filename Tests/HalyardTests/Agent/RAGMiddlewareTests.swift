import Foundation
import XCTest
@testable import Halyard
@testable import HalyardTesting

final class RAGMiddlewareTests: XCTestCase {
    func makeMemoryStore() -> DefaultMemoryStore {
        let embedder = HashEmbedder(dimensions: 64)
        let vectorStore = InMemoryVectorStore(dimensions: embedder.dimensions)
        return DefaultMemoryStore(embedder: embedder, store: vectorStore)
    }

    func testInjectsRecalledContextBeforeFirstStep() async throws {
        let memory = self.makeMemoryStore()
        try await memory.remember(
            MemoryItem(content: "user prefers metric units"),
            namespace: ["t"]
        )

        let middleware = RAGMiddleware(memoryStore: memory, namespace: ["t"], topK: 4)
        var state = AgentState(
            threadId: "t",
            messages: [.user("what units does the user prefer?")]
        )
        state = try await middleware.beforeStep(state)

        XCTAssertEqual(state.messages.count, 2, "system context should be inserted")
        let systemMessage = state.messages.first { $0.role == .system }
        XCTAssertNotNil(systemMessage)
        XCTAssertTrue(
            systemMessage?.textContent.contains("metric units") ?? false,
            "Recalled fact should appear in the injected context"
        )
    }

    /// A store that can't be reached must not cost the user their answer.
    func testAStoreThatFailsLeavesTheMessageAsItWas() async throws {
        let failures = Failures()
        let middleware = RAGMiddleware(
            memoryStore: ScriptedStore { throw URLError(.notConnectedToInternet) },
            namespace: ["t"],
            onRecallFailure: { failures.add($0) }
        )
        let state = AgentState(threadId: "t", messages: [.user("what units do I prefer?")])

        let after = try await middleware.beforeStep(state)

        XCTAssertEqual(after.messages, state.messages)
        XCTAssertEqual((failures.all.first as? URLError)?.code, .notConnectedToInternet)
    }

    /// The store here ignores cancellation, as a stuck request can.
    func testASlowStoreIsLeftBehind() async throws {
        let failures = Failures()
        let middleware = RAGMiddleware(
            memoryStore: ScriptedStore {
                await Task.detached { try? await Task.sleep(for: .seconds(5)) }.value
                return []
            },
            namespace: ["t"],
            recallTimeout: .milliseconds(50),
            onRecallFailure: { failures.add($0) }
        )
        let state = AgentState(threadId: "t", messages: [.user("what units do I prefer?")])
        let started = ContinuousClock.now

        let after = try await middleware.beforeStep(state)

        XCTAssertLessThan(started.duration(to: .now), .seconds(3))
        XCTAssertEqual(after.messages, state.messages)
        guard case .timeout? = failures.all.first as? AgentError else {
            return XCTFail("expected a timeout, got \(failures.all)")
        }
    }

    func testAStoreWithinItsTimeIsUsed() async throws {
        let memory = self.makeMemoryStore()
        try await memory.remember(MemoryItem(content: "user prefers metric units"), namespace: ["t"])
        let middleware = RAGMiddleware(memoryStore: memory, namespace: ["t"], recallTimeout: .seconds(10))

        let after = try await middleware.beforeStep(
            AgentState(threadId: "t", messages: [.user("what units do I prefer?")])
        )

        XCTAssertEqual(after.messages.count, 2)
    }

    /// Stopping the run is not a failure of the store.
    func testStoppingTheRunStillStopsIt() async throws {
        let failures = Failures()
        let middleware = RAGMiddleware(
            memoryStore: ScriptedStore {
                try await Task.sleep(for: .seconds(5))
                return []
            },
            namespace: ["t"],
            onRecallFailure: { failures.add($0) }
        )
        let run = Task {
            try await middleware.beforeStep(AgentState(threadId: "t", messages: [.user("what units?")]))
        }
        run.cancel()

        do {
            _ = try await run.value
            XCTFail("expected the run to stop")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(failures.all.isEmpty)
    }

    func testOnRecallFiresWithMatchedItems() async throws {
        let memory = self.makeMemoryStore()
        try await memory.remember(
            MemoryItem(content: "user prefers metric units"),
            namespace: ["t"]
        )
        try await memory.remember(
            MemoryItem(content: "user is vegetarian"),
            namespace: ["t"]
        )

        // Use an actor to capture the recalled items synchronously
        // across the @Sendable closure boundary.
        actor Recorder {
            private(set) var recalled: [String] = []
            func record(_ items: [String]) {
                self.recalled = items
            }
        }
        let recorder = Recorder()

        let middleware = RAGMiddleware(
            memoryStore: memory,
            namespace: ["t"],
            topK: 4,
            onRecall: { matches in
                let texts = matches.map(\.item.content)
                Task { await recorder.record(texts) }
            }
        )
        var state = AgentState(threadId: "t", messages: [.user("user preferences?")])
        state = try await middleware.beforeStep(state)
        // The closure dispatches into a Task; give it a tick to settle.
        try await Task.sleep(for: .milliseconds(50))
        let captured = await recorder.recalled
        XCTAssertFalse(captured.isEmpty, "onRecall should have fired with matches")
    }

    func testSkipsInjectionWhenNoMemoriesMatch() async throws {
        let memory = self.makeMemoryStore()
        // Empty store
        let middleware = RAGMiddleware(memoryStore: memory, namespace: ["t"], topK: 4)
        var state = AgentState(threadId: "t", messages: [.user("anything?")])
        state = try await middleware.beforeStep(state)
        XCTAssertEqual(state.messages.count, 1)
    }

    func testSkipsAfterFirstStep() async throws {
        let memory = self.makeMemoryStore()
        try await memory.remember(
            MemoryItem(content: "loud fact"),
            namespace: ["t"]
        )

        let middleware = RAGMiddleware(memoryStore: memory, namespace: ["t"], topK: 4)
        var state = AgentState(threadId: "t", messages: [.user("loud fact?")])
        state.stepCount = 1 // pretend we're past the first step

        state = try await middleware.beforeStep(state)
        XCTAssertEqual(state.messages.count, 1, "no injection after step 0")
    }

    func testInjectionIsNamespaceScoped() async throws {
        let memory = self.makeMemoryStore()
        try await memory.remember(
            MemoryItem(content: "namespace-A fact"),
            namespace: ["a"]
        )
        try await memory.remember(
            MemoryItem(content: "namespace-B fact"),
            namespace: ["b"]
        )

        // Middleware scoped to namespace `a` should not surface `b`'s entries.
        let middleware = RAGMiddleware(memoryStore: memory, namespace: ["a"], topK: 4)
        var state = AgentState(threadId: "t", messages: [.user("any fact")])
        state = try await middleware.beforeStep(state)

        let systemMessage = state.messages.first { $0.role == .system }
        XCTAssertTrue(systemMessage?.textContent.contains("namespace-A") ?? false)
        XCTAssertFalse(systemMessage?.textContent.contains("namespace-B") ?? false)
    }
}

// MARK: - RAGStalenessTests

/// Recall is per-turn context, not an instruction.
///
/// It was accumulating without limit: every turn inserted a fresh
/// block, and the assembler preserves system messages by design — it
/// cannot tell a recalled-memory block from instructions it must never
/// trim. One field trace carried "## Recalled memories" twice, the same
/// two facts in different orders. By turn ten there would have been ten.
final class RAGStalenessTests: XCTestCase {
    /// Local factory rather than borrowing `RAGMiddlewareTests`'s.
    ///
    /// Instantiating another `XCTestCase` to reach an instance method
    /// compiles on Apple platforms and not on Linux, where
    /// swift-corelibs-xctest has no zero-argument initialiser.
    static func makeMemoryStore() -> DefaultMemoryStore {
        let embedder = HashEmbedder(dimensions: 64)
        return DefaultMemoryStore(
            embedder: embedder,
            store: InMemoryVectorStore(dimensions: embedder.dimensions)
        )
    }

    func testOnlyTheCurrentRecallBlockSurvives() async throws {
        let store = Self.makeMemoryStore()
        try await store.remember(MemoryItem(content: "user lives in Berlin"), namespace: ["u"])
        let middleware = RAGMiddleware(
            memoryStore: store,
            namespace: ["u"],
            topK: 5,
            instructionPrefix: "## Recalled memories"
        )

        var state = AgentState(messages: [.user("where do I live?")])
        // Three turns through the same middleware.
        for _ in 0 ..< 3 {
            state = try await middleware.beforeStep(state)
        }

        let blocks = state.messages.count { message in
            message.role == .system && message.textContent.hasPrefix("## Recalled memories")
        }
        XCTAssertEqual(blocks, 1, "Each turn replaces its own block rather than stacking another")
    }

    /// System messages the middleware did not write are none of its
    /// business — dropping the caller's instructions would be a far
    /// worse bug than the one being fixed.
    func testUnrelatedSystemMessagesAreUntouched() async throws {
        let store = Self.makeMemoryStore()
        try await store.remember(MemoryItem(content: "user lives in Berlin"), namespace: ["u"])
        let middleware = RAGMiddleware(
            memoryStore: store,
            namespace: ["u"],
            topK: 5,
            instructionPrefix: "## Recalled memories"
        )

        let state = try await middleware.beforeStep(
            AgentState(messages: [.system("You are Avyra."), .user("where do I live?")])
        )

        XCTAssertTrue(state.messages.contains { $0.textContent == "You are Avyra." })
    }
}

// MARK: - RecallRelevanceTests

/// `recall` returns the top *k* by similarity, which is not the same as
/// relevant. With a small store it returns the same handful every time
/// regardless of the question — in the field, "user lives in Berlin"
/// was injected into a fasting-status query on every single turn.
final class RecallRelevanceTests: XCTestCase {
    /// A floor keeps weak matches out entirely rather than letting them
    /// ride along at the bottom of the top-k.
    func testBelowFloorMatchesAreNotInjected() async throws {
        let middleware = RAGMiddleware(
            memoryStore: try await Self.store(),
            namespace: ["t"],
            topK: 5,
            // Above anything a hash embedder produces for unrelated
            // text, which is the point: nothing should clear it.
            minimumScore: 0.99,
            instructionPrefix: "## Recalled memories"
        )

        let state = try await middleware.beforeStep(
            AgentState(messages: [.user("what is my fasting status?")])
        )

        XCTAssertFalse(
            state.messages.contains { $0.textContent.hasPrefix("## Recalled memories") },
            "Nothing cleared the floor, so nothing should be injected"
        )
    }

    /// Off by default: the right floor is a property of the embedder,
    /// and inheriting a guess would silently empty memory.
    func testNoFloorInjectsAsBefore() async throws {
        let middleware = RAGMiddleware(
            memoryStore: try await Self.store(),
            namespace: ["t"],
            topK: 5,
            instructionPrefix: "## Recalled memories"
        )

        let state = try await middleware.beforeStep(
            AgentState(messages: [.user("what is my fasting status?")])
        )

        XCTAssertTrue(
            state.messages.contains { $0.textContent.hasPrefix("## Recalled memories") }
        )
    }

    private static func store() async throws -> DefaultMemoryStore {
        let embedder = HashEmbedder(dimensions: 64)
        let store = DefaultMemoryStore(
            embedder: embedder,
            store: InMemoryVectorStore(dimensions: embedder.dimensions)
        )
        try await store.remember(MemoryItem(content: "user lives in Berlin"), namespace: ["t"])
        return store
    }
}

/// A memory store whose recall does what the test says.
private struct ScriptedStore: MemoryStore {
    let onRecall: @Sendable () async throws -> [MemoryMatch]

    init(onRecall: @escaping @Sendable () async throws -> [MemoryMatch]) {
        self.onRecall = onRecall
    }

    func remember(_ item: MemoryItem, namespace _: [String]) async throws -> MemoryRef {
        throw URLError(.unsupportedURL)
    }

    func recall(query _: String, namespace _: [String], topK _: Int, filter _: VectorFilter?) async throws
        -> [MemoryMatch] {
        try await self.onRecall()
    }

    func forget(id _: String, namespace _: [String]) async throws {}

    func list(namespace _: [String], limit _: Int) async throws -> [MemoryItem] {
        []
    }
}

private final class Failures: @unchecked Sendable {
    private let lock = NSLock()
    private var errors: [any Error] = []

    var all: [any Error] {
        self.lock.withLock { self.errors }
    }

    func add(_ error: any Error) {
        self.lock.withLock { self.errors.append(error) }
    }
}
