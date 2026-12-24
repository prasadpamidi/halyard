import Foundation

// MARK: - TableQueryForm

/// A question about a tool result, as the one choice a small model has
/// to make: which columns it is about. Code does everything else.
///
/// Apple's model names the right column nearly every time. Asked for the
/// operation and the period too, it answered "how many hours do I
/// normally sleep?" with the highest and read two weeks as two days, and
/// four designs of that form got 47 to 66 of 80 questions right. So
/// `answer(columns:details:)` works out every figure over the days that
/// `QuestionDetails` reads from the question, each under its name, and
/// the model that asked reads off the one it wants.
public struct TableQueryForm: Sendable {
    // MARK: Lifecycle

    /// `nil` when the result has no number column to ask about.
    ///
    /// - Parameter maximumColumns: How many columns the form lists; each
    ///   costs about 15 tokens.
    public init?(_ result: ResultTables, timeZone: TimeZone = .current, maximumColumns: Int = 60) {
        let choices = ResultTable.columnChoices(in: result.tables).prefix(max(1, maximumColumns))
        guard !choices.isEmpty else {
            return nil
        }
        self.tables = result.tables
        self.timeZone = timeZone
        self.columns = choices.map(\.name)
        var lines = [
            "Pick the saved columns the question is about, best match first. Usually one; add another only when the "
                + "question asks about several or could mean either.",
        ]
        for table in result.tables where choices.contains(where: { $0.table == table }) {
            let span = table.span(of: table.rows, timeZone: timeZone).map { ", \($0)" } ?? ", no dates"
            lines.append("Table \(table.name), \(table.rows.count) rows\(span). Columns:")
            for choice in choices where choice.table == table {
                lines.append(table.line(for: choice.column, named: choice.name))
            }
        }
        self.instructions = lines.joined(separator: "\n")
    }

    // MARK: Public

    /// The number columns, one name each.
    public let columns: [String]
    public let instructions: String

    /// Added to `instructions` when `QuestionDetails.times` is `nil` and
    /// the model has to say which days count.
    public static func timeInstructions(now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let today = TableDay.today(now, timeZone: timeZone)
        let yesterday = TableDay.adding(-1, to: today) ?? today
        let before = TableDay.adding(-2, to: today) ?? today
        return "Today is \(today), yesterday was \(yesterday), the day before that \(before). "
            + "date is for a question about one day. last and last_unit are for one about the newest days, weeks or "
            + "months. Leave all three out when the question names no time."
    }

    /// The columns `text` names outright, a few at most: by the whole name
    /// ("nutrition.calories") or by the last part of it ("calories",
    /// "fat" for `fat_g`).
    ///
    /// Add them to the model's pick, which was calories burned for "how
    /// many calories did I have?".
    ///
    /// - Parameter partly: Whether one word of the last part is enough,
    ///   so that "weight" finds `goal_weight_kg` too. For when the model
    ///   picked nothing.
    public func columns(namedIn text: String, partly: Bool = false) -> [String] {
        let lowered = text.lowercased()
        let words = Set(lowered.split { !($0.isLetter || $0.isNumber) }.map(String.init))
        let named = self.columns.filter { column in
            if column.contains("."), lowered.contains(column.lowercased()) {
                return true
            }
            let last = column.lowercased().split(separator: ".").last.map(String.init) ?? ""
            // Two letters are a unit: g, ml, km.
            let parts = last.split { !($0.isLetter || $0.isNumber) }.map(String.init).filter { $0.count > 2 }
            if partly {
                return parts.contains { words.contains($0) && !Self.figureNames.contains($0) }
            }
            return !parts.isEmpty && parts.allSatisfy(words.contains) && !Self.figureNames.isSuperset(of: parts)
        }
        return Array(named.prefix(partly ? 6 : 3))
    }

    /// Every figure of `columns` over the times in `details`: the value
    /// on a day, or the total, average, highest and lowest of a longer
    /// time, and how many rows are above and below each number.
    ///
    /// - Parameter columns: From `self.columns`. All of them (the first
    ///   twenty) when empty, for a model that wouldn't choose: Apple's
    ///   safety filter refuses "what's the least fat I ate in a day?".
    public func answer(columns: [String], details: QuestionDetails) throws -> String {
        let columns = columns.isEmpty ? Array(self.columns.prefix(20)) : columns
        let times: [QuestionTime?] = details.times.flatMap { $0.isEmpty ? nil : Array($0.prefix(4)) } ?? [nil]
        return try times.map { time in
            try self.figures(of: columns, over: time, numbers: details.numbers)
        }.joined(separator: "\n")
    }

    // MARK: Private

    /// Words for a figure rather than for what was measured: "protein in
    /// total" isn't about `hydration.total_ml`.
    private static let figureNames: Set<String> = [
        "total", "sum", "average", "avg", "mean", "count", "number", "amount", "value", "max", "min",
    ]

    private let tables: [ResultTable]
    private let timeZone: TimeZone

    private func figures(of columns: [String], over time: QuestionTime?, numbers: [Double]) throws -> String {
        var lines: [String] = []
        var scope: String?
        for column in columns {
            do {
                let (line, covered) = try self.figures(of: column, over: time, numbers: numbers)
                // Columns of one table share their rows.
                if let covered, covered != scope {
                    lines.append(covered)
                    scope = covered
                }
                lines.append(line)
            } catch TableQueryError.noDays where time != nil {
                lines.append("The data has no dates, so this covers all of it.")
                try lines.append(self.figures(of: [column], over: nil, numbers: numbers))
            }
        }
        return lines.joined(separator: "\n")
    }

    private func figures(
        of column: String,
        over time: QuestionTime?,
        numbers: [Double]
    ) throws -> (line: String, scope: String?) {
        func workOut(_ operation: TableQuery.Operation, threshold: Double? = nil) throws -> TableQuery.WorkedOut {
            var date: String?
            var period: TableQuery.Period?
            var span: TableQuery.Span?
            switch time {
            case let .day(day): date = day
            case let .newest(newest): period = newest
            case let .span(first, last): span = .init(first: first, last: last)
            case nil: break
            }
            let query = TableQuery(
                column: column, operation: operation, date: date, period: period, span: span, threshold: threshold
            )
            return try query.workOut(from: self.tables, timeZone: self.timeZone)
        }
        if case .day = time {
            return try (workOut(.valueOnDate).statement, nil)
        }
        let first = try workOut(.total)
        guard first.value != nil else {
            return (first.statement, nil)
        }
        let others = try [TableQuery.Operation.average, .highest, .lowest].map { try workOut($0).statement }
        let counts = try numbers.prefix(2).flatMap { number in
            try [TableQuery.Operation.countAbove, .countBelow].map { try workOut($0, threshold: number).statement }
        }
        return (([first.statement] + others + counts).joined(separator: " "), first.scope)
    }
}
