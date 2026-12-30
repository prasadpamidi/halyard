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
    /// on a day, or the sum, average, highest and lowest of a longer
    /// time, and how many rows are above and below each number. A short
    /// time also gets the first column's value in each row: asked to show
    /// a week, Apple's model made up the days it was given only the total of.
    ///
    /// - Parameter columns: From `self.columns`. All of them (the first
    ///   twenty) when empty, for a model that wouldn't choose: Apple's
    ///   safety filter refuses "what's the least fat I ate in a day?".
    public func answer(columns: [String], details: QuestionDetails) throws -> String {
        let listed = columns.first
        let columns = columns.isEmpty ? Array(self.columns.prefix(20)) : columns
        let times: [QuestionTime?] = details.times.flatMap { $0.isEmpty ? nil : Array($0.prefix(4)) } ?? [nil]
        var room = Self.longestList
        return try times.map { time in
            let figures = try self.figures(of: columns, over: time, numbers: details.numbers)
            let goals = details.mentionsGoal ? self.goals(of: columns, over: time) : []
            var lines = [figures] + goals
            if let listed, let (list, count) = self.rows(of: listed, over: time), count <= room {
                lines.append(list)
                room -= count
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n")
    }

    /// Whether the data has a row in any of `times`. Data without dates
    /// counts, because an answer then covers all of it.
    public func hasRows(in times: [QuestionTime]) -> Bool {
        times.contains { time in
            self.tables.contains { table in
                guard table.dateColumn != nil else {
                    return true
                }
                if case let .day(day) = time {
                    let days = table.rows.compactMap { table.day(of: $0, timeZone: self.timeZone) }
                    // Rows for a whole month answer for its days.
                    return days.contains(day) || days.contains(String(day.prefix(7)))
                }
                let query = Self.query("", .total, over: time)
                return (try? query.rowsInScope(of: table, timeZone: self.timeZone).0.isEmpty) == false
            }
        }
    }

    /// The `times` this data has no row for and `other` has, when `other`
    /// has the same columns: the same lookup, made for other days.
    ///
    /// - Parameter columns: The columns that matter, or all when empty.
    public func times(_ times: [QuestionTime], onlyIn other: TableQueryForm, columns: [String] = []) -> [QuestionTime] {
        guard Set(columns.isEmpty ? self.columns : columns).isSubset(of: other.columns),
              other.tables.allSatisfy({ $0.dateColumn != nil }) else {
            return []
        }
        return times.filter { !self.hasRows(in: [$0]) && other.hasRows(in: [$0]) }
    }

    // MARK: Private

    /// Words for a figure rather than for what was measured: "protein in
    /// total" isn't about `hydration.total_ml`.
    private static let figureNames: Set<String> = [
        "total", "sum", "average", "avg", "mean", "count", "number", "amount", "value", "max", "min",
    ]

    /// How many rows an answer lists, over all its times. Each costs about
    /// 12 tokens, and more are a trend, for a chart. Lists of four columns,
    /// asked for a few times over, filled Apple's 4,096-token window.
    private static let longestList = 14

    private let tables: [ResultTable]
    private let timeZone: TimeZone

    private static func query(
        _ column: String,
        _ operation: TableQuery.Operation,
        over time: QuestionTime?,
        threshold: Double? = nil
    ) -> TableQuery {
        var date: String?
        var period: TableQuery.Period?
        var span: TableQuery.Span?
        switch time {
        case let .day(day): date = day
        case let .newest(newest): period = newest
        case let .span(first, last): span = .init(first: first, last: last)
        case nil: break
        }
        return TableQuery(
            column: column, operation: operation, date: date, period: period, span: span, threshold: threshold
        )
    }

    /// `column` with its goal, whichever of the two it is: `goal_steps`
    /// and `steps`, `goal_ml` and `total_ml`.
    private static func goalPair(
        of column: ResultTable.Column,
        in table: ResultTable
    ) -> (goal: ResultTable.Column, value: ResultTable.Column)? {
        func parts(_ column: ResultTable.Column) -> (group: String, isGoal: Bool, measure: Set<String>) {
            let path = column.name.lowercased().split(separator: ".").map(String.init)
            let words = Set((path.last ?? "").split { !($0.isLetter || $0.isNumber) }.map(String.init))
            let goals: Set = ["goal", "target"]
            return (
                path.dropLast().joined(separator: "."),
                !words.isDisjoint(with: goals),
                words.subtracting(goals).subtracting(self.figureNames)
            )
        }
        let mine = parts(column)
        let others = table.numberColumns.filter { other in
            let theirs = parts(other)
            return theirs.group == mine.group && theirs.isGoal != mine.isGoal && theirs.measure == mine.measure
        }
        guard others.count == 1, let other = others.first else {
            return nil
        }
        return mine.isGoal ? (column, other) : (other, column)
    }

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
            try Self.query(column, operation, over: time, threshold: threshold)
                .workOut(from: self.tables, timeZone: self.timeZone)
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
        // Not called a total: "Total mood: 39" was given as a month's mood,
        // and nothing in the data says which numbers are for adding up.
        // First, because after "Average protein_g: 76" the model answered
        // "what was my daily protein?" with that and left out the days.
        let sum = first.count > 1 ? ["Sum of the \(first.count) rows: \(first.shown)."] : []
        return ((sum + others + counts).joined(separator: " "), first.scope)
    }

    /// "Each hydration.total_ml: 2026-12-17: 3040 ml; 2026-12-18: …", or
    /// `nil` for one day, one row, a long time, or rows with no name.
    private func rows(of column: String, over time: QuestionTime?) -> (list: String, count: Int)? {
        if case .day = time {
            return nil
        }
        let query = Self.query(column, .total, over: time)
        guard let (table, found) = try? query.resolve(in: self.tables),
              let rows = try? query.rowsInScope(of: table, timeZone: self.timeZone).0,
              2...Self.longestList ~= rows.count else {
            return nil
        }
        let values = rows.compactMap { row -> String? in
            let day = table.day(of: row, timeZone: self.timeZone)
            guard let name = day ?? table.label(of: row, timeZone: self.timeZone) else {
                return nil
            }
            return "\(name): \(row[found.name]?.numberValue.map(found.shown) ?? "none")"
        }
        return values.count == rows.count
            ? ("Each \(found.name): \(values.joined(separator: "; ")).", values.count)
            : nil
    }

    /// How each column did against the goal that lies beside it, one
    /// sentence each.
    private func goals(of columns: [String], over time: QuestionTime?) -> [String] {
        columns.compactMap { column -> String? in
            guard let (table, picked) = try? Self.query(column, .total, over: time).resolve(in: self.tables),
                  let (goal, value) = Self.goalPair(of: picked, in: table) else {
                return nil
            }
            var rows = table.rows
            if case let .day(day) = time {
                rows = rows.filter { table.day(of: $0, timeZone: self.timeZone) == day }
            } else if let limited = try? Self.query(column, .total, over: time)
                .rowsInScope(of: table, timeZone: self.timeZone) {
                rows = limited.0
            }
            let pairs = rows.compactMap { row -> (Double, Double)? in
                guard let value = row[value.name]?.numberValue, let goal = row[goal.name]?.numberValue else {
                    return nil
                }
                return (value, goal)
            }
            guard pairs.count > 1 else {
                return pairs.first.map { reached, aim in
                    let gap = reached == aim
                        ? "exactly"
                        : "\(goal.shown(abs(reached - aim))) \(reached < aim ? "below" : "above")"
                    return "\(value.name), \(value.shown(reached)), is \(gap) \(goal.name), \(goal.shown(aim))."
                }
            }
            let reached = pairs.filter { $0.0 >= $0.1 }.count
            return "\(value.name) was at or above \(goal.name) in \(reached) of \(pairs.count) rows, "
                + "and below it in \(pairs.count - reached)."
        }.reduce(into: []) { all, line in
            if !all.contains(line) {
                all.append(line)
            }
        }
    }
}
