import Foundation

// MARK: - TableQuery

/// One question about a `ResultTable`, as choices from fixed lists.
///
/// Picking a column and an operation is something a small on-device
/// model does well (Apple's got 46 of 48 right); writing a program that
/// does the same it does not (3 of 48). So the model fills this in, and
/// `answer(from:)` checks every choice and does the arithmetic.
public struct TableQuery: Sendable, Equatable, Codable {
    // MARK: Lifecycle

    public init(
        column: String,
        operation: Operation,
        date: String? = nil,
        period: Period? = nil,
        span: Span? = nil,
        threshold: Double? = nil
    ) {
        self.column = column
        self.operation = operation
        self.date = date
        self.period = period
        self.span = span
        self.threshold = threshold
    }

    // MARK: Public

    public enum Operation: String, Sendable, Codable, CaseIterable {
        case valueOnDate = "value_on_date"
        case highest
        case lowest
        case average
        case total
        case countBelow = "count_below"
        case countAbove = "count_above"
    }

    /// The newest stretch of the table. A count and a unit rather than a
    /// number of days: asked for days, a model turned "the last two
    /// weeks" into 2.
    public struct Period: Sendable, Equatable, Codable {
        // MARK: Lifecycle

        public init(count: Int, unit: Unit) {
            self.count = count
            self.unit = unit
        }

        // MARK: Public

        public enum Unit: String, Sendable, Codable, CaseIterable {
            case days
            case weeks
            case months
        }

        public let count: Int
        public let unit: Unit

        // MARK: Internal

        var days: Int {
            let each =
                switch self.unit {
                case .days: 1
                case .weeks: 7
                case .months: 30
                }
            return min(max(self.count, 0), 36500) * each
        }
    }

    /// The days from `first` to `last`, both `yyyy-MM-dd` and included.
    public struct Span: Sendable, Equatable, Codable {
        // MARK: Lifecycle

        public init(first: String, last: String) {
            self.first = first
            self.last = last
        }

        // MARK: Public

        public let first: String
        public let last: String
    }

    /// As the table names it, or `table.column` when several tables have
    /// a column of that name.
    public let column: String
    public let operation: Operation
    /// `yyyy-MM-dd`, for `valueOnDate` alone.
    public let date: String?
    /// The whole table when `nil`.
    public let period: Period?
    /// Limits the rows to these days, before `period` does.
    public let span: Span?
    /// For `countBelow` and `countAbove`.
    public let threshold: Double?

    /// Works the answer out, or throws a `TableQueryError` whose
    /// description says what to ask for instead.
    ///
    /// - Parameter timeZone: The user's, for rows that carry a moment
    ///   rather than a day.
    public func answer(from tables: [ResultTable], timeZone: TimeZone = .current) throws -> TableAnswer {
        let result = try self.workOut(from: tables, timeZone: timeZone)
        return TableAnswer(
            text: [result.statement, result.scope].compactMap(\.self).joined(separator: " "),
            value: result.value
        )
    }

    // MARK: Internal

    /// An answer with the rows it covers in a sentence of its own, so
    /// that several over the same rows can share it.
    struct WorkedOut {
        let statement: String
        var scope: String?
        let value: Double?
        /// `value` as the statement writes it, and how many rows it is from.
        var shown = ""
        var count = 0
    }

    func workOut(from tables: [ResultTable], timeZone: TimeZone) throws -> WorkedOut {
        let (table, column) = try self.resolve(in: tables)
        if self.operation == .valueOnDate {
            let found = try self.value(on: self.date, of: column, in: table, timeZone: timeZone)
            return WorkedOut(statement: found.text, value: found.value)
        }
        // Ignoring the date would answer another question than the one
        // asked, with nothing to show for it.
        guard self.date == nil else {
            throw TableQueryError.dateNotUsed(self.operation)
        }
        let (rows, scope) = try self.rowsInScope(of: table, timeZone: timeZone)
        return try self.calculate(column, over: rows, of: table, scope: scope, timeZone: timeZone)
    }

    /// The rows of `table` in `span` and `period`, and what to call them.
    func rowsInScope(of table: ResultTable, timeZone: TimeZone) throws -> ([[String: JSONValue]], String) {
        var rows = table.rows
        var scope = "all \(rows.count) rows"
        if let span = table.span(of: rows, timeZone: timeZone) {
            scope += " (\(span))"
        }
        if let span = self.span {
            guard table.dateColumn != nil else {
                throw TableQueryError.noDays(table.name)
            }
            rows = rows.filter { row in
                table.day(of: row, timeZone: timeZone).map(TableDay.firstDay)
                    .map { $0 >= span.first && $0 <= span.last } ?? false
            }
            scope = Self.scope(from: span.first, to: span.last, of: rows, in: table, timeZone: timeZone)
        }
        if let period = self.period, period.days > 0 {
            guard let newest = rows.compactMap({ table.day(of: $0, timeZone: timeZone) }).max(),
                  let first = Self.start(of: period, endingWith: newest) else {
                throw TableQueryError.noDays(table.name)
            }
            rows = rows.filter { table.day(of: $0, timeZone: timeZone).map { $0 >= first } ?? false }
            scope = Self.scope(from: first, to: newest, of: rows, in: table, timeZone: timeZone)
        }
        return (rows, scope)
    }

    /// The one number column this query names.
    func resolve(in tables: [ResultTable]) throws -> (ResultTable, ResultTable.Column) {
        let wanted = self.column.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let all = tables.flatMap { table in table.columns.map { (table, $0) } }
        let exact = all.filter { table, column in
            column.name.lowercased() == wanted || "\(table.name).\(column.name)".lowercased() == wanted
        }
        // `total_ml` for `hydration.total_ml`, when only one ends so.
        let matches = exact.isEmpty ? all.filter { $0.1.name.lowercased().hasSuffix("." + wanted) } : exact
        let choices = ResultTable.columnChoices(in: tables).map(\.name)
        guard let first = matches.first, !wanted.isEmpty else {
            throw TableQueryError.unknownColumn(self.column, choices: choices)
        }
        guard matches.count == 1 else {
            throw TableQueryError.ambiguousColumn(self.column, choices: matches.map { "\($0.0.name).\($0.1.name)" })
        }
        guard first.1.kind == .number || self.operation == .valueOnDate else {
            throw TableQueryError.notANumber(self.column, choices: choices)
        }
        return first
    }

    // MARK: Private

    /// The first day of `period`, or its first month when the rows are for
    /// months. Those can't say anything about days or weeks.
    private static func start(of period: Period, endingWith newest: String) -> String? {
        guard TableDay.isMonth(newest) else {
            return TableDay.adding(1 - period.days, to: newest)
        }
        return period.unit == .months ? TableDay.month(1 - min(period.count, 1200), from: newest) : nil
    }

    /// Says so when the rows cover less than was asked for: a month of
    /// moods that were all from one day was passed on as the month's.
    private static func scope(
        from first: String,
        to last: String,
        of rows: [[String: JSONValue]],
        in table: ResultTable,
        timeZone: TimeZone
    ) -> String {
        let asked = first == last ? first : "\(first) to \(last)"
        let counted = "\(first) to \(last), \(rows.count) \(rows.count == 1 ? "row" : "rows")"
        guard let covered = table.span(of: rows, timeZone: timeZone), covered != asked else {
            return counted
        }
        return "\(counted), all from \(covered)"
    }

    private func value(
        on date: String?,
        of column: ResultTable.Column,
        in table: ResultTable,
        timeZone: TimeZone
    ) throws -> TableAnswer {
        guard let date, TableDay.isDate(date) else {
            throw TableQueryError.needsDate
        }
        guard table.dateColumn != nil else {
            throw TableQueryError.noDays(table.name)
        }
        var day = String(date.prefix(10))
        var found = table.rows.filter { table.day(of: $0, timeZone: timeZone) == day }
        // Rows that are for a month have no days. The answer names the
        // month, so it doesn't pass for the day's.
        let month = String(day.prefix(7))
        if found.isEmpty, day != month {
            found = table.rows.filter { table.day(of: $0, timeZone: timeZone) == month }
            day = found.isEmpty ? day : month
        }
        let span = table.span(of: table.rows, timeZone: timeZone) ?? "no dates"
        guard !found.isEmpty else {
            return TableAnswer(text: "This result has no row for \(day). It covers \(span).", value: nil)
        }
        let when = "\(TableDay.isMonth(day) ? "in" : "on") \(day)"
        let values = found.compactMap { $0[column.name] }
        guard !values.isEmpty else {
            return TableAnswer(text: "No \(column.name) was recorded \(when).", value: nil)
        }
        let numbers = values.compactMap(\.numberValue)
        guard values.count > 1 else {
            let shown = numbers.first.map { column.shown($0) } ?? ResultTable.text(values[0])
            return TableAnswer(text: "\(column.name) \(when): \(shown).", value: numbers.first)
        }
        let listed = values.prefix(12).map { $0.numberValue.map { column.shown($0) } ?? ResultTable.text($0) }
        var text = "\(column.name) \(when), \(values.count) entries: \(listed.joined(separator: "; "))"
        text += values.count > 12 ? " and \(values.count - 12) more." : "."
        guard column.kind == .number else {
            return TableAnswer(text: text, value: nil)
        }
        let total = numbers.reduce(0, +)
        text += " Total \(column.shown(total)), average \(column.shown(total / Double(numbers.count)))."
        return TableAnswer(text: text, value: total)
    }

    private func calculate(
        _ column: ResultTable.Column,
        over rows: [[String: JSONValue]],
        of table: ResultTable,
        scope: String,
        timeZone: TimeZone
    ) throws -> WorkedOut {
        let found = rows.compactMap { row in row[column.name]?.numberValue.map { (row: row, value: $0) } }
        let values = found.map(\.value)
        guard let highest = values.max(), let lowest = values.min() else {
            return WorkedOut(statement: "No \(column.name) was recorded in \(scope).", value: nil)
        }
        let total = values.reduce(0, +)
        let result: Double
        var text: String
        switch self.operation {
        case .highest, .lowest:
            result = self.operation == .highest ? highest : lowest
            text = "\(self.operation == .highest ? "Highest" : "Lowest") \(column.name): \(column.shown(result))"
            let places = found.filter { $0.value == result }.compactMap { table.label(of: $0.row, timeZone: timeZone) }
            if !places.isEmpty {
                text += " (\(places.prefix(5).joined(separator: "; "))"
                text += places.count > 5 ? " and \(places.count - 5) more)" : ")"
            }
        case .average:
            result = total / Double(values.count)
            text = "Average \(column.name): \(column.shown(result))"
        case .total:
            result = total
            text = "Total \(column.name): \(column.shown(result))"
        case .countBelow, .countAbove:
            guard let threshold = self.threshold, threshold.isFinite else {
                throw TableQueryError.needsThreshold(self.operation)
            }
            let below = self.operation == .countBelow
            let count = values.filter { below ? $0 < threshold : $0 > threshold }.count
            result = Double(count)
            text = "\(count) of \(values.count) rows have \(column.name) \(below ? "below" : "above") "
                + column.shown(threshold)
            // "At least 2000" and "more than 2000" are the same choice.
            let equal = values.filter { $0 == threshold }.count
            text += equal > 0 ? ", and \(equal) more exactly \(column.shown(threshold))" : ""
        case .valueOnDate:
            throw TableQueryError.needsDate
        }
        var note = "Over \(scope)"
        note += values.count < rows.count ? "; \(rows.count - values.count) had no value." : "."
        if let whole = table.truncatedFrom {
            note += " Only the first \(table.rows.count) of \(whole) rows were read."
        }
        return WorkedOut(
            statement: text + ".",
            scope: note,
            value: result,
            shown: column.shown(result),
            count: values.count
        )
    }
}

// MARK: - TableAnswer

/// What a `TableQuery` came to: the number, and a sentence that says what
/// was worked out over which rows, so a wrong choice shows.
public struct TableAnswer: Sendable, Equatable, Codable {
    // MARK: Lifecycle

    public init(text: String, value: Double?) {
        self.text = text
        self.value = value
    }

    // MARK: Public

    public let text: String
    /// `nil` when the table has nothing to answer with.
    public let value: Double?
}

// MARK: - TableQueryError

/// A query that can't be answered as asked. The description is for the
/// model: what was wrong, and what to pass instead.
public enum TableQueryError: Error, Sendable, Equatable, CustomStringConvertible {
    case unknownColumn(String, choices: [String])
    case ambiguousColumn(String, choices: [String])
    case notANumber(String, choices: [String])
    case unknownOperation(String)
    case needsDate
    case dateNotUsed(TableQuery.Operation)
    case needsThreshold(TableQuery.Operation)
    case noDays(String)
    case noTables(String)

    // MARK: Public

    public var description: String {
        switch self {
        case let .unknownColumn(name, choices):
            "There is no column \"\(name)\". Number columns: \(Self.listed(choices))."
        case let .ambiguousColumn(name, choices):
            "More than one table has \"\(name)\". Pass one of: \(Self.listed(choices))."
        case let .notANumber(name, choices):
            "\"\(name)\" does not hold numbers. Number columns: \(Self.listed(choices))."
        case let .unknownOperation(name):
            "There is no operation \"\(name)\". Pass one of: "
                + TableQuery.Operation.allCases.map(\.rawValue).joined(separator: ", ") + "."
        case .needsDate:
            "value_on_date needs date, as YYYY-MM-DD."
        case let .dateNotUsed(operation):
            "\(operation.rawValue) works over many rows and takes no date. Leave date out, or use value_on_date."
        case let .needsThreshold(operation):
            "\(operation.rawValue) needs threshold, the number to compare with."
        case let .noDays(table):
            "\(table) has no column of days, so it can't be asked by date or period."
        case let .noTables(id):
            "\(id) holds no rows of numbers to work with."
        }
    }

    // MARK: Private

    private static func listed(_ choices: [String]) -> String {
        choices.isEmpty
            ? "none"
            : choices.prefix(40).joined(separator: ", ")
                + (choices.count > 40 ? " and \(choices.count - 40) more" : "")
    }
}

// MARK: - Naming rows and values

extension ResultTable {
    /// A number column under the name a query uses for it.
    struct Choice {
        let name: String
        let table: ResultTable
        let column: Column
    }

    /// The number columns a query can name, one name each: qualified by
    /// table where two tables share it.
    static func columnChoices(in tables: [ResultTable]) -> [Choice] {
        let all = tables.flatMap { table in table.columns.map { (table, $0) } }
        let uses = Dictionary(grouping: all, by: { $0.1.name.lowercased() }).mapValues(\.count)
        return all.filter { $0.1.kind == .number }.map { table, column in
            let shared = uses[column.name.lowercased(), default: 0] > 1
            return Choice(
                name: shared ? "\(table.name).\(column.name)" : column.name,
                table: table,
                column: column
            )
        }
    }

    static func text(_ value: JSONValue) -> String {
        switch value {
        case let .string(text): text
        case let .bool(flag): flag ? "yes" : "no"
        default: value.numberValue.map(TableNumber.format) ?? "none"
        }
    }

    /// "2026-12-14 to 2026-12-20".
    func span(of rows: [[String: JSONValue]], timeZone: TimeZone) -> String? {
        let days = rows.compactMap { self.day(of: $0, timeZone: timeZone) }
        guard let first = days.min(), let last = days.max() else {
            return nil
        }
        return first == last ? first : "\(first) to \(last)"
    }

    /// What tells a reader which row this is: its day, else its name.
    func label(of row: [String: JSONValue], timeZone: TimeZone) -> String? {
        if let day = self.day(of: row, timeZone: timeZone) {
            return "on \(day)"
        }
        let texts = self.columns.filter { $0.kind == .text }.map(\.name)
        let named = texts.first { name in
            ["name", "title", "label"].contains(name.split(separator: ".").last.map { $0.lowercased() } ?? "")
        }
        return (named ?? texts.first).flatMap { row[$0] }.map { String(Self.text($0).prefix(60)) }
    }
}

extension ResultTable.Column {
    /// "16,080". Without the separators, Apple's model read a total of
    /// 16080 and told the user 21,300.
    func shown(_ value: Double) -> String {
        let plain = TableNumber.format(value)
        let number = TableNumber.isIdentifier(self.name) ? plain : TableNumber.grouped(plain)
        guard let unit else {
            return number
        }
        return "$€£¥₹".contains(unit) ? unit + number : unit == "%" ? number + unit : "\(number) \(unit)"
    }
}
