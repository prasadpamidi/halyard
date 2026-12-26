import Foundation

// MARK: - TableReader

/// Walks a JSON value and collects the tables and values in it.
struct TableReader {
    // MARK: Lifecycle

    init(maximumRows: Int) {
        self.maximumRows = max(1, maximumRows)
    }

    // MARK: Internal

    typealias Row = [String: JSONValue]

    private(set) var tables: [ResultTable] = []
    private(set) var values: [ResultTables.Value] = []

    mutating func read(_ value: JSONValue, path: [String], depth: Int) {
        guard depth <= Self.maximumDepth else {
            return
        }
        switch value {
        case let .object(fields):
            self.read(fields, path: path, depth: depth)
        case let .array(items):
            self.read(items, path: path, depth: depth)
        case .null:
            break
        default:
            self.values.append(.init(path: Self.named(path), value: value))
        }
    }

    // MARK: Private

    /// Rows a record held in a list of its own, such as a day's drinks.
    private struct Children {
        var rows: [String: [Row]] = [:]
    }

    private static let maximumDepth = 16
    private static let listedItems = 12
    /// Envelopes say nothing about the data in them.
    private static let envelopes: Set<String> = ["result", "results", "data", "text", "body", "content", "output"]
    /// When a row was saved, not when it happened.
    private static let recordKeeping = ["creat", "updat", "modif", "sync", "import", "fetch", "expire"]

    private let maximumRows: Int

    /// `{"2026-12-14": {"ml": 2100}}` or `{"2026-12-14": 2100}`.
    private static func rows(keyedByDate fields: Row, name: String?) -> [Row] {
        let field = name.flatMap { self.envelopes.contains($0) ? nil : $0 } ?? "value"
        return fields.sorted { $0.key < $1.key }.map { day, value in
            var row: Row =
                if case let .object(inner) = value {
                    inner
                } else if case .array = value {
                    ["entries": value]
                } else {
                    [field: value]
                }
            row["date"] = .string(day)
            return row
        }
    }

    /// `{"dates": [...], "ml": [...]}`: lists of one length, one of them
    /// all dates. Lists that only happen to match in length don't pass.
    private static func parallelLists(in fields: Row) -> (rows: [Row], fields: Set<String>)? {
        let lists = fields.compactMapValues { value -> [JSONValue]? in
            guard let items = value.arrayValue, items.count > 1, items.allSatisfy(self.isScalar) else {
                return nil
            }
            return items
        }
        let dates = lists.keys.sorted().first { key in
            lists[key]?.allSatisfy { $0.stringValue.map(TableDay.isDate) ?? false } ?? false
        }
        guard let dates, let count = lists[dates]?.count else {
            return nil
        }
        let columns = lists.filter { $0.value.count == count }
        guard columns.count > 1 else {
            return nil
        }
        let rows = (0..<count).map { index in columns.mapValues { $0[index] } }
        return (rows, Set(columns.keys))
    }

    /// `[["date", "ml"], ["2026-12-14", 2100]]`, as spreadsheets send it.
    private static func rowsUnderHeader(_ items: [JSONValue]) -> [Row]? {
        let lines = items.compactMap(\.arrayValue)
        guard lines.count == items.count, lines.count > 2, let header = lines.first?.compactMap(\.stringValue),
              header.count > 1, header.count == lines[0].count, Set(header).count == header.count,
              !header.contains(where: TableDay.isDate), lines.allSatisfy({ $0.count <= header.count }) else {
            return nil
        }
        return lines.dropFirst().map { line in Dictionary(uniqueKeysWithValues: zip(header, line)) }
    }

    private static func listed(_ items: [JSONValue]) -> String? {
        guard !items.isEmpty else {
            return "none"
        }
        let texts = items.compactMap(self.text)
        guard texts.count == items.count else {
            return nil
        }
        let more = texts.count > self.listedItems ? " and \(texts.count - self.listedItems) more" : ""
        return texts.prefix(self.listedItems).joined(separator: ", ") + more
    }

    private static func text(_ value: JSONValue) -> String? {
        switch value {
        case let .string(text): text
        case let .integer(number): String(number)
        case let .number(number): TableNumber.format(number)
        case let .bool(flag): flag ? "yes" : "no"
        default: nil
        }
    }

    private static func isScalar(_ value: JSONValue) -> Bool {
        switch value {
        case .array, .object: false
        default: true
        }
    }

    /// A record with its nested objects opened: `hydration.total_ml`.
    ///
    /// A list of records inside it becomes a count and a total for each
    /// number, so "how much did I drink on Saturday" has one value to
    /// find, and a table of its own with this record's date.
    private static func flat(_ record: Row, children: inout Children) -> Row {
        var row: Row = [:]
        var lists: [(String, [Row])] = []
        func open(_ fields: Row, prefix: String, depth: Int) {
            for (key, value) in fields {
                let name = prefix + key
                switch value {
                case let .object(inner):
                    if depth < 8 {
                        open(inner, prefix: name + ".", depth: depth + 1)
                    }
                case let .array(items):
                    let records = items.compactMap(\.objectValue)
                    if !records.isEmpty, records.count == items.count {
                        lists.append((name, records))
                    } else if items.isEmpty {
                        row[name + ".count"] = .integer(0)
                    } else if let text = self.listed(items) {
                        row[name] = .string(text)
                    }
                case .null:
                    break
                default:
                    row[name] = value
                }
            }
        }
        open(record, prefix: "", depth: 0)
        let owner = row.filter { key, value in
            value.stringValue.map(TableDay.isDate) ?? false || ["name", "title"].contains(key)
        }
        for (name, records) in lists {
            var nested = Children()
            let inner = records.map { self.flat($0, children: &nested) }
            row[name + ".count"] = .integer(Int64(inner.count))
            for field in Set(inner.flatMap(\.keys)).sorted() where !TableNumber.isIdentifier(field) {
                let numbers = inner.compactMap { $0[field].flatMap(TableNumber.init)?.value }
                if numbers.count == inner.count {
                    row["\(name).\(field).total"] = .number(numbers.reduce(0, +))
                }
            }
            children.rows[name, default: []] += inner.map { $0.merging(owner) { own, _ in own } }
        }
        return row
    }

    /// `{"date", "metric": "steps", "value"}` for several metrics, as one
    /// row a day with a column for each: totals over a column that mixes
    /// steps and millilitres mean nothing.
    private static func spread(_ rows: [Row]) -> [Row] {
        let fields = Set(rows.flatMap(\.keys))
        let metricNames = ["metric", "type", "name", "kind", "measure", "key", "category"]
        let valueNames = ["value", "amount", "val", "quantity", "reading"]
        let day = fields.sorted().first { field in
            rows.allSatisfy { $0[field]?.stringValue.map(TableDay.isDate) ?? false }
        }
        guard rows.count > 2, let day,
              let metric = metricNames.first(where: fields.contains),
              let value = valueNames.first(where: fields.contains) else {
            return rows
        }
        let names = rows.compactMap { $0[metric]?.stringValue }
        let distinct = Set(names)
        let pairs = Set(rows.map { "\($0[day]?.stringValue ?? "")\n\($0[metric]?.stringValue ?? "")" })
        guard names.count == rows.count, (2...24).contains(distinct.count), pairs.count == rows.count,
              distinct.allSatisfy({ $0.count <= 40 }),
              // Each metric has several days, or these are just records.
              rows.count >= distinct.count * 2 else {
            return rows
        }
        var byDay: [String: Row] = [:]
        for row in rows {
            guard let date = row[day]?.stringValue, let name = row[metric]?.stringValue else {
                continue
            }
            byDay[date, default: [day: .string(date)]][name] = row[value]
        }
        return byDay.sorted { $0.key < $1.key }.map(\.value)
    }

    private static func table(_ rows: [Row], path: [String], truncatedFrom: Int?) -> ResultTable {
        var rows = rows
        var columns: [ResultTable.Column] = []
        for name in Set(rows.flatMap(\.keys)).sorted() {
            let values = rows.compactMap { $0[name] }
            if values.allSatisfy({ $0.boolValue != nil }) {
                columns.append(.init(name: name, kind: .bool))
            } else if values.allSatisfy({ $0.stringValue.map(TableDay.isDate) ?? false }) {
                columns.append(.init(name: name, kind: .date))
            } else if !TableNumber.isIdentifier(name), let unit = TableNumber.commonUnit(of: values) {
                columns.append(.init(name: name, kind: .number, unit: unit.isEmpty ? nil : unit))
                for index in rows.indices {
                    if case .string? = rows[index][name] {
                        rows[index][name] = rows[index][name].flatMap(TableNumber.init).map { .number($0.value) }
                    }
                }
            } else {
                columns.append(.init(name: name, kind: .text))
            }
        }
        let date = self.dateColumn(of: columns, rows: rows)
        columns = columns.filter { $0.name == date } + columns.filter { $0.name != date }
        return ResultTable(path: path, columns: columns, rows: rows, dateColumn: date, truncatedFrom: truncatedFrom)
    }

    private static func dateColumn(of columns: [ResultTable.Column], rows: [Row]) -> String? {
        let dates = columns.filter { column in
            column.kind == .date && rows.allSatisfy { $0[column.name] != nil }
        }.map(\.name)
        let events = dates.filter { name in
            !self.recordKeeping.contains { name.lowercased().contains($0) }
        }
        // A plain "date" is what the row is for; "start" before "end".
        return (events.isEmpty ? dates : events).min { left, right in
            func rank(_ name: String) -> Int {
                let last = name.split(separator: ".").last.map { $0.lowercased() } ?? ""
                return ["date", "day", "month"].contains(last)
                    ? 0
                    : last.contains("date")
                        ? 1
                        : last.contains("start") ? 2 : 3
            }
            return (rank(left), left.count, left) < (rank(right), right.count, right)
        }
    }

    /// The path without the envelopes around the data.
    private static func named(_ path: [String]) -> [String] {
        Array(path.drop { self.envelopes.contains($0) })
    }

    // MARK: Objects

    private mutating func read(_ fields: Row, path: [String], depth: Int) {
        if fields.count > 1, fields.keys.allSatisfy(TableDay.isDate) {
            self.addTable(Self.rows(keyedByDate: fields, name: path.last), path: path)
            return
        }
        let lists = Self.parallelLists(in: fields)
        if let lists {
            self.addTable(lists.rows, path: path)
        }
        for key in fields.keys.sorted() where lists?.fields.contains(key) != true {
            if let value = fields[key] {
                self.read(value, path: path + [key], depth: depth + 1)
            }
        }
    }

    // MARK: Lists

    private mutating func read(_ items: [JSONValue], path: [String], depth: Int) {
        let rows = items.compactMap(\.objectValue)
        if !items.isEmpty, rows.count == items.count {
            // One record reads better as values than as a table.
            if rows.count == 1 {
                self.read(rows[0], path: path, depth: depth + 1)
            } else {
                self.addTable(rows, path: path)
            }
            return
        }
        if let rows = Self.rowsUnderHeader(items) {
            self.addTable(rows, path: path)
            return
        }
        if let text = Self.listed(items) {
            self.values.append(.init(path: Self.named(path), value: .string(text)))
        }
    }

    // MARK: Building a table

    private mutating func addTable(_ records: [Row], path: [String]) {
        let kept = Array(records.prefix(self.maximumRows))
        var children = Children()
        let rows = kept.map { Self.flat($0, children: &children) }
        let table = Self.table(
            Self.spread(rows),
            path: Self.named(path),
            truncatedFrom: records.count > kept.count ? records.count : nil
        )
        if !table.columns.isEmpty {
            self.tables.append(table)
        }
        for (name, rows) in children.rows.sorted(by: { $0.key < $1.key }) where rows.count > 1 {
            let kept = Array(rows.prefix(self.maximumRows))
            self.tables.append(Self.table(
                kept,
                path: Self.named(path + [name]),
                truncatedFrom: rows.count > kept.count ? rows.count : nil
            ))
        }
    }
}

// MARK: - TableNumber

/// A number, or text that is only a number and perhaps its unit.
struct TableNumber {
    // MARK: Lifecycle

    init?(_ value: JSONValue) {
        if let number = value.numberValue {
            self.value = number
            self.unit = ""
            return
        }
        guard let text = value.stringValue, text.count <= 24,
              let match = text.wholeMatch(
                  of: /\s*([-+]?)([$€£¥₹]?)(\d{1,3}(?:,\d{3})+|\d+)(\.\d+)?\s*([%°\p{L}][\p{L}\/°²]{0,7})?\s*/
              ) else {
            return nil
        }
        let whole = match.3.filter { $0 != "," }
        let unit = String(match.2) + (match.5.map(String.init) ?? "")
        // "007" is a code, and a long run of bare digits a phone or card.
        guard whole.count == 1 || whole.first != "0", !unit.isEmpty || whole.count < 10,
              let number = Double("\(match.1)\(whole)\(match.4 ?? "")") else {
            return nil
        }
        self.value = number
        self.unit = unit
    }

    // MARK: Internal

    let value: Double
    let unit: String

    /// The unit all of `values` share, empty for none; `nil` unless every
    /// one is a number in it.
    static func commonUnit(of values: [JSONValue]) -> String? {
        let numbers = values.compactMap(TableNumber.init)
        guard !values.isEmpty, numbers.count == values.count, Set(numbers.map(\.unit)).count == 1 else {
            return nil
        }
        return numbers[0].unit
    }

    /// A number nobody wants added up.
    static func isIdentifier(_ field: String) -> Bool {
        let name = field.split(separator: ".").last.map(String.init) ?? field
        let lowered = name.lowercased()
        return ["id", "uuid", "year", "index", "zip", "phone"].contains(lowered) || lowered.hasSuffix("_id")
            || name.hasSuffix("Id") || name.hasSuffix("ID")
    }

    static func format(_ value: Double) -> String {
        guard value.isFinite else {
            return "\(value)"
        }
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() && abs(rounded) < 1e15 ? String(Int(rounded)) : "\(rounded)"
    }

    /// "-12,345.67" for "-12345.67".
    static func grouped(_ number: String) -> String {
        let start = number.firstIndex(where: \.isNumber) ?? number.startIndex
        let digits = number[start...].prefix(while: \.isNumber)
        var out = String(number[..<start])
        for (index, digit) in digits.enumerated() {
            if index > 0, (digits.count - index).isMultiple(of: 3) {
                out.append(",")
            }
            out.append(digit)
        }
        return out + number[digits.endIndex...]
    }
}
