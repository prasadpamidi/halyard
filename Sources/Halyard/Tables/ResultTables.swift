import Foundation

// MARK: - ResultTables

/// Reads a tool result into tables and single values.
///
/// Servers put the same week of data in many layouts: rows, rows with
/// nested values, an object keyed by date, parallel lists, numbers as
/// text, several metrics in one list, all of it again as JSON inside a
/// string. Each layout here has its own rule, and one that no rule
/// matches is left alone: a guess would become a wrong number with
/// nothing to show for it.
public struct ResultTables: Sendable, Equatable {
    // MARK: Lifecycle

    /// `nil` when `text` holds no JSON object or array to read.
    public init?(text: String, maximumRows: Int = 5000) {
        guard let parsed = JSONInText.parse(text) else {
            return nil
        }
        self.init(parsed.value, maximumRows: maximumRows, preface: parsed.preface)
    }

    public init(_ value: JSONValue, maximumRows: Int = 5000) {
        self.init(value, maximumRows: maximumRows, preface: nil)
    }

    private init(_ value: JSONValue, maximumRows: Int, preface: String?) {
        var preface = preface
        let whole = JSONInText.unwrapped(value, preface: &preface)
        var reader = TableReader(maximumRows: maximumRows)
        reader.read(whole, path: [], depth: 0)
        self.tables = reader.tables
        self.values = reader.values
        self.preface = preface
    }

    // MARK: Public

    /// One value outside every table.
    public struct Value: Sendable, Equatable {
        public let path: [String]
        public let value: JSONValue

        public var name: String {
            self.path.isEmpty ? "value" : self.path.joined(separator: ".")
        }
    }

    /// In the order of their paths.
    public let tables: [ResultTable]
    public let values: [Value]
    /// What the server wrote around the JSON.
    public let preface: String?

    /// The table a result is about, for a chart that has room for one:
    /// one with numbers, over days before one that isn't, and the days
    /// themselves before the entries inside them.
    public var main: ResultTable? {
        func rank(_ table: ResultTable) -> Int {
            let isInside = self.tables.contains { other in
                other.path.count < table.path.count && !other.path.isEmpty && table.path.starts(with: other.path)
            }
            return (table.numberColumns.isEmpty ? 4 : 0) + (table.dateColumn == nil ? 2 : 0) + (isInside ? 1 : 0)
        }
        return self.tables.enumerated().min { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }?.element
    }
}

// MARK: - JSONInText

/// JSON a server wrapped in text.
enum JSONInText {
    // MARK: Internal

    struct Parsed {
        let value: JSONValue
        let preface: String?
    }

    /// The JSON in `text`: the whole of it, or the blocks in it when they
    /// are most of what there is ("Here is your history: [...]", or one
    /// object on each line). A few sentences around a short list still
    /// count: hosts add notes of their own.
    static func parse(_ text: String) -> Parsed? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Self.decode(trimmed) {
            return Self.isContainer(value) ? Parsed(value: value, preface: nil) : nil
        }
        let bytes = Array(trimmed.utf8)
        var found: [JSONValue] = []
        var rest: [UInt8] = []
        var covered = 0
        var failures = 0
        var index = 0
        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "{") || bytes[index] == UInt8(ascii: "[") else {
                rest.append(bytes[index])
                index += 1
                continue
            }
            guard failures < 20, let end = Self.end(ofBlockAt: index, in: bytes) else {
                rest += bytes[index...]
                break
            }
            if let block = String(bytes: bytes[index...end], encoding: .utf8), let value = Self.decode(block),
               Self.isContainer(value) {
                found.append(value)
                covered += end - index + 1
                index = end + 1
            } else {
                failures += 1
                rest.append(bytes[index])
                index += 1
            }
        }
        guard !found.isEmpty, bytes.count - covered <= max(covered, 600) else {
            return nil
        }
        let preface = (String(bytes: rest, encoding: .utf8) ?? "")
            .replacingOccurrences(of: "```json", with: "")
            .replacingOccurrences(of: "```", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.init(charactersIn: ",")))
        return Parsed(value: Self.joined(found), preface: preface.isEmpty ? nil : preface)
    }

    /// `value` with a payload held as text opened up: `{"text": "[…]"}`
    /// from an MCP server, `{"status": 200, "body": "[…]"}` from HTTP,
    /// `[{"type": "text", "text": "…"}]` as MCP sends content. Only near
    /// the top: a string deep in a payload is somebody's text.
    static func unwrapped(_ value: JSONValue, preface: inout String?) -> JSONValue {
        var value = value
        for _ in 0..<3 {
            switch value {
            case let .string(text):
                guard let parsed = Self.parse(text) else {
                    return value
                }
                preface = preface ?? parsed.preface
                value = parsed.value
            case let .array(items):
                let texts = items.compactMap { item -> String? in
                    guard case let .object(fields) = item, fields["type"] == .string("text") else {
                        return nil
                    }
                    return fields["text"]?.stringValue
                }
                guard !texts.isEmpty, texts.count == items.count,
                      let parsed = Self.parse(texts.joined(separator: "\n")) else {
                    return value
                }
                preface = preface ?? parsed.preface
                value = parsed.value
            case var .object(fields):
                guard let key = Self.wrapperKeys.first(where: { key in
                    fields[key]?.stringValue.map { Self.parse($0) != nil } ?? false
                }), let text = fields[key]?.stringValue, let parsed = Self.parse(text) else {
                    return value
                }
                preface = preface ?? parsed.preface
                if fields.count == 1 {
                    value = parsed.value
                } else if case let .object(inner) = parsed.value, inner.keys.allSatisfy({ fields[$0] == nil }) {
                    fields[key] = nil
                    value = .object(fields.merging(inner) { outer, _ in outer })
                } else {
                    fields[key] = parsed.value
                    return .object(fields)
                }
            default:
                return value
            }
        }
        return value
    }

    // MARK: Private

    private static let wrapperKeys = ["text", "body", "content", "output"]

    /// Several blocks as one value. One record on each line is a list; an
    /// object of arguments beside an object of data are two parts of one,
    /// and as a list they became a table of two rows that added up
    /// nothing.
    private static func joined(_ found: [JSONValue]) -> JSONValue {
        let objects = found.compactMap(\.objectValue)
        guard found.count > 1 else {
            return found[0]
        }
        guard objects.count == found.count,
              Set(objects.flatMap(\.keys)).count == objects.map(\.count).reduce(0, +) else {
            return .array(found)
        }
        return .object(objects.reduce(into: [:]) { all, part in all.merge(part) { first, _ in first } })
    }

    private static func decode(_ text: String) -> JSONValue? {
        try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    private static func isContainer(_ value: JSONValue) -> Bool {
        switch value {
        case .array, .object: true
        // JSON sent as a JSON string.
        case let .string(text): Self.decode(text).map(Self.isContainer) ?? false
        default: false
        }
    }

    private static func end(ofBlockAt start: Int, in bytes: [UInt8]) -> Int? {
        var depth = 0
        var inString = false
        var escaped = false
        for index in start..<bytes.count {
            let byte = bytes[index]
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""):
                inString = true
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
                if depth == 0 {
                    return index
                }
            default:
                break
            }
        }
        return nil
    }
}
