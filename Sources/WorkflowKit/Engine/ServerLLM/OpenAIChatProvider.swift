import Foundation
import Halyard
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// MARK: - OpenAIChatProvider

/// An `LLMProvider` for servers that speak OpenAI's `/chat/completions`,
/// with tools: OpenAI itself, and the many local servers that copied it.
///
/// The model only names the tool it wants. The agent runs it on the device,
/// behind the same approvals and limits as any other call, and sends the
/// result with the next request. So whatever a tool returns goes to the
/// server: hosts should let the user choose that.
///
/// A reply arrives whole, not streamed.
public struct OpenAIChatProvider: LLMProvider {
    // MARK: Lifecycle

    /// - Parameters:
    ///   - baseURL: The part before `/chat/completions`.
    ///   - token: Sent as a bearer token. Leave it empty for a server that
    ///     wants none.
    ///   - maxContextTokens: The model's window, if known.
    public init(
        baseURL: URL,
        model: String,
        token: String,
        temperature: Double? = nil,
        maxTokens: Int? = nil,
        maxContextTokens: Int? = nil,
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.token = token
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.session = session
        self.capabilities = ProviderCapabilities(
            modelIdentifier: model,
            supportsStreaming: false,
            supportsToolUse: true,
            supportsParallelToolCalls: false,
            supportsSystemPrompt: true,
            maxContextTokens: maxContextTokens
        )
    }

    /// The request for `messages`. Pure, so a test can read it.
    func body(messages: [Message], tools: [ToolDefinition], options: GenerationOptions) -> JSONValue {
        let names = OpenAIToolNames(tools.map(\.name))
        var body: [String: JSONValue] = [
            "model": .string(self.capabilities.modelIdentifier),
            "messages": .array(OpenAIChatMessages.encode(messages, names: names)),
        ]
        if let temperature = options.temperature ?? self.temperature {
            body["temperature"] = .number(temperature)
        }
        if let tokens = options.maxTokens ?? self.maxTokens {
            body["max_tokens"] = .integer(Int64(tokens))
        }
        if !tools.isEmpty {
            body["tools"] = .array(tools.map { tool in
                let function: JSONValue = [
                    "name": .string(names.wire(tool.name)),
                    "description": .string(tool.description),
                    "parameters": Self.json(tool.inputSchema),
                ]
                return ["type": "function", "function": function]
            })
        }
        return .object(body)
    }

    // MARK: Public

    public let capabilities: ProviderCapabilities

    public func stream(
        messages: [Message],
        tools: [ToolDefinition],
        options: GenerationOptions
    ) -> AsyncThrowingStream<ProviderEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.messageStart(messageId: UUID().uuidString))
                do {
                    for event in try await self.reply(to: messages, tools: tools, options: options) {
                        continuation.yield(event)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Internal

    /// What the server's reply means to the agent.
    static func events(from data: Data, tools: [ToolDefinition]) throws -> [ProviderEvent] {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data), let choice = reply.choices.first else {
            let excerpt = String(data: data, encoding: .utf8)?.prefix(300).description ?? "<binary>"
            throw ServerLLMError.malformedResponse("Missing choices[0].message. Body: \(excerpt)")
        }
        let names = OpenAIToolNames(tools.map(\.name))
        var events: [ProviderEvent] = []
        if let text = choice.message.content ?? choice.message.refusal, !text.isEmpty {
            events.append(.textDelta(text))
        }
        let calls = choice.message.toolCalls ?? []
        for call in calls {
            let name = names.original(call.function.name)
            let schema = tools.first { $0.name == name }?.inputSchema
            // Some local servers leave the id out, and the result needs one.
            let id = call.id.flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString
            events.append(.toolCallStart(ToolCall(
                id: id,
                name: name,
                arguments: Self.arguments(call.function.arguments, schema: schema)
            )))
            events.append(.toolCallEnd(id: id))
        }
        if let usage = reply.usage {
            events.append(.usage(TokenUsage(inputTokens: usage.promptTokens, outputTokens: usage.completionTokens)))
        }
        events.append(.messageStop(calls.isEmpty ? Self.reason(choice) : .toolUse))
        return events
    }

    // MARK: Private

    private struct Reply: Decodable {
        struct Choice: Decodable {
            enum CodingKeys: String, CodingKey {
                case message
                case finishReason = "finish_reason"
            }

            let message: Answer
            let finishReason: String?
        }

        struct Answer: Decodable {
            enum CodingKeys: String, CodingKey {
                case content, refusal
                case toolCalls = "tool_calls"
            }

            let content: String?
            let refusal: String?
            let toolCalls: [Call]?
        }

        struct Call: Decodable {
            struct Function: Decodable {
                let name: String
                let arguments: JSONValue?
            }

            let id: String?
            let function: Function
        }

        struct Usage: Decodable {
            enum CodingKeys: String, CodingKey {
                case promptTokens = "prompt_tokens"
                case completionTokens = "completion_tokens"
            }

            let promptTokens: Int
            let completionTokens: Int
        }

        let choices: [Choice]
        let usage: Usage?
    }

    private let baseURL: URL
    private let token: String
    private let temperature: Double?
    private let maxTokens: Int?
    private let session: URLSession

    /// OpenAI sends arguments as a JSON string; some servers send the object.
    /// Text that can't be read becomes no arguments, and the agent then tells
    /// the model which required ones are missing.
    private static func arguments(_ value: JSONValue?, schema: JSONSchema?) -> JSONValue {
        switch value {
        case let .string(text)?:
            guard case let .success(decoded) = ToolArgumentDecoder.decode(
                text,
                for: schema ?? .object(properties: [:], required: [])
            ) else {
                return .object([:])
            }
            return .object(decoded.arguments)
        case .object?:
            return value ?? .object([:])
        default:
            return .object([:])
        }
    }

    private static func reason(_ choice: Reply.Choice) -> FinishReason {
        if choice.message.content == nil, choice.message.refusal != nil {
            return .refusal
        }
        return switch choice.finishReason {
        case "length": .maxTokens
        case "content_filter": .refusal
        default: .endTurn
        }
    }

    private static func json(_ schema: JSONSchema) -> JSONValue {
        guard let data = try? JSONEncoder().encode(schema),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            return .object(["type": "object"])
        }
        return value
    }

    private func reply(
        to messages: [Message],
        tools: [ToolDefinition],
        options: GenerationOptions
    ) async throws -> [ProviderEvent] {
        let body = try JSONEncoder().encode(self.body(messages: messages, tools: tools, options: options))
        let data = try await ServerLLMHTTP.post(
            url: self.baseURL.appendingPathComponent("chat/completions"),
            body: body,
            headers: self.token.isEmpty ? [:] : ["Authorization": "Bearer \(self.token)"],
            session: self.session
        )
        return try Self.events(from: data, tools: tools)
    }
}

// MARK: - OpenAIToolNames

/// Tool names as OpenAI takes them: letters, digits, `_` and `-`, at most 64.
/// A Connection's tool can be called anything.
struct OpenAIToolNames {
    // MARK: Lifecycle

    init(_ names: [String]) {
        for name in names where self.wires[name] == nil {
            let clean = Self.clean(name)
            var wire = clean
            var suffix = 2
            while self.originals[wire] != nil {
                wire = String(clean.prefix(Self.longest - 4)) + "_\(suffix)"
                suffix += 1
            }
            self.wires[name] = wire
            self.originals[wire] = name
        }
    }

    // MARK: Internal

    func wire(_ name: String) -> String {
        self.wires[name] ?? Self.clean(name)
    }

    func original(_ wire: String) -> String {
        self.originals[wire] ?? wire
    }

    // MARK: Private

    private static let longest = 64

    private var wires: [String: String] = [:]
    private var originals: [String: String] = [:]

    private static func clean(_ name: String) -> String {
        let allowed = name.map { character in
            character.isASCII && (character.isLetter || character.isNumber || "_-".contains(character))
                ? character
                : "_"
        }
        return String(String(allowed).prefix(self.longest))
    }
}

// MARK: - OpenAIChatMessages

/// A conversation as OpenAI's `messages`.
enum OpenAIChatMessages {
    // MARK: Internal

    static func encode(_ messages: [Message], names: OpenAIToolNames) -> [JSONValue] {
        // Only finished turns: the one being answered ends with results the
        // model hasn't replied to yet.
        let current = messages.lastIndex { $0.role == .user } ?? messages.startIndex
        let ordered = AnswerOrder.answersLast(in: Array(messages[..<current])) + messages[current...]
        let called = Set(ordered.flatMap(\.toolCalls).map(\.id))
        let answered = Set(ordered.compactMap(\.toolCallId))
        // The server refuses a call without its result, or the other way
        // round, and trimming a long chat can leave either.
        let paired = called.intersection(answered)
        return ordered.compactMap { self.encode($0, paired: paired, names: names) }
    }

    // MARK: Private

    private static func encode(_ message: Message, paired: Set<String>, names: OpenAIToolNames) -> JSONValue? {
        let text = message.textContent
        switch message.role {
        case .system, .user:
            return text.isEmpty ? nil : .object(["role": .string(message.role.rawValue), "content": .string(text)])
        case .tool:
            guard let id = message.toolCallId, paired.contains(id) else {
                return nil
            }
            return .object(["role": "tool", "tool_call_id": .string(id), "content": .string(text)])
        case .assistant:
            let calls = message.toolCalls.filter { paired.contains($0.id) }
            guard !text.isEmpty || !calls.isEmpty else {
                return nil
            }
            var fields: [String: JSONValue] = ["role": "assistant", "content": text.isEmpty ? .null : .string(text)]
            if !calls.isEmpty {
                fields["tool_calls"] = .array(calls.map { call in
                    let function: JSONValue = [
                        "name": .string(names.wire(call.name)),
                        "arguments": .string(self.text(of: call.arguments)),
                    ]
                    return ["id": .string(call.id), "type": "function", "function": function]
                })
            }
            return .object(fields)
        }
    }

    private static func text(of arguments: JSONValue) -> String {
        (try? arguments.canonicalData()).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}
