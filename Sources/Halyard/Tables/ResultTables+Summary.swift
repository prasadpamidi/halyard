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
    /// Notes the host or the server wrote come first, and each number's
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
            for (index, column) in table.columns.enumerated() where !add(table.line(for: column, withFigures: true)) {
                _ = add("- and \(table.columns.count - index) more columns")
                break
            }
        }
        let others = self.values.filter { !$0.isNote }.prefix(20)
        if !others.isEmpty, add("Also:") {
            for value in others where !add("- \(value.name): \(ResultTable.text(value.value).prefix(300))") {
                break
            }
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
    /// A sentence or two beside the data, such as "You have one day of what
    /// the user asked about.", rather than one more value.
    var isNote: Bool {
        guard self.path.count == 1, let text = self.value.stringValue else {
            return false
        }
        return text.count <= 300 && text.split(separator: " ").count > 3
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

    /// "- hydration.total_ml: 1,200 to 2,850", or with figures
    /// "- hydration.total_ml: total 14,700, average 2,100, 1,200 to 2,850".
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
                ? "total \(column.shown(total)), average \(column.shown(total / Double(numbers.count))), \(range)"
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
