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

        public init(
            store: any ToolResultStore = InMemoryToolResultStore.shared,
            timeZone: TimeZone = .current
        ) {
            self.store = store
            self.timeZone = timeZone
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
            guard let form = TableQueryForm(result, timeZone: self.timeZone) else {
                throw TableQueryError.noTables(input.id)
            }
            do {
                let query = try await Self.fill(form, question: input.question)
                return try Output(answer: form.answer(query))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                queryLogger.notice("query not filled in: \(error)")
                return Output(answer: form.overview)
            }
        }

        // MARK: Internal

        /// `question` as the model fills in `form`.
        static func fill(_ form: TableQueryForm, question: String) async throws -> TableQuery {
            let session = LanguageModelSession(instructions: form.instructions)
            let response = try await session.respond(
                to: String(question.prefix(500)),
                schema: self.schema(columns: form.columns),
                options: FoundationModels.GenerationOptions(sampling: .greedy, maximumResponseTokens: 160)
            )
            let content = response.content
            let operation = try content.value(String.self, forProperty: "operation")
            guard let operation = TableQuery.Operation(rawValue: operation) else {
                throw TableQueryError.unknownOperation(operation)
            }
            let last = try content.value(Int?.self, forProperty: "last")
            let unit = try content.value(String?.self, forProperty: "last_unit")
            return try TableQuery(
                column: content.value(String.self, forProperty: "column"),
                operation: operation,
                date: content.value(String?.self, forProperty: "date"),
                period: last.map { count in
                    TableQuery.Period(count: count, unit: unit.flatMap(TableQuery.Period.Unit.init) ?? .days)
                },
                threshold: content.value(Double?.self, forProperty: "threshold")
            )
        }

        // MARK: Private

        private let store: any ToolResultStore
        private let timeZone: TimeZone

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
                Property(
                    name: "date",
                    description: "YYYY-MM-DD, only for value_on_date",
                    schema: DynamicGenerationSchema(type: String.self),
                    isOptional: true
                ),
                Property(
                    name: "last",
                    description: "Only when the question names the newest days, weeks or months: how many",
                    schema: DynamicGenerationSchema(type: Int.self),
                    isOptional: true
                ),
                Property(
                    name: "last_unit",
                    description: "The unit of last",
                    schema: choice("Unit", of: TableQuery.Period.Unit.allCases.map(\.rawValue)),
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
