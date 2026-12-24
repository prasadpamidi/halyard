#if canImport(FoundationModels)
    import Foundation
    import FoundationModels
    import Halyard
    import Logging
    import NaturalLanguage

    private let queryLogger = Logger(label: "com.halyard.query-result")

    // MARK: - FoundationModelsQueryResultTool

    /// `QueryResultTool` for Apple's on-device model.
    ///
    /// The chat's session fixes its tools before any result arrives, so
    /// their arguments can't list a result's columns. This tool takes the
    /// question, and a second, short session picks the column from the
    /// result's own. Code reads the days and numbers in the question
    /// (`QuestionDetails`) and works out every figure over them
    /// (`TableQueryForm`), because the model did neither reliably.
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
            guard let form = TableQueryForm(result, timeZone: self.timeZone) else {
                throw TableQueryError.noTables(input.id)
            }
            var details = self.details(input.question)
            let namedDays = details.namedDays
            var picked: [String] = []
            do {
                (picked, details) = try await self.fill(form, question: input.question, details: details)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                queryLogger.notice("no column picked, so all are answered: \(error)")
            }
            let columns = self.columns(picked: picked, question: input.question, form: form)
            let answer = try form.answer(columns: columns, details: details)
            return Output(answer: [namedDays, answer].compactMap(\.self).joined(separator: " "))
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

        /// Whether `text` is surely not English. The recognizer takes
        /// "Longest flight in km?" for Indonesian, at 0.39; asked for a
        /// time then, the model makes one up.
        static func isForeign(_ text: String) -> Bool {
            let recognizer = NLLanguageRecognizer()
            recognizer.processString(text)
            guard let best = recognizer.languageHypotheses(withMaximum: 1).first else {
                return false
            }
            return best.key != .english && best.value > 0.7
        }

        /// The model's pick, then the columns the question names outright.
        func columns(picked: [String], question: String, form: TableQueryForm) -> [String] {
            let named = [self.userMessage, question].compactMap(\.self)
                .flatMap { form.columns(namedIn: $0, partly: picked.isEmpty) }
            return (picked + named).reduce(into: []) { all, column in
                if !all.contains(column) {
                    all.append(column)
                }
            }
        }

        /// What code reads from the question. `times` is `nil` when only
        /// the model can say: `QuestionDetails` reads English, and dates
        /// written as digits.
        func details(_ question: String) -> QuestionDetails {
            let texts = [self.userMessage, question].compactMap(\.self).filter { !$0.isEmpty }
            let read = texts.map { QuestionDetails(reading: $0, now: self.now(), timeZone: self.timeZone) }
            // The user's words first: the rewording often drops the period.
            // It counts for "and the average?", which names none.
            let numbers = read.first { !$0.numbers.isEmpty }?.numbers ?? []
            guard let named = read.first(where: { $0.times?.isEmpty != true }) else {
                let isEnglish = !Self.isForeign(texts.first ?? "")
                return QuestionDetails(times: isEnglish ? [] : nil, numbers: numbers)
            }
            return QuestionDetails(times: named.times, numbers: numbers)
        }

        /// The columns the model picks, and `details` with the time it
        /// read when code couldn't.
        func fill(
            _ form: TableQueryForm,
            question: String,
            details: QuestionDetails
        ) async throws -> ([String], QuestionDetails) {
            let asksForTime = details.times == nil
            let time = TableQueryForm.timeInstructions(now: self.now(), timeZone: self.timeZone)
            let session = LanguageModelSession(instructions: form.instructions + (asksForTime ? "\n" + time : ""))
            let content = try await session.respond(
                to: Self.prompt(question, userMessage: self.userMessage),
                schema: Self.schema(columns: form.columns, asksForTime: asksForTime),
                options: FoundationModels.GenerationOptions(sampling: .greedy, maximumResponseTokens: 160)
            ).content
            let columns = try content.value([String].self, forProperty: "columns")
            guard asksForTime else {
                return (columns, details)
            }
            var details = details
            details.times = []
            if let date = try content.value(String?.self, forProperty: "date"), !date.isEmpty {
                details.times = [.day(date)]
            } else if let last = try content.value(Int?.self, forProperty: "last"), last > 0 {
                let unit = try content.value(String?.self, forProperty: "last_unit")
                    .flatMap(TableQuery.Period.Unit.init) ?? .days
                details.times = [.newest(.init(count: last, unit: unit))]
            }
            return (columns, details)
        }

        // MARK: Private

        private let store: any ToolResultStore
        private let userMessage: String?
        private let timeZone: TimeZone
        private let now: @Sendable () -> Date

        private static func schema(columns: [String], asksForTime: Bool) throws -> GenerationSchema {
            typealias Property = DynamicGenerationSchema.Property
            var properties = [
                Property(name: "columns", schema: DynamicGenerationSchema(
                    arrayOf: DynamicGenerationSchema(name: "Column", anyOf: columns),
                    minimumElements: 1,
                    maximumElements: 3
                )),
            ]
            if asksForTime {
                properties += [
                    Property(
                        name: "date",
                        description: "YYYY-MM-DD",
                        schema: DynamicGenerationSchema(type: String.self),
                        isOptional: true
                    ),
                    Property(
                        name: "last",
                        description: "How many of the newest days, weeks or months",
                        schema: DynamicGenerationSchema(type: Int.self),
                        isOptional: true
                    ),
                    Property(
                        name: "last_unit",
                        description: "The unit of last",
                        schema: DynamicGenerationSchema(
                            name: "Unit",
                            anyOf: TableQuery.Period.Unit.allCases.map(\.rawValue)
                        ),
                        isOptional: true
                    ),
                ]
            }
            return try GenerationSchema(
                root: DynamicGenerationSchema(name: "Query", properties: properties),
                dependencies: []
            )
        }
    }
#endif
