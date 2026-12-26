import Foundation
@testable import Halyard
import Testing

struct ResultTablesTests {
    static let utc = TimeZone(identifier: "UTC") ?? .current

    /// The column with the week's water, which each layout names its own way.
    static func water(in tables: ResultTables) throws -> String {
        let names = ResultTable.columnChoices(in: tables.tables).map(\.name)
        return try #require(names.first { name in
            ["total_ml", "hydration.total_ml", "hydration_ml", "water", "water_ml", "logs.ml.total"].contains(name)
        }, "\(names)")
    }

    static func ask(
        _ tables: ResultTables,
        _ column: String,
        _ operation: TableQuery.Operation,
        date: String? = nil,
        last: TableQuery.Period? = nil,
        threshold: Double? = nil
    ) throws -> TableAnswer {
        try TableQuery(column: column, operation: operation, date: date, period: last, threshold: threshold)
            .answer(from: tables.tables, timeZone: self.utc)
    }

    @Test(arguments: WeekLayouts.all.indices)
    func everyLayoutGivesTheSameWeek(_ index: Int) throws {
        let (name, text) = WeekLayouts.all[index]
        let tables = try #require(ResultTables(text: text), "\(name)")
        let water = try Self.water(in: tables)
        let gap = name.hasPrefix("09")

        #expect(try Self.ask(tables, water, .total).value == (gap ? 12800 : 14700), "\(name)")
        #expect(try Self.ask(tables, water, .average).value == (gap ? 12800 / 6 : 2100), "\(name)")
        let highest = try Self.ask(tables, water, .highest)
        #expect(highest.value == 2850 && highest.text.contains("on 2026-12-20"), "\(name): \(highest.text)")
        let lowest = try Self.ask(tables, water, .lowest)
        #expect(lowest.value == 1200 && lowest.text.contains("on 2026-12-19"), "\(name): \(lowest.text)")
        #expect(try Self.ask(tables, water, .valueOnDate, date: "2026-12-18").value == 2300, "\(name)")
        #expect(try Self.ask(tables, water, .countBelow, threshold: 2000).value == (gap ? 2 : 3), "\(name)")
        #expect(
            try Self.ask(tables, water, .total, last: .init(count: 3, unit: .days)).value == 6350,
            "\(name)"
        )
    }

    @Test(arguments: WeekLayouts.all.indices)
    func layoutsSurviveAnMCPTextWrapper(_ index: Int) throws {
        let (name, text) = WeekLayouts.all[index]
        let plain = try #require(ResultTables(text: text))
        for wrapped in [
            JSONValue.object(["text": .string(text)]),
            .array([.object(["type": .string("text"), "text": .string(text)])]),
            .object(["status": .integer(200), "body": .string(text)]),
        ] {
            let sent = try #require(String(bytes: JSONEncoder().encode(wrapped), encoding: .utf8))
            let tables = try #require(ResultTables(text: sent), "\(name)")
            #expect(tables.tables.map(\.rows) == plain.tables.map(\.rows), "\(name)")
        }
    }

    @Test
    func aMissingDayIsSaidAndNotCountedAsZero() throws {
        let tables = try #require(ResultTables(text: WeekLayouts.all[8].text))
        let average = try Self.ask(tables, "total_ml", .average)
        #expect(average.text.contains("1 had no value"))
        let day = try Self.ask(tables, "total_ml", .valueOnDate, date: "2026-12-17")
        #expect(day.value == nil)
        #expect(day.text == "No total_ml was recorded on 2026-12-17.")
    }

    @Test
    func aListInsideEachDayIsATableOfItsOwn() throws {
        let tables = try #require(ResultTables(text: WeekLayouts.all[13].text))
        #expect(tables.tables.map(\.name) == ["days", "days.logs"])
        #expect(tables.tables[1].rows.count == 14)
        let day = try Self.ask(tables, "ml", .valueOnDate, date: "2026-12-14")
        #expect(day.value == 2100)
        #expect(day.text == "ml on 2026-12-14, 2 entries: 1,050; 1,050. Total 2,100, average 1,050.")
    }

    @Test
    func tablesWithoutDatesNameTheRow() throws {
        let tables = try #require(ResultTables(text: """
        [{"name":"Oats","price":"$3.50"},{"name":"Rice","price":"$2.25"},{"name":"Olive oil","price":"$1,012.00"}]
        """))
        #expect(try Self.ask(tables, "price", .highest).text == "Highest price: $1,012 (Olive oil). Over all 3 rows.")
        #expect(throws: TableQueryError.noDays("result")) {
            try Self.ask(tables, "price", .total, last: .init(count: 7, unit: .days))
        }
    }

    @Test
    func codesAndMixedUnitsAreNotNumbers() throws {
        let tables = try #require(ResultTables(text: """
        [{"code":"007","id":1,"load":"5 kg","phone":"4155550100"},{"code":"012","id":2,"load":"9 lb","phone":"4155550101"}]
        """))
        #expect(tables.tables[0].numberColumns.isEmpty)
    }

    @Test
    func aTimeWithAZoneFallsOnTheUsersDay() throws {
        let tables = try #require(ResultTables(text: """
        [{"at":"2026-12-15T03:30:00Z","ml":300},{"at":"2026-12-15T20:00:00Z","ml":500},{"at":"2026-12-14T20:00:00Z","ml":200}]
        """))
        let query = TableQuery(column: "ml", operation: .valueOnDate, date: "2026-12-14")
        let pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
        #expect(try query.answer(from: tables.tables, timeZone: pacific).value == 500)
        #expect(try query.answer(from: tables.tables, timeZone: Self.utc).value == 200)
    }

    @Test
    func rowsAreForTheDayTheyHappenedNotTheDayTheyWereSaved() throws {
        let tables = try #require(ResultTables(text: """
        [{"created_at":"2026-12-20","day":"2026-12-01","ml":1},{"created_at":"2026-12-20","day":"2026-12-02","ml":2}]
        """))
        #expect(tables.tables[0].dateColumn == "day")
    }

    @Test(arguments: ["The weather is fine.", "42", "", "{", "[1,2", #"{"error":"not found"}"#, "[]", "[{}]", "null"])
    func textWithoutRowsHasNoTables(_ text: String) {
        #expect(ResultTables(text: text)?.tables.isEmpty ?? true)
    }

    @Test
    func proseAroundAScrapOfJSONIsLeftAlone() {
        let text = String(repeating: "A long explanation of the format. ", count: 20) + #"[{"a":1},{"a":2}]"#
        #expect(ResultTables(text: text) == nil)
    }

    @Test
    func argumentsBesideTheDataAreNotARow() throws {
        let text = #"""
        Asked with: {"start_date":"2026-12-17"}

        {"result":{"days":[{"date":"2026-12-17","water":{"total_ml":2000}},{"date":"2026-12-18","water":{"total_ml":1500}}]}}
        """#
        let result = try #require(ResultTables(text: text))
        #expect(result.tables.map(\.name) == ["days"])
        #expect(result.tables[0].columns.map(\.name) == ["date", "water.total_ml"])
    }

    @Test
    func aRecordOnEachLineIsATable() throws {
        let result = try #require(ResultTables(text: "{\"day\":\"2026-12-17\",\"n\":1}\n{\"day\":\"2026-12-18\",\"n\":2}"))
        #expect(result.tables.map(\.rows.count) == [2])
    }

    /// Apple's model misread a bare 16080 in most of its answers.
    @Test("Numbers are written with separators, years and ids aren't")
    func separators() {
        func shown(_ value: Double, in column: String = "total_ml") -> String {
            ResultTable.Column(name: column, kind: .number).shown(value)
        }
        #expect(shown(16080) == "16,080")
        #expect(shown(1_234_567.891) == "1,234,567.89")
        #expect(shown(-12345.5) == "-12,345.5")
        #expect(shown(999) == "999")
        #expect(shown(2026, in: "year") == "2026")
        #expect(shown(12345, in: "order_id") == "12345")
    }

    @Test(arguments: WeekLayouts.all.indices)
    func aChartGetsTheWeek(_ index: Int) throws {
        let main = try #require(ResultTables(text: WeekLayouts.all[index].text)?.main)
        #expect(main.rows.count == 7 && main.dateColumn != nil, "\(WeekLayouts.all[index].name)")
    }

    @Test
    func rowsPastTheLimitAreSaid() throws {
        let rows = (0..<30).map { #"{"n":\#($0)}"# }.joined(separator: ",")
        let tables = try #require(ResultTables(text: "[\(rows)]", maximumRows: 10))
        #expect(try Self.ask(tables, "n", .total).text.contains("Only the first 10 of 30 rows were read."))
    }

    @Test
    func civilDaysCountAcrossMonthsAndLeapYears() {
        #expect(TableDay.adding(-1, to: "2024-03-01") == "2024-02-29")
        #expect(TableDay.adding(-1, to: "2026-01-01") == "2025-12-31")
        #expect(TableDay.number(of: "1970-01-01") == 0)
        for number in stride(from: -200_000, to: 200_000, by: 37) {
            #expect(TableDay.number(of: TableDay.text(of: number)) == number)
        }
    }
}
