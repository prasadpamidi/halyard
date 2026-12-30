import Foundation
@testable import Halyard
import HalyardTesting
import Testing

/// A choice that doesn't fit is refused with what to pass instead, never
/// answered as if it had been another question.
struct TableQueryTests {
    static func tables() throws -> [ResultTable] {
        try #require(ResultTables(text: WeekLayouts.all[2].text)).tables
    }

    @Test
    func unknownColumnListsTheChoices() throws {
        let error = TableQueryError.unknownColumn(
            "water", choices: ["hydration.goal_ml", "hydration.total_ml"]
        )
        #expect(throws: error) {
            try TableQuery(column: "water", operation: .total).answer(from: Self.tables())
        }
        #expect(error.description.contains("hydration.total_ml"))
    }

    @Test
    func aShortNameFindsItsColumn() throws {
        #expect(try TableQuery(column: "Total_ml", operation: .total).answer(from: Self.tables()).value == 14700)
    }

    @Test
    func aNameTwoTablesShareHasToSayWhich() throws {
        let tables = try #require(ResultTables(text: """
        {"water":[{"date":"2026-12-01","ml":1},{"date":"2026-12-02","ml":2}],
         "coffee":[{"date":"2026-12-01","ml":5},{"date":"2026-12-02","ml":6}]}
        """)).tables
        #expect(throws: TableQueryError.ambiguousColumn("ml", choices: ["coffee.ml", "water.ml"])) {
            try TableQuery(column: "ml", operation: .total).answer(from: tables)
        }
        #expect(try TableQuery(column: "water.ml", operation: .total).answer(from: tables).value == 3)
    }

    @Test
    func choicesThatDontFitAreRefused() throws {
        let tables = try Self.tables()
        #expect(throws: TableQueryError.needsDate) {
            try TableQuery(column: "total_ml", operation: .valueOnDate).answer(from: tables)
        }
        #expect(throws: TableQueryError.dateNotUsed(.average)) {
            try TableQuery(column: "total_ml", operation: .average, date: "2026-12-14").answer(from: tables)
        }
        #expect(throws: TableQueryError.needsThreshold(.countBelow)) {
            try TableQuery(column: "total_ml", operation: .countBelow).answer(from: tables)
        }
        #expect(throws: TableQueryError.self) {
            try TableQuery(column: "date", operation: .total).answer(from: tables)
        }
    }

    /// "What was August?" was answered with "There is no row for
    /// 2026-08-01".
    @Test
    func rowsForMonthsAnswerQuestionsAboutMonths() throws {
        let tables = try #require(ResultTables(text: """
        {"months":[{"month":"2026-07","revenue":18200},{"month":"2026-08","revenue":19750},
                   {"month":"2026-09","revenue":17900},{"month":"2026-10","revenue":21300}]}
        """)).tables
        for date in ["2026-08-01", "2026-08-15", "2026-08"] {
            let answer = try TableQuery(column: "revenue", operation: .valueOnDate, date: date).answer(from: tables)
            #expect(answer.value == 19750)
            #expect(answer.text == "revenue in 2026-08: 19,750.")
        }
        let none = try TableQuery(column: "revenue", operation: .valueOnDate, date: "2026-03-01").answer(from: tables)
        #expect(none.value == nil && none.text.hasPrefix("There is no row for 2026-03-01."))

        func total(from first: String, to last: String) throws -> Double? {
            try TableQuery(column: "revenue", operation: .total, span: .init(first: first, last: last))
                .answer(from: tables).value
        }
        #expect(try total(from: "2026-08-01", to: "2026-08-31") == 19750)
        #expect(try total(from: "2026-08-01", to: "2026-09-30") == 37650)

        func newest(_ count: Int, _ unit: TableQuery.Period.Unit) throws -> Double? {
            try TableQuery(column: "revenue", operation: .total, period: .init(count: count, unit: unit))
                .answer(from: tables).value
        }
        #expect(try newest(2, .months) == 39200)
        #expect(try newest(12, .months) == 77150)
        #expect(throws: TableQueryError.self) { try newest(7, .days) }
    }

    @Test
    func aPeriodCountsDaysBackFromTheNewestRow() throws {
        let tables = try Self.tables()
        func total(_ count: Int, _ unit: TableQuery.Period.Unit) throws -> TableAnswer {
            try TableQuery(column: "total_ml", operation: .total, period: .init(count: count, unit: unit))
                .answer(from: tables)
        }
        #expect(try total(2, .days).text == "Total hydration.total_ml: 4,050. Over 2026-12-19 to 2026-12-20, 2 rows.")
        #expect(try total(1, .weeks).value == 14700)
        #expect(try total(0, .days).value == 14700, "A model that writes 0 means no period")
        #expect(try total(.max, .months).value == 14700)
    }

    @Test
    func aPeriodTheDataOnlyPartlyCoversSaysSo() throws {
        let tables = try #require(ResultTables(text: """
        {"entries":[{"date":"2026-12-23","mood":3},{"date":"2026-12-23","mood":5}]}
        """)).tables
        let answer = try TableQuery(column: "mood", operation: .average, period: .init(count: 1, unit: .months))
            .answer(from: tables)
        #expect(answer.text.hasSuffix("Over 2026-11-24 to 2026-12-23, 2 rows, all from 2026-12-23."))
    }

    @Test
    func aThresholdThatIsMetExactlyIsSaid() throws {
        let answer = try TableQuery(column: "total_ml", operation: .countAbove, threshold: 2300)
            .answer(from: Self.tables())
        #expect(answer.value == 2)
        #expect(answer.text.contains("2 of 7 rows have hydration.total_ml above 2,300, and 1 more exactly 2,300"))
    }

    @Test
    func aDayOutsideTheDataSaysWhatThereIs() throws {
        let answer = try TableQuery(column: "total_ml", operation: .valueOnDate, date: "2026-12-01")
            .answer(from: Self.tables())
        #expect(answer.value == nil)
        #expect(answer.text == "There is no row for 2026-12-01. The data covers 2026-12-14 to 2026-12-20.")
    }
}

// MARK: - TableQueryFormTests

struct TableQueryFormTests {
    // MARK: Internal

    @Test
    func theFormListsTheColumns() throws {
        let form = try Self.form()
        #expect(form.columns == ["hydration.goal_ml", "hydration.total_ml"])
        #expect(form.instructions.contains("- hydration.total_ml: 1,200 to 2,850"))
        #expect(!form.instructions.contains("Today"))
    }

    /// 7 PM on the 20th in California, already the 21st in UTC.
    @Test
    func theModelIsToldTheUsersDayWhenItHasToReadTheTime() throws {
        let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let text = TableQueryForm.timeInstructions(now: Date(timeIntervalSince1970: 1_797_822_000), timeZone: pacific)
        #expect(text.contains("Today is 2026-12-20, yesterday was 2026-12-19, the day before that 2026-12-18."))
    }

    @Test
    func everyFigureIsGivenUnderItsName() throws {
        let answer = try Self.form().answer(columns: ["hydration.total_ml"], details: .init(numbers: [2100]))
        #expect(answer.hasPrefix("Over all 7 rows (2026-12-14 to 2026-12-20).\nSum of the 7 rows: 14,700. "))
        #expect(answer.contains(" Average hydration.total_ml: 2,100. "))
        #expect(answer.contains("Average hydration.total_ml: 2,100."))
        #expect(answer.contains("Highest hydration.total_ml: 2,850 (on "))
        #expect(answer.contains("Lowest hydration.total_ml: 1,200 (on "))
        #expect(answer.contains("of 7 rows have hydration.total_ml above 2,100"))
        #expect(answer.contains("of 7 rows have hydration.total_ml below 2,100"))
    }

    @Test
    func aShortTimeListsEachDay() throws {
        let form = try Self.form()
        let recent = try form.answer(
            columns: ["hydration.total_ml"], details: .init(times: [.newest(.init(count: 2, unit: .days))])
        )
        let list = try #require(recent.components(separatedBy: "Each hydration.total_ml: ").last)
        #expect(list.contains("2026-12-19: ") && list.contains("2026-12-20: ") && !list.contains("2026-12-18"))
        // The first column alone, and 14 rows in all.
        let many = try form.answer(
            columns: ["hydration.total_ml", "hydration.goal_ml"], details: .init(times: [
                .newest(.init(count: 1, unit: .weeks)), .newest(.init(count: 1, unit: .weeks)),
                .newest(.init(count: 1, unit: .weeks)),
            ])
        )
        #expect(many.components(separatedBy: "Each hydration.total_ml").count - 1 == 2)
        #expect(!many.contains("Each hydration.goal_ml"))
        #expect(try !form.answer(columns: [], details: .init()).contains("Each "), "It didn't choose")
    }

    @Test
    func aLongTimeListsNoDays() throws {
        let rows = (1 ... 15).map { #"{"date":"2026-12-\#(String(format: "%02d", $0))","ml":\#($0)}"# }
        let form = try #require(ResultTables(text: "[\(rows.joined(separator: ","))]").flatMap { TableQueryForm($0) })
        #expect(try !form.answer(columns: ["ml"], details: .init()).contains("Each ml"))
        #expect(try form.answer(columns: ["ml"], details: .init(times: [.newest(.init(count: 2, unit: .weeks))]))
            .contains("Each ml: 2026-12-02: 2; "))
    }

    @Test
    func aDayIsAnsweredWithItsValueAlone() throws {
        let form = try Self.form()
        let day = try form.answer(columns: ["hydration.total_ml"], details: .init(times: [.day("2026-12-14")]))
        #expect(day == "hydration.total_ml on 2026-12-14: 2,100.")
        let missing = try form.answer(columns: ["hydration.total_ml"], details: .init(times: [.day("2026-10-01")]))
        #expect(missing.hasPrefix("There is no row for 2026-10-01."))
    }

    @Test
    func columnsOfOneTableShareTheirScope() throws {
        let answer = try Self.form().answer(columns: [], details: .init())
        #expect(answer.contains("Average hydration.goal_ml") && answer.contains("Average hydration.total_ml"))
        #expect(answer.components(separatedBy: "Over all 7 rows").count == 2)
    }

    @Test
    func aColumnNamedOutrightIsFound() throws {
        let health = try #require(QueryFormEval.results["health"].flatMap { ResultTables(text: $0) })
        let form = try #require(TableQueryForm(health))
        #expect(form.columns(namedIn: "Calories three days ago?") == ["nutrition.calories"])
        #expect(form.columns(namedIn: "nutrition.fat_g on average") == ["nutrition.fat_g"])
        #expect(form.columns(namedIn: "What's the least fat I ate?") == ["nutrition.fat_g"])
        #expect(form.columns(namedIn: "How much did I drink in total?").isEmpty)
        #expect(form.columns(namedIn: "What weight am I aiming for?", partly: true) == [
            "body.goal_weight_kg", "body.weight_kg",
        ])
    }

    @Test
    func aGoalIsComparedInCode() throws {
        let health = try #require(QueryFormEval.results["health"].flatMap { ResultTables(text: $0) })
        let form = try #require(TableQueryForm(health))
        let yesterday = QuestionDetails(times: [.day("2026-12-19")], mentionsGoal: true)
        let expected = "hydration.total_ml, 1,600, is 1,200 below hydration.goal_ml, 2,800."
        #expect(try form.answer(columns: ["hydration.total_ml"], details: yesterday).hasSuffix(expected))
        #expect(try form.answer(columns: ["hydration.goal_ml"], details: yesterday).hasSuffix(expected))
        let steps = try form.answer(columns: ["activity.steps"], details: .init(mentionsGoal: true))
        #expect(steps.contains("activity.steps was at or above activity.goal_steps in "))
        #expect(QuestionDetails(reading: "Did I hit my water goal?").mentionsGoal)
        #expect(!QuestionDetails(reading: "How much did I drink?").mentionsGoal)
        // Two readiness figures and no goal beside them.
        #expect(try !form.answer(columns: ["readiness.score"], details: yesterday).contains("below"))
    }

    @Test
    func aFormKnowsWhichTimesItHasRowsFor() throws {
        let text = #"{"days":[{"date":"2026-12-23","kg":73.5},{"date":"2026-12-29","kg":73.4}]}"#
        let form = try #require(ResultTables(text: text).flatMap { TableQueryForm($0) })
        #expect(form.hasRows(in: [.day("2026-12-23")]))
        #expect(!form.hasRows(in: [.day("2026-12-01")]))
        #expect(form.hasRows(in: [.day("2026-12-01"), .day("2026-12-29")]))
        #expect(!form.hasRows(in: [.span(from: "2026-12-01", to: "2026-12-07")]))
        #expect(form.hasRows(in: [.span(from: "2026-12-01", to: "2026-12-23")]))
        #expect(form.hasRows(in: [.newest(.init(count: 2, unit: .days))]))
        let months = #"{"months":[{"month":"2026-11","kg":74},{"month":"2026-12","kg":73}]}"#
        #expect(try #require(ResultTables(text: months).flatMap { TableQueryForm($0) }).hasRows(in: [.day("2026-12-01")]))
        let undated = #"{"shops":[{"name":"A","staff":3},{"name":"B","staff":5}]}"#
        #expect(try #require(ResultTables(text: undated).flatMap { TableQueryForm($0) }).hasRows(in: [.day("2026-12-01")]))
    }

    @Test
    func aTimeIsFoundInAnotherResultOfTheSameLookup() throws {
        func form(_ text: String) throws -> TableQueryForm {
            try #require(ResultTables(text: text).flatMap { TableQueryForm($0) })
        }
        let latest = try form(#"{"days":[{"date":"2026-12-29","kg":73.4}]}"#)
        let before = try form(#"{"days":[{"date":"2026-12-01","kg":73.9}]}"#)
        let asked: [QuestionTime] = [.day("2026-12-01"), .day("2026-12-29")]
        #expect(latest.times(asked, onlyIn: before) == [.day("2026-12-01")])
        #expect(latest.times([.day("2026-11-01")], onlyIn: before).isEmpty)
        #expect(try latest.times(asked, onlyIn: form(#"{"days":[{"date":"2026-12-01","ml":9}]}"#)).isEmpty)
        #expect(try latest.times(asked, onlyIn: form(#"{"scales":[{"name":"A","kg":3}]}"#)).isEmpty)
    }

    @Test
    func aTimeIsNotDroppedSilentlyWhenTheDataHasNoDates() throws {
        let shops = try #require(ResultTables(text: #"{"shops":[{"name":"A","staff":3},{"name":"B","staff":5}]}"#))
        let answer = try #require(TableQueryForm(shops)).answer(
            columns: ["staff"], details: .init(times: [.day("2026-12-14")])
        )
        #expect(answer.hasPrefix("The data has no dates, so this covers all of it."))
        #expect(answer.contains("Sum of the 2 rows: 8."))
    }

    // MARK: Private

    private static func form() throws -> TableQueryForm {
        let result = try #require(ResultTables(text: WeekLayouts.all[2].text))
        return try #require(TableQueryForm(result))
    }
}
