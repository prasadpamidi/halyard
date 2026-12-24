#if canImport(FoundationModels)
    import Foundation
    import FoundationModels
    import Halyard
    import Logging

    private let queryLogger = Logger(label: "com.halyard.query-result")

    // MARK: - FoundationModelsQueryResultTool

    /// `QueryResultTool` for Apple's on-device model.
    ///
    /// The chat's session fixes its tools before any result arrives, so
    /// their arguments can't list a result's columns. This tool takes the
    /// question, and a second, short session with the real columns and
    /// operations as closed choices turns it into a `TableQuery`. In that
    /// setup the model chose right for 46 of 48 questions over sixteen
    /// layouts and 22 of 24 over twenty columns; writing JavaScript for
    /// the same questions it got 3 of 48.
    ///
    /// ```swift
    /// let query = registerFoundationModelsTool(FoundationModelsQueryResultTool())
    /// // query.anyTool → AgentConfig.tools, query.factory → typedTools
    /// ```
    ///
    /// Use the same store as the policies that save results (both default
    /// to `InMemoryToolResultStore.shared`).
    @available(iOS 26.0, macOS 26.0, *)
    public struct FoundationModelsQueryResultTool: GenerableTool {
        // MARK: Lifecycle

        /// - Parameters:
        ///   - store: The store the policies save to.
        ///   - userMessage: What the user wrote this turn. Pass it when you
        ///     can: the chat's model rewords the question for the tool, and
        ///     "calories eaten in the last week" reached it as a sum over
        ///     the whole month.
        ///   - timeZone: The user's.
        ///   - now: The clock "today" and "yesterday" are read from.
        public init(
            store: any ToolResultStore = InMemoryToolResultStore.shared,
            userMessage: String? = nil,
            timeZone: TimeZone = .current,
            now: @escaping @Sendable () -> Date = { Date() }
        ) {
            self.store = store
            self.userMessage = userMessage
            self.timeZone = timeZone
            self.now = now
        }

        // MARK: Public

        @Generable
        public struct Input: Codable, Sendable {
            @Guide(description: "The saved result's id, such as result-1a2b3c.")
            public var id: String
            @Guide(description: "The user's question, with what to measure and any day, period or number in it.")
            public var question: String
        }

        public typealias Output = QueryResultTool.Output

        public static let name = QueryResultTool.name
        public static let description = QueryResultTool.description

        public static var inputSchema: JSONSchema {
            .object(
                properties: [
                    "id": .string(description: "The saved result's id, such as result-1a2b3c."),
                    "question": .string(
                        description: "The user's question, with what to measure and any day, period or number in it."
                    ),
                ],
                required: ["id", "question"]
            )
        }

        public func call(_ input: Input, context _: ToolContext) async throws -> Output {
            let result = try await QueryResultTool.tables(of: input.id, in: self.store)
            guard let form = TableQueryForm(result, timeZone: self.timeZone, now: self.now()) else {
                throw TableQueryError.noTables(input.id)
            }
            do {
                let query = try await Self.fill(form, question: Self.prompt(input.question, userMessage: self.userMessage))
                return try Output(answer: form.answer(query))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                queryLogger.notice("query not filled in: \(error)")
                return Output(answer: form.overview)
            }
        }

        // MARK: Internal

        /// The user's words decide; the model's rewording says what "it" is
        /// in "and the average?".
        static func prompt(_ question: String, userMessage: String?) -> String {
            guard let userMessage, !userMessage.isEmpty, userMessage != question else {
                return String(question.prefix(500))
            }
            return "The user wrote: \(userMessage.prefix(500))\nIn other words, perhaps wrongly: \(question.prefix(300))"
        }

        /// `question` as the model fills in `form`.
        static func fill(_ form: TableQueryForm, question: String) async throws -> TableQuery {
            let session = LanguageModelSession(instructions: form.instructions)
            let response = try await session.respond(
                to: question,
                schema: self.schema(columns: form.columns),
                options: FoundationModels.GenerationOptions(sampling: .greedy, maximumResponseTokens: 160)
            )
            let content = response.content
            let operation = try content.value(String.self, forProperty: "operation")
            guard let operation = TableQuery.Operation(rawValue: operation) else {
                throw TableQueryError.unknownOperation(operation)
            }
            let unit = try TableQuery.Period.Unit(rawValue: content.value(String.self, forProperty: "period"))
            let last = try content.value(Int?.self, forProperty: "last")
            return try TableQuery(
                column: content.value(String.self, forProperty: "column"),
                operation: operation,
                date: content.value(String?.self, forProperty: "date"),
                // "Last week" is a week without a number.
                period: unit.map { TableQuery.Period(count: max(last ?? 1, 1), unit: $0) },
                threshold: content.value(Double?.self, forProperty: "threshold")
            )
        }

        // MARK: Private

        private let store: any ToolResultStore
        private let userMessage: String?
        private let timeZone: TimeZone
        private let now: @Sendable () -> Date

        private static func schema(columns: [String]) throws -> GenerationSchema {
            typealias Property = DynamicGenerationSchema.Property
            func choice(_ name: String, of values: [String]) -> DynamicGenerationSchema {
                DynamicGenerationSchema(name: name, anyOf: values)
            }
            let root = DynamicGenerationSchema(name: "Query", properties: [
                Property(name: "column", schema: choice("Column", of: columns)),
                Property(
                    name: "operation",
                    schema: choice("Operation", of: TableQuery.Operation.allCases.map(\.rawValue))
                ),
                // Required, so the model has to decide. As two optional
                // fields it left the unit out ("the last three weeks"
                // became 3 days) or both ("the past fortnight").
                Property(
                    name: "period",
                    description: "What the question limits it to: the newest days, weeks or months, or everything",
                    schema: choice("Period", of: ["everything"] + TableQuery.Period.Unit.allCases.map(\.rawValue))
                ),
                Property(
                    name: "last",
                    description: "How many days, weeks or months; leave out for everything",
                    schema: DynamicGenerationSchema(type: Int.self),
                    isOptional: true
                ),
                Property(
                    name: "date",
                    description: "YYYY-MM-DD, only for value_on_date",
                    schema: DynamicGenerationSchema(type: String.self),
                    isOptional: true
                ),
                Property(
                    name: "threshold",
                    description: "Only for count_below and count_above",
                    schema: DynamicGenerationSchema(type: Double.self),
                    isOptional: true
                ),
            ])
            return try GenerationSchema(root: root, dependencies: [])
        }
    }
#endif
