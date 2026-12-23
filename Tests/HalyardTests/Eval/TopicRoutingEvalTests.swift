import Foundation
import Halyard
import HalyardTesting
import Testing

@Suite("Topic routing on labelled messages (T6)")
struct TopicRoutingEvalTests {
    @Test("The word rules, scored")
    func rules() async throws {
        let contexts = try TopicRoutingEval.load(from: Self.dataset)
        #expect(contexts.flatMap(\.cases).count > 250)
        let outcomes = await TopicRoutingEval.run(RuleTopicRouter(), name: "word rules", on: contexts)
        print(TopicRoutingEval.report(outcomes))
    }

    private static let dataset = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("evals/topic-routing.json")
}
