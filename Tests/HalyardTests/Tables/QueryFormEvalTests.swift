@testable import Halyard
import HalyardTesting
import Testing

struct QueryFormEvalTests {
    /// A question whose label the form doesn't offer, or that has no
    /// answer, would score every model wrong.
    @Test
    func everyLabelCanBeAnsweredFromItsForm() throws {
        for question in QueryFormEval.questions {
            let text = try #require(QueryFormEval.results[question.result])
            let result = try #require(ResultTables(text: text))
            let form = try #require(TableQueryForm(
                result, timeZone: QueryFormEval.timeZone, now: QueryFormEval.now
            ))
            #expect(form.columns.contains(question.query.column), "\(question.text): \(form.columns)")
            #expect(form.instructions.contains("Today is 2026-12-20"))
            let expected = try #require(try question.expected(), "\(question.text)")
            #expect(try QueryFormEval.gives(expected, in: form.answer(question.query)), "\(question.text)")
        }
    }

    @Test
    func anAnswerIsReadPastItsPunctuation() {
        #expect(QueryFormEval.gives(2100, in: "You drank 2,100 ml."))
        #expect(QueryFormEval.gives(2133.33, in: "About 2133 ml a day."))
        #expect(!QueryFormEval.gives(2100, in: "You drank 21 glasses, or 1,200 ml."))
    }
}
