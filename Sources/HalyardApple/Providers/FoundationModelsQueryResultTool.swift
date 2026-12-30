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
            self.madeAt = Date()
        }

        // MARK: Public

        @Generable
        public struct Input: Codable, Sendable {
            @Guide(description: "The id the result says it is saved as.")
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
                    "id": .string(description: "The id the result says it is saved as."),
                    "question": .string(
                        description: "The user's question, with what to measure and any day, period or number in it."
                    ),
                ],
                required: ["id", "question"]
            )
        }

        public func call(_ input: Input, context _: ToolContext) async throws -> Output {
            // Without the user's message the tool may outlive the turn, and
            // the chat no longer hold the earlier answer.
            let isOneTurn = self.userMessage?.isEmpty == false
            var id = input.id
            // "latest" is what the chart tool takes; the data fetched this
            // turn is what the model means by any id it makes up.
            if isOneTurn, await self.store.text(id: id) == nil,
               let newest = await self.store.newestId(savedSince: self.madeAt) {
                id = newest
            }
            let result: ResultTables
            do {
                result = try await QueryResultTool.tables(of: id, in: self.store)
            } catch let error as ToolResultReadError {
                guard let answer = QueryResultTool.nothingSaved(as: input.id) else {
                    throw error
                }
                return answer
            }
            guard let form = TableQueryForm(result, timeZone: self.timeZone) else {
                throw TableQueryError.noTables(id)
            }
            let others = isOneTurn ? await self.others(than: id, question: input.question, form: form) : []
            let key = [
                id, String(others.count), input.question.lowercased(), self.userMessage ?? "",
                self.now().formatted(.iso8601.year().month().day()),
            ].joined(separator: "|")
            // An answer that only says the day isn't there has no figures to
            // point back to.
            let canPointBack = isOneTurn && !self.lacksRows(input.question, form: form, others: others)
            if let answer = await self.given.answer(to: key) {
                return Output(
                    answer: canPointBack
                        ? Self.alreadyGiven
                        : "Asked before, with the same answer. Reply to the user with it now: " + answer
                )
            }
            let answer = try await self.answer(input.question, form: form, others: others)
            let new = await self.given.keep(answer, for: key, id: id)
            return Output(answer: canPointBack ? new ?? Self.alreadyGiven : answer)
        }

        // MARK: Internal

        /// Instead of figures the turn already has. Asked for a week, the
        /// model called for its total, average, highest and lowest one by
        /// one, got all four each time, and filled its window.
        static let alreadyGiven = "The answer above already has these figures. Answer this question with them now, "
            + "without asking for them again."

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

        /// Answers `question` from `form`, and from `others` for a time
        /// `form` has no row for.
        func answer(_ question: String, form: TableQueryForm, others: [TableQueryForm] = []) async throws -> String {
            var details = self.details(question)
            let namedDays = details.namedDays
            var picked: [String] = []
            do {
                (picked, details) = try await self.fill(form, question: question, details: details)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                queryLogger.notice("no column picked, so all are answered: \(error)")
            }
            let columns = self.columns(picked: picked, question: question, form: form)
            var parts = try self.answers(form, others: others, columns: columns, details: details)
            if let added = self.addedTimes(question) {
                // "Days I ate more than 2,500 calories?" was reworded with
                // "in the last 7 days", and "and the average?" with the
                // period it is really about. Nothing tells the two apart.
                var limited = details
                limited.times = added
                try parts.append("If the user means a shorter time:\n" + form.answer(
                    columns: columns,
                    details: limited
                ))
            }
            return ([namedDays].compactMap(\.self) + [parts.joined(separator: "\n")]).joined(separator: " ")
        }

        /// The times that only the rewording names, when the user wrote
        /// a message of their own.
        func addedTimes(_ question: String) -> [QuestionTime]? {
            guard let userMessage, !userMessage.isEmpty, self.read(userMessage).times?.isEmpty == true else {
                return nil
            }
            return self.read(question).times.flatMap { $0.isEmpty ? nil : $0 }
        }

        /// An answer from each result that has rows for the time asked about.
        /// The model fetched the latest weight and the one of four weeks
        /// ago, asked about the first, and was told there is no row for four
        /// weeks ago.
        func answers(
            _ form: TableQueryForm,
            others: [TableQueryForm],
            columns: [String],
            details: QuestionDetails
        ) throws -> [String] {
            var here = details
            var parts: [String] = []
            for other in others {
                let found = form.times(here.times ?? [], onlyIn: other, columns: columns)
                guard !found.isEmpty else {
                    continue
                }
                var there = details
                there.times = found
                try parts.append(other.answer(columns: columns, details: there))
                here.times?.removeAll(where: found.contains)
            }
            // No times left would mean all of them.
            if parts.isEmpty || here.times?.isEmpty == false {
                try parts.insert(form.answer(columns: columns, details: here), at: 0)
            }
            return parts
        }

        /// The other results of this turn, newest first, when `form` has no
        /// row for a time that was asked about.
        func others(than id: String, question: String, form: TableQueryForm) async -> [TableQueryForm] {
            guard self.details(question).times?.contains(where: { !form.hasRows(in: [$0]) }) == true else {
                return []
            }
            var others: [TableQueryForm] = []
            for other in await self.store.ids(savedSince: self.madeAt) where other != id {
                if let tables = try? await QueryResultTool.tables(of: other, in: self.store),
                   let form = TableQueryForm(tables, timeZone: self.timeZone) {
                    others.append(form)
                }
            }
            return others
        }

        /// Whether there is nothing for any time that was asked about.
        func lacksRows(_ question: String, form: TableQueryForm, others: [TableQueryForm]) -> Bool {
            guard let asked = self.details(question).times, !asked.isEmpty else {
                return false
            }
            return ([form] + others).allSatisfy { !$0.hasRows(in: asked) }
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
            let read = texts.map(self.read)
            // The user's words first: the rewording changes them. Its
            // numbers count when theirs have none.
            var details = read.first ?? QuestionDetails()
            details.numbers = read.first { !$0.numbers.isEmpty }?.numbers ?? []
            if details.times?.isEmpty == true, Self.isForeign(texts.first ?? "") {
                details.times = nil
            }
            return details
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
        private let madeAt: Date
        private let userMessage: String?
        private let timeZone: TimeZone
        private let now: @Sendable () -> Date
        private let given = GivenAnswers()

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

        private func read(_ text: String) -> QuestionDetails {
            QuestionDetails(reading: text, now: self.now(), timeZone: self.timeZone)
        }
    }

    // MARK: - GivenAnswers

    /// What the tool has answered, because the model asked the same
    /// question seven times in one turn, a session each.
    actor GivenAnswers {
        // MARK: Internal

        func answer(to key: String) -> String? {
            self.answers[key]
        }

        /// `answer` without the lines an earlier one about the result `id`
        /// had, or `nil` when it had them all. What a line covers ("Over
        /// 2026-12-14 to 2026-12-20, 7 rows.") stays. The best column comes
        /// first, so when its figures were given, those of the others don't
        /// stand in for them: "average daily water" got the average number
        /// of drinks.
        func keep(_ answer: String, for key: String, id: String) -> String? {
            // Enough for one turn, whatever the host's tool lives for.
            if self.answers.count >= 20 {
                self.answers.removeAll()
                self.lines.removeAll()
            }
            self.answers[key] = answer
            let earlier = self.lines[id, default: []]
            let all = answer.split(separator: "\n").map(String.init)
            self.lines[id, default: []].formUnion(all)
            func isHeading(_ line: String) -> Bool {
                line.contains("Over ") || line.hasSuffix(":")
            }
            let hadTheBest = all.first { !isHeading($0) }.map(earlier.contains) ?? false
            // How a line of figures starts: with the average when it is
            // from one row, else with the sum.
            let figures = ["Sum of the ", "Average ", "Each "]
            let new = all.filter { line in
                !earlier.contains(line) && !(hadTheBest && figures.contains(where: line.hasPrefix))
            }
            guard new.contains(where: { !isHeading($0) }) else {
                return nil
            }
            return all.filter { new.contains($0) || isHeading($0) }.joined(separator: "\n")
        }

        // MARK: Private

        private var answers: [String: String] = [:]
        private var lines: [String: Set<String>] = [:]
    }
#endif
