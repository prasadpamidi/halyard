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
    /// - Parameters:
    ///   - times: The times the question names, from
    ///     `QuestionTime.read(_:now:timeZone:)`. They decide which rows
    ///     count, and the form doesn't ask. `nil` makes the model say.
    ///   - maximumColumns: How many columns the form lists; each costs
    ///     about 15 tokens.
    public init?(
        _ result: ResultTables,
        times: [QuestionTime]? = nil,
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
        self.times = times
        let namesDay = times?.contains {
            if case .day = $0 {
                true
            } else {
                false
            }
        } ?? true
        self.operations = TableQuery.Operation.allCases.filter { $0 != .valueOnDate || namesDay }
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
        var rules = "Operations: " + (namesDay ? "value_on_date (one day), " : "")
            + "highest (most, best, longest), lowest (least, fewest, shortest), average, total, "
            + "count_below and count_above (how many days or rows; need threshold). "
        rules += times == nil
            ? "value_on_date needs date. last and last_unit limit it to the newest rows; leave them out for all rows. "
            : "Which days count is already settled. "
        lines.append(rules + "Leave out fields the question doesn't need.")
        self.instructions = lines.joined(separator: "\n")
    }

    // MARK: Public

    /// The number columns, one name each.
    public let columns: [String]
    /// The operations that make sense for the question.
    public let operations: [TableQuery.Operation]
    public let instructions: String

    /// Whether the model has to say which rows count.
    public var asksForTime: Bool {
        self.times == nil
    }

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

    /// The answer to a filled-in form, one sentence for each time the
    /// question names.
    public func answer(_ query: TableQuery) throws -> String {
        guard let times, !times.isEmpty else {
            return try self.answerAsFilledIn(query)
        }
        return try times.prefix(4).map { time in
            switch time {
            case let .day(day):
                try self.answerAsFilledIn(query.limited(date: day))
            case let .newest(period):
                try query.limited(period: period).answer(from: self.tables, timeZone: self.timeZone).text
            case let .span(first, last):
                try query.limited(span: .init(first: first, last: last))
                    .answer(from: self.tables, timeZone: self.timeZone).text
            }
        }.joined(separator: " ")
    }

    // MARK: Private

    private let tables: [ResultTable]
    private let timeZone: TimeZone
    private let times: [QuestionTime]?

    /// A date beside an operation over many rows can mean that day or be
    /// a field filled in for no reason, and nothing tells the two apart,
    /// so both are answered, the day first.
    private func answerAsFilledIn(_ query: TableQuery) throws -> String {
        guard query.date != nil, query.operation != .valueOnDate else {
            return try query.answer(from: self.tables, timeZone: self.timeZone).text
        }
        let day = TableQuery(column: query.column, operation: .valueOnDate, date: query.date)
        let onDay = try? day.answer(from: self.tables, timeZone: self.timeZone)
        let whole = try? query.limited(period: query.period).answer(from: self.tables, timeZone: self.timeZone)
        // A count needs a threshold, which a question about one day
        // rarely has.
        guard let onDay else {
            return try query.limited(period: query.period).answer(from: self.tables, timeZone: self.timeZone).text
        }
        // A day the model made up may have no row, but the user's does
        // have to be told so.
        guard onDay.value != nil || self.times != nil else {
            return try whole?.text ?? query.answer(from: self.tables, timeZone: self.timeZone).text
        }
        return [onDay.text, whole?.text].compactMap(\.self).joined(separator: " ")
    }
}

extension TableQuery {
    /// The same question over other rows.
    fileprivate func limited(date: String? = nil, period: Period? = nil, span: Span? = nil) -> TableQuery {
        TableQuery(
            column: self.column,
            operation: self.operation,
            date: date,
            period: period,
            span: span,
            threshold: self.threshold
        )
    }
}
