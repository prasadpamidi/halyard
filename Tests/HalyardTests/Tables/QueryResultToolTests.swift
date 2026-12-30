import Foundation
@testable import Halyard
import Testing

/// What the model reads for a result with rows of numbers, and the tool
/// that offer names.
struct QueryResultToolTests {
    static func month(days: Int = 200) -> String {
        let rows = (0..<days).map { index in
            let day = TableDay.adding(index, to: "2026-01-01") ?? ""
            return #"{"date":"\#(day)","hydration":{"total_ml":\#(1000 + index),"goal_ml":3000},"note":"ok"}"#
        }
        return #"{"result":{"days":[\#(rows.joined(separator: ","))]}}"#
    }

    @Test
    func aLargeResultIsDescribedNotCut() async throws {
        let store = InMemoryToolResultStore()
        let policy = ToolResultPolicy(maxTokens: 500, store: store)
        let text = await policy.bound(
            Self.month(), toolName: "get_history", readerAvailable: false, queryAvailable: true
        )

        #expect(policy.tokenCounter.count(text: text) <= 500)
        #expect(text.contains("Table days: 200 rows, 2026-01-01 to 2026-07-19. Columns:"), "\(text)")
        #expect(text.contains("- hydration.total_ml: 1,000 to 1,199, average 1,099.5, sum of the 200 rows 219,900"))
        #expect(text.contains("2026-07-19 | hydration.goal_ml 3,000 | hydration.total_ml 1,199"))
        #expect(!text.contains("Only the start is shown"))

        let id = try #require(ToolResultDigest.queryReference(in: text))
        let answer = try await QueryResultTool(store: store).call(
            .init(id: id, column: "hydration.total_ml", operation: "total"),
            context: ToolContext()
        )
        #expect(answer.answer.hasPrefix("Total hydration.total_ml: 219,900."))
    }

    @Test
    func aSmallResultKeepsItsTextAndGetsTheOffer() async throws {
        let store = InMemoryToolResultStore()
        let policy = ToolResultPolicy(maxTokens: 1600, store: store)
        let week = WeekLayouts.all[0].text
        let text = await policy.bound(week, toolName: "t", readerAvailable: true, queryAvailable: true)
        #expect(text.hasPrefix(week))
        let id = try #require(ToolResultDigest.queryReference(in: text))
        #expect(await store.text(id: id) == week)
        // The provider bounds a result it ran, then the agent does.
        #expect(await policy.bound(text, toolName: "t", readerAvailable: true, queryAvailable: true) == text)
    }

    @Test(arguments: [#"{"temperature":21}"#, #"[{"n":1},{"n":2}]"#, "Sunny all week."])
    func resultsWithNothingToWorkOutAreUntouched(_ result: String) async {
        let policy = ToolResultPolicy(maxTokens: 500, store: InMemoryToolResultStore())
        #expect(await policy.bound(result, toolName: "t", readerAvailable: true, queryAvailable: true) == result)
    }

    /// Both came from Apple's model, over results that showed no id.
    @Test(arguments: ["r1", "result-1a2b3c"])
    func aMadeUpIdDoesNotAskForTheDataAgain(_ id: String) async throws {
        let tool = QueryResultTool(store: InMemoryToolResultStore())
        let answer = try await tool.call(.init(id: id, column: "ml", operation: "total"), context: ToolContext()).answer
        #expect(answer.contains("Nothing is saved as \"\(id)\"") && answer.contains("without fetching it again"))
        await #expect(throws: ToolResultReadError.self, "It was saved once") {
            try await tool.call(.init(id: "result-1a2b3c4d", column: "ml", operation: "total"), context: ToolContext())
        }
    }

    @Test
    func theNewestResultIsFoundUnlessItIsOld() async {
        let store = InMemoryToolResultStore()
        let start = Date()
        #expect(await store.newestId(savedSince: start) == nil)
        await store.save("a", id: "first")
        await store.save("b", id: "second")
        #expect(await store.newestId(savedSince: start) == "second")
        await store.save("a", id: "first")
        #expect(await store.newestId(savedSince: start) == "first")
        #expect(await store.ids(savedSince: start) == ["first", "second"])
        #expect(await store.newestId(savedSince: Date().addingTimeInterval(60)) == nil)
    }

    @Test
    func withoutTheToolNothingChanges() async {
        let policy = ToolResultPolicy(maxTokens: 500, store: InMemoryToolResultStore())
        let text = await policy.bound(Self.month(), toolName: "t", readerAvailable: false)
        #expect(text.contains("Only the start is shown here."))
    }

    @Test
    func articlesWithAScoreStayText() async {
        let rows = (0..<60).map { #"{"score":\#($0),"body":"\#(String(repeating: "words ", count: 40))"}"# }
        let policy = ToolResultPolicy(maxTokens: 500, store: InMemoryToolResultStore())
        let text = await policy.bound(
            "[\(rows.joined(separator: ","))]", toolName: "t", readerAvailable: false, queryAvailable: true
        )
        #expect(text.contains("Only the start is shown here."))
    }

    @Test
    func aCrowdedTurnShortensTheDescriptionAndKeepsTheOffer() async throws {
        let policy = ToolResultPolicy(maxTokens: 800, store: InMemoryToolResultStore())
        let text = await policy.bound(Self.month(), toolName: "t", readerAvailable: false, queryAvailable: true)
        let short = try #require(ToolResultDigest.shrink(text, to: 200, tokenCounter: policy.tokenCounter))
        #expect(policy.tokenCounter.count(text: short) <= 210)
        #expect(short.contains("- hydration.total_ml: 1,000 to 1,199, average 1,099.5, sum of the 200 rows 219,900"))
        #expect(ToolResultDigest.queryReference(in: short) == ToolResultDigest.queryReference(in: text))
        // Shortened again as the chat grows.
        #expect(ToolResultDigest.shrink(short, to: 150, tokenCounter: policy.tokenCounter) != nil)
    }

    /// The lookups listed before it left a week little room, and the note
    /// and the total were what got left out.
    @Test
    func aCrowdedResultKeepsItsNoteAndItsTotals() async throws {
        let days = (14...20).map {
            #"{"date":"2026-12-\#($0)","drinks":{"ml":{"sum":\#($0)}},"goal_ml":3000,"total_ml":\#($0 * 100)}"#
        }
        let result = JSONValue.object([
            "asked_with": .object(["limit": .integer(10)]),
            "computed": .string("Worked out for you: total_ml: total 11900, average 1700."),
            "note": .string("The user asked about a month."),
            "text": .string("[\(days.joined(separator: ","))]"),
        ])
        let text = try #require(String(bytes: JSONEncoder().encode(result), encoding: .utf8))
        let policy = ToolResultPolicy(maxTokens: 190, store: InMemoryToolResultStore())
        let shown = await policy.bound(text, toolName: "t", readerAvailable: false, queryAvailable: true)
        #expect(shown.contains("\nThe user asked about a month.\n"))
        #expect(shown.contains("- total_ml: 1,400 to 2,000, average 1,700, sum of the 7 rows 11,900"))
        let total = try #require(shown.range(of: "- total_ml"))
        let inside = try #require(shown.range(of: "- drinks.ml.sum"))
        #expect(total.lowerBound < inside.lowerBound)
        #expect(shown.range(of: "- goal_ml").map { $0.lowerBound > inside.lowerBound } ?? true)
    }

    @Test
    func aResultThatIsGoneSaysSo() async {
        await #expect(throws: ToolResultReadError.self) {
            try await QueryResultTool(store: InMemoryToolResultStore()).call(
                .init(id: "result-1a2b3c4d", column: "a", operation: "total"), context: ToolContext()
            )
        }
    }

    // MARK: - Offering it

    static func names(offeredFor message: String) async throws -> [String] {
        func tool(_ name: String, _ description: String) -> AnyTool {
            AnyTool(definition: ToolDefinition(
                name: name, description: description, inputSchema: .object(properties: [:])
            )) { _, _ in .null }
        }
        let assembled = await DefaultContextAssembler(unrankedFillLimit: 0, ranksToolsThatFit: true).assemble(
            systemPrompt: nil,
            tools: [
                tool("get_hydration", "Get the water the user drank"),
                tool("send_email", "Send an email"),
                AnyTool(QueryResultTool()),
            ],
            state: AgentState(messages: [.user(message)]),
            budget: ContextBudget(total: 8192)
        )
        return assembled.tools.map(\.name)
    }

    @Test
    func theToolIsOfferedWithToolsThatReturnData() async throws {
        #expect(try await Self.names(offeredFor: "how much water did I drink") == ["get_hydration", "query_result"])
        #expect(try await Self.names(offeredFor: "tell me a joke").isEmpty)
    }

    /// Apple's model wrote 13 of an id's 16 characters, three times over.
    @Test
    func aMiscopiedIdFindsItsResult() async {
        let store = InMemoryToolResultStore()
        let id = ToolResultDigest.reference(for: "one")
        #expect(id.count == "result-".count + 8)
        await store.save("one", id: id)
        await store.save("two", id: ToolResultDigest.reference(for: "two"))
        #expect(await store.text(id: String(id.dropLast())) == "one")
        #expect(await store.text(id: String(id.dropLast(4))) == nil)
        #expect(await store.text(id: "result-1") == nil)
    }
}
