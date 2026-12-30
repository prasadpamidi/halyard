#if HALYARD_MLX
    import Foundation
    import Halyard
    import MLXLMCommon

    // MARK: - Gemma4ToolCallStreamParser

    /// Streaming parser for Gemma 4's tool-call output format. The
    /// chat template emits:
    ///
    /// ```
    /// <|tool_call>call:NAME{
    ///     key1:<|"|>string value<|"|>,
    ///     key2:42
    /// }<tool_call|>
    /// ```
    ///
    /// Sometimes the model writes a string as `"text"` instead of in its
    /// `<|"|>` markers. `mlx-swift-lm`'s reader then keeps the quotes as part
    /// of the value, and the tool gets text nobody meant. Once it has read
    /// the call, those quotes can't be told from ones the model wanted. So
    /// `MLXProvider` has the library leave Gemma 4's calls in the `.chunk`
    /// stream. This parser finds them there, puts such a string in markers,
    /// and gives the call to the library's reader, which knows the types the
    /// tools declare.
    ///
    /// The parser is a small two-state machine over text chunks. It
    /// holds back any trailing prefix that could be the start of a
    /// `<|tool_call>` marker so partial markers split across chunk
    /// boundaries don't leak into the user-visible text.
    struct Gemma4ToolCallStreamParser {
        // MARK: Lifecycle

        init(tools: [ToolSpec]? = nil) {
            self.tools = tools
        }

        // MARK: Internal

        enum Event {
            case textDelta(String)
            case toolCall(Halyard.ToolCall)
        }

        mutating func process(_ chunk: String) -> [Event] {
            self.buffer.append(chunk)
            var events: [Event] = []
            while !self.buffer.isEmpty {
                if self.insideToolCall {
                    guard let endRange = self.buffer.range(of: Self.endMarker) else {
                        // Wait for more data to complete the block.
                        break
                    }
                    let interior = String(self.buffer[..<endRange.lowerBound])
                    self.buffer.removeSubrange(self.buffer.startIndex..<endRange.upperBound)
                    self.insideToolCall = false
                    if let call = self.call(from: interior) {
                        events.append(.toolCall(call))
                    }
                } else {
                    if let startRange = self.buffer.range(of: Self.startMarker) {
                        let before = String(self.buffer[..<startRange.lowerBound])
                        if !before.isEmpty {
                            events.append(.textDelta(before))
                        }
                        self.buffer.removeSubrange(self.buffer.startIndex..<startRange.upperBound)
                        self.insideToolCall = true
                    } else {
                        // Hold back the trailing N-1 chars — the next
                        // chunk might complete a `<|tool_call>` marker.
                        let holdback = Self.startMarker.count - 1
                        let safeCount = max(0, self.buffer.count - holdback)
                        if safeCount > 0 {
                            let safeText = String(self.buffer.prefix(safeCount))
                            self.buffer.removeFirst(safeCount)
                            events.append(.textDelta(safeText))
                        }
                        break
                    }
                }
            }
            return events
        }

        mutating func flush() -> [Event] {
            var events: [Event] = []
            if self.insideToolCall {
                // The model can stop right after the closing brace. Half a
                // call has no closing brace, and is dropped.
                if let call = self.call(from: self.buffer) {
                    events.append(.toolCall(call))
                }
                self.buffer = ""
                self.insideToolCall = false
            } else if !self.buffer.isEmpty {
                events.append(.textDelta(self.buffer))
                self.buffer = ""
            }
            return events
        }

        // MARK: Private

        private static let startMarker = "<|tool_call>"
        private static let endMarker = "<tool_call|>"

        private static let stringMarker = "<|\"|>"

        private let tools: [ToolSpec]?
        private var buffer = ""
        private var insideToolCall = false

        /// Puts each argument written as one ordinary JSON string in Gemma's
        /// markers. Everything else stays as written. Strings inside a list or
        /// an object stay too: the library reads those as JSON.
        private static func markingQuotedStrings(in call: String) -> String {
            var result = ""
            var rest = call[...]
            var depth = 0
            while let character = rest.first {
                if let string = self.markedString(startingAt: rest) {
                    result += string
                    rest = rest[string.endIndex...]
                } else if character == "\"", let string = self.quotedString(startingAt: rest) {
                    rest = rest[string.endIndex...]
                    let isWholeArgument = depth == 1
                        && result.last { !$0.isWhitespace } == ":"
                        && rest.first { !$0.isWhitespace }.map { ",}".contains($0) } == true
                    result += isWholeArgument ? self.marking(string) : String(string)
                } else {
                    if "{[".contains(character) {
                        depth += 1
                    } else if "}]".contains(character) {
                        depth -= 1
                    }
                    result.append(character)
                    rest.removeFirst()
                }
            }
            return result
        }

        /// The text up to and including the closing marker.
        private static func markedString(startingAt text: Substring) -> Substring? {
            guard text.hasPrefix(self.stringMarker),
                  let end = text.dropFirst(self.stringMarker.count).range(of: self.stringMarker) else {
                return nil
            }
            return text[..<end.upperBound]
        }

        /// The text up to and including the closing quote.
        private static func quotedString(startingAt text: Substring) -> Substring? {
            var isEscaped = false
            for index in text.indices.dropFirst() {
                if isEscaped {
                    isEscaped = false
                } else if text[index] == "\\" {
                    isEscaped = true
                } else if text[index] == "\"" {
                    return text[...index]
                }
            }
            return nil
        }

        /// A string JSON can't read, such as one with a line break or a stray
        /// backslash in it, still loses its quotes.
        private static func marking(_ string: Substring) -> String {
            let text = (try? JSONDecoder().decode(String.self, from: Data(string.utf8)))
                ?? String(string.dropFirst().dropLast())
            return self.stringMarker + text + self.stringMarker
        }

        private func call(from interior: String) -> Halyard.ToolCall? {
            let call = Self.startMarker + Self.markingQuotedStrings(in: interior) + Self.endMarker
            return ToolCallFormat.gemma4.createParser()
                .parse(content: call, tools: self.tools)
                .map(MLXToolBridge.halyardToolCall(from:))
        }
    }
#endif
