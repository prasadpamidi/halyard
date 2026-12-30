#if HALYARD_MLX
    import Foundation
    import Halyard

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
    /// `mlx-swift-lm` has a reader for this format, but it keeps the quotes
    /// of a string the model wrote as `"text"`, so a tool got a value that
    /// was never meant. `MLXProvider` has the library leave Gemma 4's calls
    /// alone and pulls them out of the raw `.chunk` stream here.
    ///
    /// The parser is a small two-state machine over text chunks. It
    /// holds back any trailing prefix that could be the start of a
    /// `<|tool_call>` marker so partial markers split across chunk
    /// boundaries don't leak into the user-visible text. The arguments
    /// are read by `Gemma4ArgumentReader`.
    struct Gemma4ToolCallStreamParser {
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
                    if let call = Self.parseInterior(interior) {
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
                // Incomplete tool call at end of stream — drop the
                // partial buffer rather than try to parse half a call.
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

        private var buffer = ""
        private var insideToolCall = false

        // MARK: Interior parser

        private static func parseInterior(_ interior: String) -> Halyard.ToolCall? {
            var trimmed = interior.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("call:") else {
                return nil
            }
            trimmed.removeFirst("call:".count)
            guard let braceIdx = trimmed.firstIndex(of: "{") else {
                return nil
            }
            let name = String(trimmed[..<braceIdx])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                return nil
            }
            var reader = Gemma4ArgumentReader(trimmed[braceIdx...])
            guard let arguments = reader.object() else {
                return nil
            }
            return Halyard.ToolCall(
                id: UUID().uuidString,
                name: name,
                arguments: .object(arguments)
            )
        }
    }
#endif
