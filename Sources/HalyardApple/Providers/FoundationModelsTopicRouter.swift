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
                choices: ["service": .continuesTask, "fact": .newTopic, "general": .newTopic]
            )

            /// Asks only whether the message can be answered without it.
            public static let standsAlone = Self(
                instructions: """
                The user just used a connected service in a chat app. Read their new message. Could a \
                person who has never seen the service or the last exchange, but knows the facts about the \
                user, understand and answer the new message fully?
                yes: general knowledge, writing, jokes, greetings, thanks, or a question the facts answer.
                no: it asks for the user's data in the service, asks to change something there, or only \
                makes sense after the last exchange.
                """,
                choices: ["yes": .newTopic, "no": .continuesTask]
            )

            // MARK: Internal

            let instructions: String
            let choices: [String: TopicDecision]
        }

        public func route(_ request: TopicRequest) async -> TopicDecision? {
            guard SystemLanguageModel.default.isAvailable else {
                return nil
            }
            do {
                let answer = DynamicGenerationSchema(name: "Answer", anyOf: self.prompt.choices.keys.sorted())
                let session = LanguageModelSession(instructions: self.prompt.instructions)
                let response = try await session.respond(
                    to: Self.question(for: request),
                    schema: GenerationSchema(root: answer, dependencies: []),
                    options: FoundationModels.GenerationOptions(sampling: .greedy)
                )
                return try self.prompt.choices[response.content.value(String.self)]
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

        // MARK: Private

        private let prompt: Prompt
    }

#endif
