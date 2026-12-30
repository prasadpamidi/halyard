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

        /// The model fetched the latest weight and the one of four weeks ago,
        /// then asked about the latest. Runs no model.
        func testADayIsFoundInAnotherResultOfTheTurn() async throws {
            func form(_ text: String) throws -> TableQueryForm {
                try XCTUnwrap(ResultTables(text: text).flatMap { TableQueryForm($0) })
            }
            let latest = #"{"days":[{"date":"2026-12-20","kg":73.4}]}"#
            let before = #"{"days":[{"date":"2026-11-22","kg":73.9}]}"#
            let store = InMemoryToolResultStore()
            let tool = self.tool("Is my weight up from four weeks ago?", store: store)
            await store.save(latest, id: "result-0a0a0a0a")
            let alone = await tool.others(than: "result-0a0a0a0a", question: "kg", form: try form(latest))
            XCTAssertTrue(alone.isEmpty)
            XCTAssertTrue(tool.lacksRows("kg", form: try form(latest), others: alone))
            await store.save(before, id: "result-0b0b0b0b")
            let others = await tool.others(than: "result-0a0a0a0a", question: "kg", form: try form(latest))
            XCTAssertEqual(others.count, 1)
            XCTAssertFalse(tool.lacksRows("kg", form: try form(latest), others: others))
            let details = tool.details("kg")
            let answer = try tool.answers(form(latest), others: others, columns: ["kg"], details: details)
            XCTAssertEqual(answer.count, 1)
            XCTAssertTrue(answer[0].contains("73.9"), answer[0])
            XCTAssertFalse(answer[0].contains("no row"), answer[0])
        }

        /// The model asked for a week's total, then its average, highest and
        /// lowest, and got all of them each time.
        func testFiguresTheTurnHasAreNotGivenTwice() async {
            let given = GivenAnswers()
            let figures = "Sum of the 2 rows: 3. Average ml: 1.5."
            let week = "Over the week.\n\(figures)\nEach ml: 1; 2."
            let first = await given.keep(week, for: "total", id: "a")
            XCTAssertEqual(first, week)
            let fewer = await given.keep("Over the week.\n\(figures)", for: "average", id: "a")
            XCTAssertNil(fewer)
            let besides = await given.keep("Over the week.\n\(figures)\nSum of the 2 rows: 4. Average cups: 2.", for: "daily", id: "a")
            XCTAssertNil(besides, "The best column's figures were given, so cups would pass for them")
            let goal = await given.keep("Over the week.\n\(figures)\nml was below goal.", for: "goal", id: "a")
            XCTAssertEqual(goal, "Over the week.\nml was below goal.")
            let litres = await given.keep("Over the week.\nAverage litres: 1.\n\(figures)", for: "litres", id: "a")
            XCTAssertEqual(litres, "Over the week.\nAverage litres: 1.")
            let elsewhere = await given.keep(week, for: "total", id: "b")
            XCTAssertEqual(elsewhere, week)
        }

        /// Runs no model: one result is too short to have been saved, the
        /// other has no numbers to pick from.
        func testAMadeUpIdMeansTheDataOfThisTurn() async throws {
            let store = InMemoryToolResultStore()
            await store.save("Sunny all week.", id: "result-0a0a0a0a")
            let tool = FoundationModelsQueryResultTool(store: store, userMessage: "How much water?")
            let nothing = try await tool.call(.init(id: "latest", question: "total water"), context: ToolContext())
            XCTAssertTrue(nothing.answer.hasPrefix("Nothing is saved as \"latest\""), nothing.answer)
            await store.save("Rain all week.", id: "result-0b0b0b0b")
            do {
                _ = try await tool.call(.init(id: "latest", question: "total water"), context: ToolContext())
                XCTFail("Expected noTables")
            } catch {
                XCTAssertEqual(error as? TableQueryError, .noTables("result-0b0b0b0b"))
            }
        }

        // MARK: Private

        private func tool(
            _ userMessage: String? = nil,
            store: any ToolResultStore = InMemoryToolResultStore.shared
        ) -> FoundationModelsQueryResultTool {
            FoundationModelsQueryResultTool(
                store: store, userMessage: userMessage, timeZone: QueryFormEval.timeZone, now: { QueryFormEval.now }
            )
        }
    }

#endif
