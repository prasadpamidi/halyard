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
            let form = try #require(TableQueryForm(result, timeZone: QueryFormEval.timeZone))
            #expect(form.columns.contains(question.query.column), "\(question.text): \(form.columns)")
            let expected = try #require(try question.expected(), "\(question.text)")
            #expect(expected.isFinite)
        }
    }

    @Test
    func anAnswerIsReadPastItsPunctuation() {
        #expect(QueryFormEval.gives(2100, in: "You drank 2,100 ml."))
        #expect(QueryFormEval.gives(2133.33, in: "About 2133 ml a day."))
        #expect(!QueryFormEval.gives(8, in: "There were 2 drinks on Dec 8, none on 2026-12-08 or December 8th, 2026."))
        #expect(QueryFormEval.gives(8, in: "There were 8 drinks on the 8th of December."))
        #expect(QueryFormEval.gives(8, in: "There were 8 separate drinks on December 8."))
        #expect(!QueryFormEval.gives(8, in: "None on 8 Sept or 8 September."))
        #expect(!QueryFormEval.gives(2100, in: "You drank 21 glasses, or 1,200 ml."))
    }
}
