import Foundation

// MARK: - ResultTable

/// Rows found in a tool result, each a flat set of named values.
///
/// A small on-device model reads one value out of JSON well enough and
/// adds up, compares and counts badly: given a week of rows, Apple's
/// model got every average and every total wrong. So the rows stay out
/// of its hands. Code reads them into tables (`ResultTables`), the model
/// is told what the columns are, and code works out what it asks for
/// (`TableQuery`).
///
/// Column names are the paths the values had in the JSON
/// (`hydration.total_ml`), because nothing better is known about what
/// they mean.
public struct ResultTable: Sendable, Equatable, Codable {
    // MARK: Lifecycle

    public init(
        path: [String],
        columns: [Column],
        rows: [[String: JSONValue]],
        dateColumn: String? = nil,
        truncatedFrom: Int? = nil
    ) {
        self.path = path
        self.columns = columns
        self.rows = rows
        self.dateColumn = dateColumn
        self.truncatedFrom = truncatedFrom
    }

    // MARK: Public

    public enum Kind: String, Sendable, Codable {
        case number
        case date
        case text
        case bool
    }

    public struct Column: Sendable, Equatable, Codable {
        // MARK: Lifecycle

        public init(name: String, kind: Kind, unit: String? = nil) {
            self.name = name
            self.kind = kind
            self.unit = unit
        }

        // MARK: Public

        public let name: String
        public let kind: Kind
        /// The unit every value was written with ("2100 ml"), if any.
        public let unit: String?
    }

    /// Where the rows were in the result, for provenance.
    public let path: [String]
    /// The date first, then by name.
    public let columns: [Column]
    /// Numbers written as text are numbers here. A value the row didn't
    /// have is absent.
    public let rows: [[String: JSONValue]]
    /// The column that says which day (or month) a row is for.
    public let dateColumn: String?
    /// Original row count when rows were dropped.
    public let truncatedFrom: Int?

    /// `hydration.days`, or `result` for rows at the top.
    public var name: String {
        self.path.isEmpty ? "result" : self.path.joined(separator: ".")
    }

    public var numberColumns: [Column] {
        self.columns.filter { $0.kind == .number }
    }

    public func column(_ name: String) -> Column? {
        self.columns.first { $0.name == name }
    }

    // MARK: Internal

    /// The day (`2026-12-19`) or month (`2026-12`) `row` is for.
    func day(of row: [String: JSONValue], timeZone: TimeZone) -> String? {
        self.dateColumn.flatMap { row[$0]?.stringValue }.flatMap { TableDay.day(in: $0, timeZone: timeZone) }
    }
}

// MARK: - TableDay

/// Days as `yyyy-MM-dd` text, which sorts in order, and the arithmetic a
/// query needs on them.
enum TableDay {
    // MARK: Internal

    static func isDate(_ text: String) -> Bool {
        guard let match = text.wholeMatch(of: /(\d{4})-(\d{2})(?:-(\d{2})(?:[T ]\d{2}:\d{2}.*)?)?/),
              let month = Int(match.2), (1...12).contains(month) else {
            return false
        }
        return match.3.flatMap { Int($0) }.map { (1...31).contains($0) } ?? true
    }

    /// The day `text` falls on. A time with a zone is a moment, on
    /// whatever day that was in `timeZone`; one without already says the
    /// local day.
    static func day(in text: String, timeZone: TimeZone) -> String? {
        guard self.isDate(text) else {
            return nil
        }
        guard let match = text.wholeMatch(
            of: /(\d{4}-\d{2}-\d{2})[T ](\d{2}):(\d{2})(?::(\d{2}))?(?:\.\d+)?(Z|z|[+-]\d{2}:?\d{2})/
        ), let number = Self.number(of: String(match.1)), let hour = Int(match.2), let minute = Int(match.3) else {
            return String(text.prefix(10))
        }
        let zone = match.5.filter { $0 != ":" }
        var offset = 0
        if zone.count == 5, let hours = Int(zone.dropFirst().prefix(2)), let minutes = Int(zone.suffix(2)) {
            offset = (hours * 3600 + minutes * 60) * (zone.hasPrefix("-") ? -1 : 1)
        }
        let seconds = number * 86400 + hour * 3600 + minute * 60 + (match.4.flatMap { Int($0) } ?? 0) - offset
        let local = seconds + timeZone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(seconds)))
        return Self.text(of: Int((Double(local) / 86400).rounded(.down)))
    }

    /// The day `now` is in `timeZone`.
    static func today(_ now: Date, timeZone: TimeZone) -> String {
        let seconds = Int(now.timeIntervalSince1970) + timeZone.secondsFromGMT(for: now)
        return self.text(of: Int((Double(seconds) / 86400).rounded(.down)))
    }

    /// `day` moved by `count` days. A month counts as its first day.
    static func adding(_ count: Int, to day: String) -> String? {
        self.number(of: day).map { self.text(of: $0 + count) }
    }

    static func isMonth(_ day: String) -> Bool {
        day.count == 7
    }

    /// The day itself, or the first of a month, to compare the two.
    static func firstDay(of day: String) -> String {
        self.isMonth(day) ? day + "-01" : day
    }

    /// The month `count` months after `month` (`2026-12`).
    static func month(_ count: Int, from month: String) -> String? {
        let parts = month.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 2 else {
            return nil
        }
        let number = parts[0] * 12 + parts[1] - 1 + count
        return number < 0 ? nil : "\(Self.padded(number / 12, 4))-\(Self.padded(number % 12 + 1, 2))"
    }

    /// Days since 1970-01-01, by the usual count of civil days.
    static func number(of day: String) -> Int? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count >= 2 else {
            return nil
        }
        let year = parts[1] <= 2 ? parts[0] - 1 : parts[0]
        let era = (year >= 0 ? year : year - 399) / 400
        let ofEra = year - era * 400
        let shifted = (parts[1] + 9) % 12
        let ofYear = (153 * shifted + 2) / 5 + (parts.count > 2 ? parts[2] : 1) - 1
        return era * 146_097 + ofEra * 365 + ofEra / 4 - ofEra / 100 + ofYear - 719_468
    }

    static func text(of number: Int) -> String {
        let shifted = number + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let ofEra = shifted - era * 146_097
        let yearOfEra = (ofEra - ofEra / 1460 + ofEra / 36524 - ofEra / 146_096) / 365
        let ofYear = ofEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let position = (5 * ofYear + 2) / 153
        let month = position < 10 ? position + 3 : position - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        return "\(Self.padded(year, 4))-\(Self.padded(month, 2))-\(Self.padded(ofYear - (153 * position + 2) / 5 + 1, 2))"
    }

    // MARK: Private

    private static func padded(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}
