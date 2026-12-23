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

    @Test("What the words settle, they settle right")
    func settledByWords() async throws {
        var settled: [TopicDecision: Int] = [:]
        for context in try TopicRoutingEval.load(from: Self.dataset) {
            for item in context.cases {
                if let decision = context.request(for: item).settledByWords {
                    settled[decision, default: 0] += 1
                    #expect(decision == item.expected, "\(context.id): \(item.text)")
                }
            }
        }
        #expect(settled[.newTopic, default: 0] >= 70)
        #expect(settled[.continuesTask, default: 0] >= 3)
    }

    private static let dataset = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("evals/topic-routing.json")
}
