#if canImport(FoundationModels)

    import Foundation
    import FoundationModels
    import Halyard
    import Logging

    private let topicLogger = Logger(label: "com.halyard.topic-router")

    // MARK: - FoundationModelsTopicRouter

    /// Asks Apple's on-device model what kind of message this is before the
    /// request is built: one that needs the service just used, or not.
    ///
    /// The model names the request in a few words, then picks one of a
    /// fixed set of kinds, in a session of its own. The reply can only be a
    /// decision and none of it reaches the chat. It needs no word lists and
    /// reads any language the model does. A decision takes about 1.6
    /// seconds on a Mac; `evals/topic-routing.json` scores it (T6).
    @available(iOS 26.0, macOS 26.0, *)
    public struct FoundationModelsTopicRouter: TopicRouter {
        // MARK: Lifecycle

        public init() { }

        init(style: Style) {
            self.style = style
        }

        // MARK: Public

        public func route(_ request: TopicRequest) async -> TopicDecision? {
            if request.standsAlone {
                return .newTopic
            }
            guard SystemLanguageModel.default.isAvailable else {
                return nil
            }
            do {
                let session = LanguageModelSession(instructions: Self.instructions + self.style.note)
                let response = try await session.respond(
                    to: self.question(for: request),
                    schema: Self.schema(),
                    options: FoundationModels.GenerationOptions(sampling: .greedy)
                )
                let kind = try response.content.value(String.self, forProperty: "answer")
                return Self.kinds.first { $0.name == kind }?.decision
            } catch {
                topicLogger.notice("topic routing failed: \(error)")
                return nil
            }
        }

        // MARK: Internal

        /// What the device comparison varies.
        struct Style {
            var exchangeLimit = 400
            var note = ""
        }

        /// Only what the decision needs, each part cut short: the
        /// question has to stay quick however long the chat is.
        func question(for request: TopicRequest) -> String {
            let tools = request.tools.prefix(6).map { "- \($0.name): \($0.description.prefix(120))" }
            let exchange = request.exchange.suffix(4).map { message in
                "\(message.role == .user ? "User" : "Assistant"): \(message.textContent.prefix(self.style.exchangeLimit))"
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

        private static let kinds: [(name: String, decision: TopicDecision)] = [
            ("personal_fact", .newTopic), ("small_talk", .newTopic), ("general_knowledge", .newTopic),
            ("writing_or_ideas", .newTopic), ("service_data", .continuesTask), ("follow_up", .continuesTask),
        ]

        /// Six kinds rather than "needs the service, yes or no": asked
        /// that way the model filed greetings and poems under the service.
        /// Score any change with `TopicRoutingDeviceTests`.
        private static let instructions = """
        You sort messages in a chat app. The user just used a connected service. Pick the kind of their \
        new message. It may be in any language or misspelled.
        personal_fact: a question about the user that a known fact answers, such as their name, home, job \
        or family.
        small_talk: a greeting, thanks, goodbye, or a remark to the assistant.
        general_knowledge: a question about the world that the service's tools don't look up.
        writing_or_ideas: asks for a text, joke, recipe, plan or ideas unrelated to the service.
        service_data: something the service's tools can look up or change, such as this user's data, or \
        the same lookup for another place, day or item.
        follow_up: only makes sense after the last exchange, such as a short reply, a correction or \
        "and the other one?".

        Examples, after a question to a library service about a borrowed book:
        "when is it due" is follow_up. "the blue one" is follow_up. "did I pay the fine" is service_data. \
        "renew everything" is service_data. "what's my job" is personal_fact. "cheers mate" is small_talk. \
        "how old is the sun" is general_knowledge. "who wrote that song about rain" is general_knowledge. \
        "write a poem about trains" is writing_or_ideas.
        """

        private var style = Style()

        /// Naming the request before picking costs 0.6 s and took wrong
        /// answers from 70 to 16 of 289 with the same instructions.
        private static func schema() throws -> GenerationSchema {
            let root = DynamicGenerationSchema(name: "Routing", properties: [
                DynamicGenerationSchema.Property(
                    name: "asksFor",
                    description: "What the new message asks for, in under eight words",
                    schema: DynamicGenerationSchema(type: String.self)
                ),
                DynamicGenerationSchema.Property(
                    name: "answer",
                    schema: DynamicGenerationSchema(name: "Answer", anyOf: Self.kinds.map(\.name))
                ),
            ])
            return try GenerationSchema(root: root, dependencies: [])
        }
    }

#endif
