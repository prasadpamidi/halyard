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
    ///   - data: What tables the tools returned: rows, dates, columns.
    public init(
        message: String,
        exchange: [Message],
        tools: [ToolDefinition],
        knownFacts: [String] = [],
        data: [String] = []
    ) {
        self.message = message
        self.exchange = exchange
        self.tools = tools
        self.knownFacts = knownFacts
        self.data = data
    }

    // MARK: Public

    public let message: String
    public let exchange: [Message]
    public let tools: [ToolDefinition]
    public let knownFacts: [String]
    /// "months: 6 rows, 2026-07 to 2026-12, with month, orders,
    /// revenue". A reply can be only "Here is the chart", and then nothing
    /// said tells a router that "What was August?" is about it.
    public let data: [String]

    /// The decision when the words alone settle it, so a router needn't
    /// ask a model: thanks, small talk or a question a known fact answers
    /// left the task; a bare "yes" or "no" to the assistant's question
    /// didn't. English only, and `nil` for most messages.
    public var settledByWords: TopicDecision? {
        FollowUpCheck.settled(self.message, task: self.exchange, knownFacts: self.knownFacts)
    }
}

// MARK: - TopicDecision

public enum TopicDecision: String, Sendable, Equatable, Codable {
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
        Self.decide(request)
    }

    // MARK: Internal

    static func decide(_ request: TopicRequest) -> TopicDecision {
        FollowUpCheck.couldFollowUp(request.message, task: request.exchange, knownFacts: request.knownFacts)
            ? .continuesTask
            : .newTopic
    }
}

// MARK: - TopicRoute

/// One turn's routing decision, asked for at most once: the context is
/// assembled again for every step, and a second answer could offer a
/// step tools the one before it didn't have.
final class TopicRoute: @unchecked Sendable {
    // MARK: Internal

    /// `nil` when no router was asked, or it couldn't tell.
    var decision: TopicDecision? {
        self.lock.withLock { self.decided }
    }

    /// The user is waiting, so a router that is slow is left behind.
    ///
    /// Not counted against `TurnLimits.hiddenCallsBeforeAnswer`: the
    /// reply is a word, and the summary that allowance is for would
    /// otherwise lose its place on every turn after a server was used.
    /// A turn that allows no hidden calls at all isn't routed.
    func decide(
        _ request: TopicRequest,
        with router: any TopicRouter,
        timeout: Duration = .seconds(3)
    ) async {
        let isFirst = self.lock.withLock {
            defer { self.asked = true }
            return !self.asked
        }
        guard isFirst, TurnBudget.current?.limits.hiddenCalls != 0,
              !request.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let answer = try? await ToolInvocationPipeline.run({ await router.route(request) }, timeout: timeout)
        self.lock.withLock { self.decided = answer ?? nil }
    }

    // MARK: Private

    private let lock = NSLock()
    private var asked = false
    private var decided: TopicDecision?
}
