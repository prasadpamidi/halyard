import Foundation
@testable import Halyard
import HalyardTesting
import Testing

struct QuestionTimeTests {
    // MARK: Internal

    /// Today is Sunday 2026-12-20.
    @Test(arguments: [
        ("How much did I drink today?", QuestionTime.day("2026-12-20")),
        ("Yesterday's steps", .day("2026-12-19")),
        ("Calories the day before yesterday?", .day("2026-12-18")),
        ("How did I sleep last night?", .day("2026-12-20")),
        ("Water 3 days ago", .day("2026-12-17")),
        ("Weight a week ago", .day("2026-12-13")),
        ("Steps on Dec 5?", .day("2026-12-05")),
        ("Deep sleep on the 16th of December", .day("2026-12-16")),
        ("Cost on 24 December", .day("2025-12-24")),
        ("Cost on December 24, 2024", .day("2024-12-24")),
        ("HRV on Tuesday", .day("2026-12-15")),
        ("HRV last Sunday", .day("2026-12-13")),
        ("Agua el 2026-12-13", .day("2026-12-13")),
        ("the last two weeks", .newest(.init(count: 2, unit: .weeks))),
        ("over the past fortnight", .newest(.init(count: 2, unit: .weeks))),
        ("the last couple of weeks", .newest(.init(count: 2, unit: .weeks))),
        ("this past week", .newest(.init(count: 1, unit: .weeks))),
        ("this week", .newest(.init(count: 1, unit: .weeks))),
        ("last 10 days", .newest(.init(count: 10, unit: .days))),
        ("the last 3 nights", .newest(.init(count: 3, unit: .days))),
        ("the past year", .newest(.init(count: 12, unit: .months))),
        ("last month", .span(from: "2026-11-01", to: "2026-11-30")),
        ("this month", .span(from: "2026-12-01", to: "2026-12-20")),
        ("in November", .span(from: "2026-11-01", to: "2026-11-30")),
        ("since December 14", .span(from: "2026-12-14", to: "2026-12-20")),
        ("between Dec 1 and Dec 5", .span(from: "2026-12-01", to: "2026-12-05")),
        ("from 2026-12-01 to yesterday", .span(from: "2026-12-01", to: "2026-12-19")),
    ])
    func aTimeIsRead(_ text: String, _ time: QuestionTime) {
        #expect(self.read(text) == [time])
    }

    @Test(arguments: [
        "How much do I drink on average?", "Which day did I drink the least?", "Usual number of drinks per day?",
        "Longest workout time in a single day?", "How many days did I walk under 5000 steps?", "May I see my best?",
    ])
    func aQuestionWithoutATimeHasNone(_ text: String) {
        #expect(self.read(text)?.isEmpty == true)
    }

    @Test(arguments: ["Steps since Easter", "Water on 12/5", "Average for the weekend", "Steps on December 41"])
    func aTimeItCannotReadIsSaid(_ text: String) {
        #expect(self.read(text) == nil)
    }

    @Test
    func twoTimesAreBothRead() {
        #expect(self.read("Did I drink more this week than last week?") == [
            .span(from: "2026-12-14", to: "2026-12-20"), .span(from: "2026-12-07", to: "2026-12-13"),
        ])
        #expect(self.read("today or yesterday?") == [.day("2026-12-20"), .day("2026-12-19")])
    }

    /// The labels of the made-up questions, against what code reads.
    @Test
    func theEvalQuestionsAreReadAsLabelled() throws {
        for question in QueryFormEval.questions where question.text.contains(/^[A-Za-z0-9 ,.?'$-]+$/) {
            guard !["Wie viele", "Combien"].contains(where: question.text.hasPrefix) else {
                continue
            }
            let times = try #require(self.read(question.text), "\(question.text)")
            let result = try #require(QueryFormEval.results[question.result].flatMap { ResultTables(text: $0) })
            let form = try #require(TableQueryForm(
                result, times: times, timeZone: QueryFormEval.timeZone, now: QueryFormEval.now
            ))
            let bare = TableQuery(
                column: question.query.column,
                operation: question.query.operation,
                threshold: question.query.threshold
            )
            let expected = try #require(try question.expected())
            #expect(try QueryFormEval.gives(expected, in: form.answer(bare)), "\(question.text): \(times)")
        }
    }

    @Test
    func theFormAsksOnlyWhatCodeCouldNotRead() throws {
        let result = try #require(QueryFormEval.results["health"].flatMap { ResultTables(text: $0) })
        let day = try #require(TableQueryForm(result, times: [.day("2026-12-19")]))
        let none = try #require(TableQueryForm(result, times: []))
        let unread = try #require(TableQueryForm(result, times: nil))
        #expect(!day.asksForTime && day.operations.contains(.valueOnDate))
        #expect(!none.asksForTime && !none.operations.contains(.valueOnDate))
        #expect(!none.instructions.contains("value_on_date"))
        #expect(unread.asksForTime && unread.instructions.contains("last_unit"))
    }

    @Test
    func aDayWithoutARowIsSaid() throws {
        let result = try #require(QueryFormEval.results["health"].flatMap { ResultTables(text: $0) })
        let form = try #require(TableQueryForm(result, times: [.day("2026-10-01")]))
        let answer = try form.answer(.init(column: "activity.steps", operation: .total))
        #expect(answer.hasPrefix("There is no row for 2026-10-01."))
    }

    // MARK: Private

    private func read(_ text: String) -> [QuestionTime]? {
        QuestionTime.read(text, now: QueryFormEval.now, timeZone: QueryFormEval.timeZone)
    }
}
