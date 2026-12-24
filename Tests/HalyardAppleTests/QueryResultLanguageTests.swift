#if canImport(FoundationModels)

    import Foundation
    import Halyard
    @testable import HalyardApple
    import HalyardTesting
    import XCTest

    /// Whether the model is asked for the time: only when the question
    /// isn't English. Runs no model.
    @available(iOS 26.0, macOS 26.0, *)
    final class QueryResultLanguageTests: XCTestCase {
        // MARK: Internal

        func testShortEnglishQuestionsHaveNoTime() {
            for question in ["Longest flight in km?", "Total train fares?", "Typical daily calorie intake?"] {
                XCTAssertEqual(self.tool().details(question).times, [], question)
            }
        }

        func testOtherLanguagesAreLeftToTheModel() {
            for question in [
                "Wie viele Schritte bin ich gestern gegangen?", "Combien de pas ai-je faits hier ?",
                "¿Cuánta agua bebí el 13 de diciembre?", "Quanti passi ho fatto ieri?",
            ] {
                XCTAssertNil(self.tool().details(question).times, question)
            }
        }

        func testTheUsersWordsComeBeforeTheRewording() {
            let asked = self.tool("Calories eaten in the last week?")
            XCTAssertEqual(asked.details("calories over the month").times, [.newest(.init(count: 1, unit: .weeks))])
            XCTAssertNil(asked.addedTimes("calories yesterday"))
        }

        /// The model's own period is offered beside the whole, not
        /// instead of it.
        func testATimeOnlyTheRewordingNamesIsKeptApart() {
            let followUp = self.tool("And the average?")
            XCTAssertEqual(followUp.details("average water yesterday").times, [])
            XCTAssertEqual(followUp.addedTimes("average water yesterday"), [.day("2026-12-19")])
            XCTAssertNil(self.tool().addedTimes("average water yesterday"))
        }

        /// The model asked for a week's total, then its average, highest and
        /// lowest, and got all of them each time.
        func testFiguresTheTurnHasAreNotGivenTwice() async {
            let given = GivenAnswers()
            let week = "Over the week.\nTotal ml: 5.\nEach ml: 1; 2."
            let first = await given.keep(week, for: "total", id: "a")
            XCTAssertEqual(first, week)
            let fewer = await given.keep("Over the week.\nTotal ml: 5.", for: "average", id: "a")
            XCTAssertNil(fewer)
            let more = await given.keep("Over the week.\nTotal ml: 5.\nTotal cups: 2.", for: "cups", id: "a")
            XCTAssertEqual(more, "Over the week.\nTotal cups: 2.")
            let elsewhere = await given.keep(week, for: "total", id: "b")
            XCTAssertEqual(elsewhere, week)
        }

        // MARK: Private

        private func tool(_ userMessage: String? = nil) -> FoundationModelsQueryResultTool {
            FoundationModelsQueryResultTool(
                userMessage: userMessage, timeZone: QueryFormEval.timeZone, now: { QueryFormEval.now }
            )
        }
    }

#endif
