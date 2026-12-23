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

    @Test("A message the words settle never needed the server")
    func settledByWords() async throws {
        let contexts = try TopicRoutingEval.load(from: Self.dataset)
        var settled = 0
        for context in contexts {
            for item in context.cases {
                let request = context.request(for: item)
                if request.standsAlone {
                    settled += 1
                    #expect(item.expected == .newTopic, "\(context.id): \(item.text)")
                }
            }
        }
        #expect(settled >= 70)
    }

    private static let dataset = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("evals/topic-routing.json")
}
