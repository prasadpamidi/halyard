#if HALYARD_MLX
    import Foundation
    import Halyard

    // MARK: - Gemma4ArgumentReader

    /// Reads the arguments of a Gemma 4 tool call: `{key:value,…}`.
    ///
    /// Gemma wraps a string in `<|"|>` markers, but sometimes writes an
    /// ordinary JSON string instead. Text between markers is taken as it is,
    /// quotes included. An ordinary string loses its quotes and escapes.
    /// Objects and lists can hold either, with or without quotes on the keys.
    struct Gemma4ArgumentReader {
        // MARK: Lifecycle

        init(_ text: Substring) {
            self.rest = text
        }

        // MARK: Internal

        /// `nil` when the text doesn't start with an object that closes.
        mutating func object() -> [String: JSONValue]? {
            self.skipSpace()
            guard self.take("{") else {
                return nil
            }
            var result: [String: JSONValue] = [:]
            while true {
                self.skipSpace()
                if self.take("}") {
                    return result
                }
                if self.take(",") {
                    continue
                }
                guard let key = self.key(), let value = self.value() else {
                    return nil
                }
                result[key] = value
            }
        }

        // MARK: Private

        private static let marker = "<|\"|>"

        private var rest: Substring

        private mutating func key() -> String? {
            let key: String
            if let quoted = self.markedString() ?? self.jsonString(before: [":"]) {
                key = quoted
            } else {
                let name = self.rest.prefix { !":,{}".contains($0) }
                self.rest = self.rest[name.endIndex...]
                key = name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            self.skipSpace()
            return !key.isEmpty && self.take(":") ? key : nil
        }

        private mutating func value() -> JSONValue? {
            self.skipSpace()
            if let string = self.markedString() ?? self.jsonString(before: [",", "}", "]"]) {
                return .string(string)
            }
            switch self.rest.first {
            case "{": return self.object().map(JSONValue.object)
            case "[": return self.list().map(JSONValue.array)
            default: return self.bareValue()
            }
        }

        private mutating func list() -> [JSONValue]? {
            self.rest.removeFirst()
            var result: [JSONValue] = []
            while true {
                self.skipSpace()
                if self.take("]") {
                    return result
                }
                if self.take(",") {
                    continue
                }
                guard let value = self.value() else {
                    return nil
                }
                result.append(value)
            }
        }

        /// The text up to the next marker, exactly as written.
        private mutating func markedString() -> String? {
            guard self.rest.hasPrefix(Self.marker) else {
                return nil
            }
            let text = self.rest.dropFirst(Self.marker.count)
            guard let end = text.range(of: Self.marker) else {
                return nil
            }
            self.rest = text[end.upperBound...]
            return String(text[..<end.lowerBound])
        }

        /// A JSON string, if one of `ends` or nothing follows it. `"a" or "b"`
        /// is not one string, so its quotes belong to the value.
        private mutating func jsonString(before ends: Set<Character>) -> String? {
            guard self.rest.first == "\"" else {
                return nil
            }
            var index = self.rest.index(after: self.rest.startIndex)
            while index < self.rest.endIndex, self.rest[index] != "\"" {
                if self.rest[index] == "\\" {
                    self.rest.formIndex(after: &index)
                    guard index < self.rest.endIndex else {
                        return nil
                    }
                }
                self.rest.formIndex(after: &index)
            }
            guard index < self.rest.endIndex else {
                return nil
            }
            let after = self.rest[self.rest.index(after: index)...]
            if let next = after.first(where: { !$0.isWhitespace }), !ends.contains(next) {
                return nil
            }
            let written = self.rest[...index]
            self.rest = after
            // A string JSON can't read, such as one with a line break or a
            // stray backslash in it, still loses its quotes.
            return (try? JSONDecoder().decode(String.self, from: Data(written.utf8)))
                ?? String(written.dropFirst().dropLast())
        }

        /// A number, `true`, `false`, `null`, or text written without any
        /// quotes, up to the comma or bracket that ends it.
        private mutating func bareValue() -> JSONValue? {
            var depth = 0
            var index = self.rest.startIndex
            while index < self.rest.endIndex {
                let character = self.rest[index]
                if depth == 0, ",}]".contains(character) {
                    break
                }
                if "{[".contains(character) {
                    depth += 1
                } else if "}]".contains(character) {
                    depth -= 1
                }
                self.rest.formIndex(after: &index)
            }
            guard index < self.rest.endIndex else {
                return nil
            }
            let text = self.rest[..<index].trimmingCharacters(in: .whitespacesAndNewlines)
            self.rest = self.rest[index...]
            switch text {
            case "true": return .bool(true)
            case "false": return .bool(false)
            case "null": return .null
            default: break
            }
            if let integer = Int64(text) {
                return .integer(integer)
            }
            return Double(text).map(JSONValue.number) ?? .string(text)
        }

        private mutating func skipSpace() {
            self.rest = self.rest.drop(while: \.isWhitespace)
        }

        private mutating func take(_ character: Character) -> Bool {
            guard self.rest.first == character else {
                return false
            }
            self.rest.removeFirst()
            return true
        }
    }
#endif
