import Foundation

// MARK: - What the model reads

extension ResultTables {
    /// Whether the numbers in the tables are worth asking about. Two rows
    /// can be read; a list of articles with a score each is there for its
    /// text.
    var canBeQueried: Bool {
        self.tables.contains { $0.rows.count > 2 && !$0.numberColumns.isEmpty }
    }

    /// Whether the summary below says what the result says. Long texts
    /// don't survive it, so a result made of them is shown as it came.
    var isMostlyData: Bool {
        guard self.canBeQueried else {
            return false
        }
        var characters = 0
        var cells = 0
        for table in self.tables {
            let texts = table.columns.filter { $0.kind == .text }.map(\.name)
            for row in table.rows.prefix(50) {
                cells += row.count
                characters += texts.reduce(0) { $0 + (row[$1]?.stringValue?.count ?? 0) }
            }
        }
        return characters < cells * 30
    }

    /// The tables as a description within `limit` tokens: what the
    /// columns are, what they range over, then as many of the newest rows
    /// as fit.
    ///
    /// Cutting the JSON short instead showed a small model the first
    /// third of a week and left it to guess the rest.
    ///
    /// A `note` beside the data comes first, and each number's
    /// total and average stand with its range. Without them the model had
    /// read a week's total only once, and got it wrong in most answers.
    func summary(limit: Int, tokenCounter: any TokenCounter, timeZone: TimeZone) -> String {
        var lines: [String] = []
        var spent = 0
        func add(_ line: String) -> Bool {
            let cost = tokenCounter.count(text: line) + 1
            guard spent + cost <= limit else {
                return false
            }
            lines.append(line)
            spent += cost
            return true
        }
        if let preface, !preface.isEmpty {
            _ = add(String(preface.prefix(600)))
        }
        for note in self.values.filter(\.isNote) {
            // Whole or not at all: half a sentence can say the opposite.
            _ = add(ResultTable.text(note.value))
        }
        for table in self.tables {
            guard add(table.heading(timeZone: timeZone)) else {
                return lines.joined(separator: "\n")
            }
            for (index, column) in table.mostTellingFirst().enumerated() where !add(table.line(
                for: column,
                withFigures: true
            )) {
                _ = add("- and \(table.columns.count - index) more columns")
                break
            }
        }
        var heading = "Also:\n"
        for value in self.values.filter({ !$0.isNote }).prefix(20) {
            guard add("\(heading)- \(value.name): \(ResultTable.text(value.value).prefix(300))") else {
                break
            }
            heading = ""
        }
        for table in self.tables {
            let rows = table.newestFirst(timeZone: timeZone)
            guard let first = rows.first, tokenCounter.count(text: table.line(for: first)) + spent < limit else {
                continue
            }
            guard add(table.dateColumn == nil ? "Rows of \(table.name):" : "Rows of \(table.name), newest first:") else {
                break
            }
            for row in rows.prefix(40) where !add(table.line(for: row)) {
                break
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension ResultTables.Value {
    /// The `note` a host or a server puts beside the data for the model to
    /// act on: "You have one day of what the user asked about."
    var isNote: Bool {
        self.path == ["note"] && self.value.stringValue != nil
    }
}

extension ResultTable {
    /// "Table days: 30 rows, 2026-11-21 to 2026-12-20. Columns:"
    func heading(timeZone: TimeZone) -> String {
        var text = "Table \(self.name): \(self.truncatedFrom ?? self.rows.count) rows"
        if let span = self.span(of: self.rows, timeZone: timeZone) {
            text += ", \(span)"
        }
        return text + ". Columns:"
    }

    /// "days: 30 rows, 2026-11-21 to 2026-12-20, with date, steps": what
    /// is in the table, without a value from it.
    func outline(timeZone: TimeZone) -> String {
        var text = "\(self.name): \(self.truncatedFrom ?? self.rows.count) rows"
        if let span = self.span(of: self.rows, timeZone: timeZone) {
            text += ", \(span)"
        }
        return text + ", with " + self.columns.prefix(8).map(\.name).joined(separator: ", ")
    }

    /// "- hydration.total_ml: 1,200 to 2,850", or with figures
    /// "- hydration.total_ml: 1,200 to 2,850, average 2,100, sum of the 7
    /// rows 14,700". Called a total and put first, the sum of a month's
    /// mood scores was given as the month's mood.
    func line(for column: Column, named name: String? = nil, withFigures: Bool = false) -> String {
        let values = self.rows.compactMap { $0[column.name] }
        let detail: String
        switch column.kind {
        case .number:
            let numbers = values.compactMap(\.numberValue)
            let low = numbers.min() ?? 0
            let high = numbers.max() ?? 0
            let range = low == high ? "always \(column.shown(low))" : "\(column.shown(low)) to \(column.shown(high))"
            let total = numbers.reduce(0, +)
            detail = withFigures && low != high && self.truncatedFrom == nil && !TableNumber.isIdentifier(column.name)
                ? "\(range), average \(column.shown(total / Double(numbers.count))), "
                    + "sum of the \(numbers.count) rows \(column.shown(total))"
                : range
        case .date:
            detail = "date"
        case .bool:
            detail = "yes or no"
        case .text:
            var seen: Set<String> = []
            let samples = values.map(Self.text).filter { seen.insert($0).inserted }.prefix(3)
            detail = "text, such as " + samples.map { "\"\($0.prefix(40))\"" }.joined(separator: ", ")
        }
        let missing = self.rows.count - values.count
        return "- \(name ?? column.name): \(detail)" + (missing > 0 ? " (\(missing) rows have none)" : "")
    }

    /// "2026-12-20 | total_ml 2850 | goal_ml 3000".
    func line(for row: [String: JSONValue]) -> String {
        self.columns.compactMap { column in
            guard let value = row[column.name] else {
                return nil
            }
            if column.name == self.dateColumn {
                return Self.text(value)
            }
            let shown = value.numberValue.map { column.shown($0) } ?? String(Self.text(value).prefix(80))
            return "\(column.name) \(shown)"
        }.joined(separator: " | ")
    }

    /// The columns, for when there isn't room for all: a week had its drinks
    /// and its goal described, and the day's total left out. Those the same
    /// in every row go last, and those deeper in a row after the others.
    func mostTellingFirst() -> [Column] {
        func rank(_ column: Column) -> Int {
            guard column.name != self.dateColumn else {
                return 0
            }
            let isConstant = self.rows.count > 1 && Set(self.rows.map { $0[column.name].map(Self.text) }).count == 1
            return (isConstant ? 1000 : 0) + column.name.split(separator: ".").count
        }
        return self.columns.enumerated().map { (rank: rank($0.element), offset: $0.offset, column: $0.element) }
            .sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }
            .map(\.column)
    }

    func newestFirst(timeZone: TimeZone) -> [[String: JSONValue]] {
        guard self.dateColumn != nil else {
            return self.rows
        }
        return self.rows.enumerated()
            .map { (offset: $0.offset, day: self.day(of: $0.element, timeZone: timeZone) ?? "", row: $0.element) }
            .sorted { ($0.day, $1.offset) > ($1.day, $0.offset) }
            .map(\.row)
    }
}
