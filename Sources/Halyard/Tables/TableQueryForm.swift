import Foundation

// MARK: - TableQueryForm

/// A `TableQuery` as a form for a model to fill in: the columns it may
/// name, the instructions that describe them, and what to do with the
/// answers.
///
/// Give a model `columns` and `TableQuery.Operation` as closed choices
/// (guided generation) and it can't name a column that isn't there.
/// `FoundationModelsQueryResultTool` in `HalyardApple` does that with
/// Apple's on-device model.
public struct TableQueryForm: Sendable {
    // MARK: Lifecycle

    /// `nil` when the result has no number column to ask about.
    ///
    /// - Parameter maximumColumns: How many columns the form lists; each
    ///   costs about 15 tokens.
    public init?(
        _ result: ResultTables,
        timeZone: TimeZone = .current,
        now: Date = Date(),
        maximumColumns: Int = 60
    ) {
        let choices = ResultTable.columnChoices(in: result.tables).prefix(max(1, maximumColumns))
        guard !choices.isEmpty else {
            return nil
        }
        self.tables = result.tables
        self.timeZone = timeZone
        self.columns = choices.map(\.name)
        let used = result.tables.filter { table in choices.contains { $0.table == table } }
        var lines = [
            "Turn the question into one query over saved data; code runs it. "
                + "Today is \(TableDay.today(now, timeZone: timeZone)).",
        ]
        for table in used {
            let span = table.span(of: table.rows, timeZone: timeZone).map { ", \($0)" } ?? ", no dates"
            lines.append("Table \(table.name), \(table.rows.count) rows\(span). Columns:")
            for choice in choices where choice.table == table {
                lines.append(table.line(for: choice.column, named: choice.name))
            }
        }
        lines.append(
            "Operations: value_on_date (needs date), highest, lowest, average, total, "
                + "count_below and count_above (need threshold). period and last limit it to the newest rows: "
                + "\"last week\" is weeks, 1; \"past 10 days\" is days, 10; a question that names no period is "
                + "everything. Leave out fields the question doesn't need."
        )
        self.instructions = lines.joined(separator: "\n")
    }

    // MARK: Public

    /// The number columns, one name each.
    public let columns: [String]
    public let instructions: String

    /// Highest, lowest, average and total of each column, for when the
    /// model won't fill the form in. Apple's safety filter refused
    /// "What's the least fat I ate in a day?".
    public var overview: String {
        self.columns.prefix(20).compactMap { column in
            let answers = [TableQuery.Operation.highest, .lowest, .average, .total].compactMap { operation in
                try? TableQuery(column: column, operation: operation)
                    .answer(from: self.tables, timeZone: self.timeZone).value
            }
            guard answers.count == 4 else {
                return nil
            }
            let texts = answers.map(TableNumber.format)
            return "\(column): highest \(texts[0]), lowest \(texts[1]), average \(texts[2]), total \(texts[3])."
        }.joined(separator: "\n")
    }

    /// The answer to a filled-in form.
    ///
    /// A date beside an operation over many rows can mean that day or be
    /// a field filled in for no reason, and nothing tells the two apart,
    /// so both are answered.
    public func answer(_ query: TableQuery) throws -> String {
        guard query.date != nil, query.operation != .valueOnDate else {
            return try query.answer(from: self.tables, timeZone: self.timeZone).text
        }
        let whole = TableQuery(
            column: query.column,
            operation: query.operation,
            period: query.period,
            threshold: query.threshold
        )
        let day = TableQuery(column: query.column, operation: .valueOnDate, date: query.date)
        let answer = try whole.answer(from: self.tables, timeZone: self.timeZone).text
        guard let onDay = try? day.answer(from: self.tables, timeZone: self.timeZone), onDay.value != nil else {
            return answer
        }
        return answer + " " + onDay.text
    }

    // MARK: Private

    private let tables: [ResultTable]
    private let timeZone: TimeZone
}
