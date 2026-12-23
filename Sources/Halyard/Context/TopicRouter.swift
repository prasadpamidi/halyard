import Foundation

// MARK: - TopicRequest

/// What a router sees when a message arrives after a connected server's
/// tools were used.
public struct TopicRequest: Sendable {
    // MARK: Lifecycle

    /// - Parameters:
    ///   - message: The user's latest message.
    ///   - exchange: What the user and the assistant said in the turns that
    ///     called the tools, oldest first, without the tool results.
    ///   - tools: The tools those turns used and their siblings.
    ///   - knownFacts: What was recalled about the user for this message.
    public init(message: String, exchange: [Message], tools: [ToolDefinition], knownFacts: [String] = []) {
        self.message = message
        self.exchange = exchange
        self.tools = tools
        self.knownFacts = knownFacts
    }

    // MARK: Public

    public let message: String
    public let exchange: [Message]
    public let tools: [ToolDefinition]
    public let knownFacts: [String]
}

// MARK: - TopicDecision

public enum TopicDecision: String, Sendable, Equatable {
    /// The message needs the tools, or what was said while using them.
    case continuesTask
    /// The message stands without them.
    case newTopic
}

// MARK: - TopicRouter

/// Decides whether a message still belongs to the task a server's tools
/// were used for (T6).
///
/// A small model offered a server's tools uses them, and one that can
/// see the server's exchange talks about it, so this is decided before
/// the request is built and not left to the model that answers.
public protocol TopicRouter: Sendable {
    /// `nil` when the router can't tell, or isn't available right now.
    func route(_ request: TopicRequest) async -> TopicDecision?
}

// MARK: - RuleTopicRouter

/// Word rules (`FollowUpCheck`): no model, no wait, English only.
public struct RuleTopicRouter: TopicRouter {
    // MARK: Lifecycle

    public init() { }

    // MARK: Public

    public func route(_ request: TopicRequest) async -> TopicDecision? {
        FollowUpCheck.couldFollowUp(request.message, task: request.exchange, knownFacts: request.knownFacts)
            ? .continuesTask
            : .newTopic
    }
}
