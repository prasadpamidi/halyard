#if HALYARD_MLX
    import Foundation
    import MLX
    import MLXLMCommon

    // MARK: - ToolCallOpening

    /// How a model family starts a tool call, up to and including the name.
    struct ToolCallOpening: Equatable {
        /// `<|tool_call>call:NAME{…}<tool_call|>`. A call without arguments
        /// may end the name with `{}`, which can be one token.
        static let gemma4 = ToolCallOpening(marker: "<|tool_call>", lead: "call:", ends: ["{", "{}"])

        /// `<|tool_call_start|>[NAME(…)]<|tool_call_end|>`. Only the first
        /// name of a list follows the marker, so only that one is covered.
        static let lfm2 = ToolCallOpening(marker: "<|tool_call_start|>", lead: "[", ends: ["(", "()"])

        /// The special token that starts a call.
        let marker: String
        /// The text between the marker and the name.
        let lead: String
        /// What may follow the name.
        let ends: [String]
    }

    // MARK: - ToolNameTable

    /// Which tokens may come next while a model writes a tool's name.
    ///
    /// State 0 is ordinary text, where every token is allowed and the
    /// marker leads to state 1. Every other state is a position inside
    /// `lead + name`, and lists the tokens that spell more of an offered
    /// name. All spellings are listed, not only the tokenizer's own, so the
    /// model keeps its usual one.
    struct ToolNameTable: Equatable {
        // MARK: Lifecycle

        /// `nil` when some name can't be spelled with this vocabulary. The
        /// tool would become impossible to call, so nothing is limited.
        init?(names: [String], opening: ToolCallOpening, tokenID: (String) -> Int?) {
            guard !names.isEmpty, let marker = tokenID(opening.marker) else {
                return nil
            }
            let texts = Set(names).sorted().map { opening.lead + $0 }
            var states = ["": 1]
            var queue = [""]
            var rows: [[Step]] = [[Step(token: marker, next: 1)]]
            var spelled: Set<String> = []
            var next = 0
            while next < queue.count {
                let written = queue[next]
                next += 1
                var row: [Step] = []
                for text in texts where text.hasPrefix(written) {
                    if text == written {
                        let ends = opening.ends.compactMap(tokenID).map { Step(token: $0, next: 0) }
                        if !ends.isEmpty {
                            spelled.insert(text)
                        }
                        row += ends
                        continue
                    }
                    let rest = text.dropFirst(written.count)
                    for length in 1...rest.count {
                        guard let token = tokenID(String(rest.prefix(length))) else {
                            continue
                        }
                        let longer = written + rest.prefix(length)
                        if states[longer] == nil {
                            states[longer] = queue.count + 1
                            queue.append(longer)
                        }
                        let step = Step(token: token, next: states[longer] ?? 0)
                        if !row.contains(step) {
                            row.append(step)
                        }
                    }
                }
                rows.append(row)
            }
            // A state nothing leads out of would leave the model no token.
            guard spelled.count == texts.count, rows.allSatisfy({ !$0.isEmpty }) else {
                return nil
            }
            self.rows = rows
        }

        // MARK: Internal

        struct Step: Equatable {
            let token: Int
            let next: Int
        }

        let rows: [[Step]]
    }

    // MARK: - ToolNameProcessor

    /// Lets a model write only the names of tools it was offered.
    ///
    /// Without this, a model can call a tool that doesn't exist: asked for
    /// yesterday's water, Gemma 4 E4B wrote `fitlog__fitlog_get_history`.
    /// Text and arguments are left alone.
    ///
    /// The state stays an `MLXArray` and the table is looked up on the GPU,
    /// so a sampled token is never read back and generation isn't slowed.
    struct ToolNameProcessor: LogitProcessor {
        // MARK: Lifecycle

        init(table: ToolNameTable) {
            let width = table.rows.map(\.count).max() ?? 1
            var tokens: [Int32] = []
            var next: [Int32] = []
            for row in table.rows {
                // Repeating a step changes nothing.
                let padded = row + Array(repeating: row[0], count: width - row.count)
                tokens += padded.map { Int32($0.token) }
                next += padded.map { Int32($0.next) }
            }
            self.tokens = MLXArray(tokens, [table.rows.count, width])
            self.next = MLXArray(next, [table.rows.count, width])
            self.state = MLXArray([Int32(0)])
        }

        // MARK: Internal

        mutating func prompt(_: MLXArray) {
            self.state = MLXArray([Int32(0)])
        }

        func process(logits: MLXArray) -> MLXArray {
            let allowed = self.tokens[self.state]
            let nothing = MLXArray.full(logits.shape, values: MLXArray(-Float.infinity).asType(logits.dtype))
            let limited = putAlong(
                nothing,
                allowed,
                values: takeAlong(logits, allowed, axis: -1),
                axis: -1
            )
            return which(self.state[0..., .newAxis] .== 0, logits, limited)
        }

        /// A token the row doesn't list leads back to ordinary text.
        mutating func didSample(token: MLXArray) {
            let sampled = token.asType(.int32).reshaped([1, 1])
            let hits = self.tokens[self.state] .== sampled
            self.state = which(hits, self.next[self.state], MLXArray(Int32(0))).max(axis: -1)
        }

        // MARK: Private

        private let tokens: MLXArray
        private let next: MLXArray
        private var state: MLXArray
    }

    extension GenerationComponents {
        /// Limits tool names to `names`, for a family whose calls have a
        /// known opening. Changes nothing for other families, or when the
        /// vocabulary can't spell every name.
        static func offering(
            tools names: [String],
            opening: ToolCallOpening?,
            tokenizer: any MLXLMCommon.Tokenizer
        ) -> GenerationComponents {
            guard let opening else {
                return GenerationComponents()
            }
            let unknown = tokenizer.unknownTokenId
            let table = ToolNameTable(names: names, opening: opening) { text in
                guard let id = tokenizer.convertTokenToId(text), id != unknown else {
                    return nil
                }
                return id
            }
            guard let table else {
                return GenerationComponents()
            }
            return GenerationComponents().appendingLogitProcessor { ToolNameProcessor(table: table) }
        }
    }
#endif
