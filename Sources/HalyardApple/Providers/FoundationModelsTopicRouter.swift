#if canImport(FoundationModels)

    import Foundation
    import FoundationModels
    import Halyard
    import Logging

    private let topicLogger = Logger(label: "com.halyard.topic-router")

    // MARK: - FoundationModelsTopicRouter

    /// Asks Apple's on-device model one closed question before the request
    /// is built: does this message need the service just used, or not.
    ///
    /// The answer is generated as one of a fixed set of words, in a
    /// session of its own, so the reply can only be a decision and none of
    /// it reaches the chat. It reads any language the model does and needs
    /// no word lists.
    @available(iOS 26.0, macOS 26.0, *)
    public struct FoundationModelsTopicRouter: TopicRouter {
        // MARK: Lifecycle

        /// - Parameter prompt: The instructions and the answers to pick from.
        public init(prompt: Prompt = .needs) {
            self.prompt = prompt
        }

        // MARK: Public

        public struct Prompt: Sendable {
            // MARK: Public

            /// Asks what the message needs: the service, a saved fact or
            /// neither.
            public static let needs = Self(
                instructions: """
                You route messages in a chat app. The user just used a connected service. Decide what is \
                needed to answer their new message.
                service: it reads or changes the user's data in the service, or continues, corrects or asks \
                about the last exchange.
                fact: one of the known facts about the user already answers it.
                general: anything else, such as general knowledge, writing, jokes, greetings or thanks.
                """,
                choices: [("fact", .newTopic), ("general", .newTopic), ("service", .continuesTask)]
            )

            // MARK: Internal

            let instructions: String
            /// The answers to pick from, in the order the model sees them.
            let choices: [(answer: String, decision: TopicDecision)]
            /// Has the model write this about the message before it picks.
            /// Naming the request first took wrong answers from 70 to 16 of
            /// 289 with the same instructions, for 0.6 s more.
            var writesFirst: String?
            /// First asks, without mentioning the service, whether a known
            /// fact answers the message, and leaves the service if so.
            var checksFactsFirst = false
        }

        public func route(_ request: TopicRequest) async -> TopicDecision? {
            guard SystemLanguageModel.default.isAvailable else {
                return nil
            }
            do {
                if self.prompt.checksFactsFirst, !request.knownFacts.isEmpty {
                    let answer = try await Self.pick(
                        from: ["yes", "no"],
                        instructions: Self.factInstructions,
                        question: Self.factQuestion(for: request)
                    )
                    if answer == "yes" {
                        return .newTopic
                    }
                }
                let answer = try await Self.pick(
                    from: self.prompt.choices.map(\.answer),
                    instructions: self.prompt.instructions,
                    question: Self.question(for: request),
                    writesFirst: self.prompt.writesFirst
                )
                return self.prompt.choices.first { $0.answer == answer }?.decision
            } catch {
                topicLogger.notice("topic routing failed: \(error)")
                return nil
            }
        }

        // MARK: Internal

        /// Only what the decision needs, each part cut short: the
        /// question has to stay quick however long the chat is.
        static func question(for request: TopicRequest) -> String {
            let tools = request.tools.prefix(6).map { "- \($0.name): \($0.description.prefix(120))" }
            let exchange = request.exchange.suffix(4).map { message in
                "\(message.role == .user ? "User" : "Assistant"): \(message.textContent.prefix(400))"
            }
            let facts = request.knownFacts.prefix(8).map { "- \($0.prefix(160))" }
            return [
                "The service's tools:\n" + tools.joined(separator: "\n"),
                "Last exchange:\n" + exchange.joined(separator: "\n"),
                "Known facts about the user:\n" + (facts.isEmpty ? "none" : facts.joined(separator: "\n")),
                "New message:\n" + request.message.prefix(600),
            ].joined(separator: "\n\n")
        }

        static func factQuestion(for request: TopicRequest) -> String {
            let facts = request.knownFacts.prefix(8).map { "- \($0.prefix(160))" }
            return "Facts about the user:\n" + facts.joined(separator: "\n")
                + "\n\nMessage:\n" + request.message.prefix(600)
        }

        // MARK: Private

        private static let factInstructions = """
        You get facts about a user and a message they wrote. Is the message a question about the user \
        that one of the facts answers? It may be in any language or misspelled.
        yes: a fact gives the answer.
        no: no fact gives the answer, or it isn't a question about the user.
        """

        private let prompt: Prompt

        /// One answer out of `answers`, from a session of its own.
        private static func pick(
            from answers: [String],
            instructions: String,
            question: String,
            writesFirst: String? = nil
        ) async throws -> String {
            let choice = DynamicGenerationSchema(name: "Answer", anyOf: answers)
            let session = LanguageModelSession(instructions: instructions)
            let options = FoundationModels.GenerationOptions(sampling: .greedy)
            guard let writesFirst else {
                let schema = try GenerationSchema(root: choice, dependencies: [])
                return try await session.respond(to: question, schema: schema, options: options)
                    .content.value(String.self)
            }
            let root = DynamicGenerationSchema(name: "Routing", properties: [
                DynamicGenerationSchema.Property(
                    name: "asksFor",
                    description: writesFirst,
                    schema: DynamicGenerationSchema(type: String.self)
                ),
                DynamicGenerationSchema.Property(name: "answer", schema: choice),
            ])
            let schema = try GenerationSchema(root: root, dependencies: [])
            return try await session.respond(to: question, schema: schema, options: options)
                .content.value(String.self, forProperty: "answer")
        }
    }

#endif
