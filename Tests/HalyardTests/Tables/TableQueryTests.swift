import Foundation
@testable import Halyard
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

    @Test
    func aPeriodCountsDaysBackFromTheNewestRow() throws {
        let tables = try Self.tables()
        func total(_ count: Int, _ unit: TableQuery.Period.Unit) throws -> TableAnswer {
            try TableQuery(column: "total_ml", operation: .total, period: .init(count: count, unit: unit))
                .answer(from: tables)
        }
        #expect(try total(2, .days).text == "Total hydration.total_ml: 4050. Over 2026-12-19 to 2026-12-20, 2 rows.")
        #expect(try total(1, .weeks).value == 14700)
        #expect(try total(0, .days).value == 14700, "A model that writes 0 means no period")
        #expect(try total(.max, .months).value == 14700)
    }

    @Test
    func aThresholdThatIsMetExactlyIsSaid() throws {
        let answer = try TableQuery(column: "total_ml", operation: .countAbove, threshold: 2300)
            .answer(from: Self.tables())
        #expect(answer.value == 2)
        #expect(answer.text.contains("2 of 7 rows have hydration.total_ml above 2300, and 1 more exactly 2300"))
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
    static func form() throws -> TableQueryForm {
        let result = try #require(ResultTables(text: WeekLayouts.all[2].text))
        let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
        // 7 PM on the 20th in California, already the 21st in UTC.
        return try #require(TableQueryForm(result, timeZone: pacific, now: Date(timeIntervalSince1970: 1_797_822_000)))
    }

    @Test
    func theFormListsTheColumnsAndTheUsersDay() throws {
        let form = try Self.form()
        #expect(form.columns == ["hydration.goal_ml", "hydration.total_ml"])
        #expect(form.instructions.contains("Today is 2026-12-20."))
        #expect(form.instructions.contains("- hydration.total_ml: 1200 to 2850"))
    }

    @Test
    func aStrayDateIsAnsweredBothWays() throws {
        let answer = try Self.form().answer(
            TableQuery(column: "hydration.total_ml", operation: .total, date: "2026-12-14")
        )
        #expect(answer.contains("Total hydration.total_ml: 14700."))
        #expect(answer.contains("hydration.total_ml on 2026-12-14: 2100."))
    }

    @Test
    func theOverviewAnswersWithoutTheModel() throws {
        #expect(try Self.form().overview.contains(
            "hydration.total_ml: highest 2850, lowest 1200, average 2100, total 14700."
        ))
    }
}
