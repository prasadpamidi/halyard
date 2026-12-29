import Foundation
import Halyard
import Testing
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
@testable import WorkflowKit

// MARK: - OpenAIChatProviderTests

/// The model names a tool; the agent on the device decides whether it runs.
@Suite("OpenAI-style chat with tools", .serialized)
struct OpenAIChatProviderTests {
    // MARK: Internal

    @Test("The request carries the tools, the turns and the results in OpenAI's shape")
    func request() throws {
        let body = Self.provider().body(
            messages: [
                .system("Be brief."),
                .user("Water today?"),
                .assistant("", toolCalls: [Self.call("c1")]),
                .tool(callId: "c1", text: "1250 ml"),
            ],
            tools: [Self.water],
            options: GenerationOptions(maxTokens: 200)
        )
        let expected = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"model":"m","temperature":0.2,"max_tokens":200,
        "messages":[{"role":"system","content":"Be brief."},{"role":"user","content":"Water today?"},
        {"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function",
        "function":{"name":"health__water","arguments":"{\\"day\\":\\"today\\"}"}}]},
        {"role":"tool","tool_call_id":"c1","content":"1250 ml"}],
        "tools":[{"type":"function","function":{"name":"health__water","description":"Water drunk on a day",
        "parameters":{"type":"object","properties":{"day":{"type":"string"}},"required":["day"]}}}]}
        """.utf8))
        guard case let .object(got) = body, case let .object(want) = expected else {
            Issue.record("not an object")
            return
        }
        #expect(got["messages"] == want["messages"])
        #expect(got["model"] == want["model"])
        #expect(got["temperature"] == want["temperature"])
        #expect(got["max_tokens"] == want["max_tokens"])
        let tool = Self.path(got["tools"], 0, "function")
        #expect(Self.path(tool, "name") == "health__water")
        #expect(Self.path(tool, "parameters", "required") == ["day"])
        #expect(Self.path(tool, "parameters", "properties", "day", "type") == "string")
    }

    @Test("A call without its result, or a result without its call, is left out")
    func orphans() {
        let messages: [Message] = [
            .tool(callId: "gone", text: "cut off"),
            .assistant("Hi", toolCalls: [Self.call("unanswered")]),
            .user("Hello"),
        ]
        let encoded = OpenAIChatMessages.encode(messages, names: OpenAIToolNames([]))
        #expect(encoded == [["role": "assistant", "content": "Hi"], ["role": "user", "content": "Hello"]])
    }

    /// Apple's model runs its tools itself, so its turns are saved as one
    /// message holding the calls and the answer, then the results.
    @Test("In a chat begun with Apple's model, each answer comes after its results")
    func switchedModel() {
        let encoded = OpenAIChatMessages.encode([
            .user("Water today?"),
            .assistant("1.25 litres.", toolCalls: [Self.call("c1")]),
            .tool(callId: "c1", text: "1250 ml"),
            .user("And yesterday?"),
        ], names: OpenAIToolNames([]))
        #expect(encoded.map { Self.path($0, "role") } == ["user", "assistant", "tool", "assistant", "user"])
        #expect(Self.path(encoded[3], "content") == "1.25 litres.")
    }

    @Test("Names OpenAI refuses are changed on the way out and back on the way in")
    func names() {
        let long = String(repeating: "a", count: 80)
        let names = OpenAIToolNames(["Mail.search", "Mail search", "fine-name_1", long])
        let wires = ["Mail.search", "Mail search", "fine-name_1", long].map(names.wire)
        #expect(Set(wires).count == 4)
        #expect(wires.allSatisfy { $0.wholeMatch(of: /[A-Za-z0-9_-]{1,64}/) != nil })
        #expect(wires[2] == "fine-name_1")
        #expect(wires.map(names.original) == ["Mail.search", "Mail search", "fine-name_1", long])
    }

    @Test("A reply's calls, text and tokens are read", arguments: [
        #""{\"day\":\"today\"}""#, #"{"day":"today"}"#,
    ])
    func reply(arguments: String) throws {
        let events = try OpenAIChatProvider.events(from: Data("""
        {"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","content":null,"tool_calls":[
        {"id":"c1","type":"function","function":{"name":"health__water","arguments":\(arguments)}}]}}],
        "usage":{"prompt_tokens":50,"completion_tokens":7}}
        """.utf8), tools: [Self.water])
        #expect(events == [
            .toolCallStart(Self.call("c1")),
            .toolCallEnd(id: "c1"),
            .usage(TokenUsage(inputTokens: 50, outputTokens: 7)),
            .messageStop(.toolUse),
        ])
    }

    @Test("Why a reply ended", arguments: [
        (#"{"finish_reason":"stop","message":{"content":"Hi"}}"#, FinishReason.endTurn),
        (#"{"finish_reason":"length","message":{"content":"Hi"}}"#, .maxTokens),
        (#"{"finish_reason":"stop","message":{"content":null,"refusal":"I can't."}}"#, .refusal),
    ])
    func endings(choice: String, reason: FinishReason) throws {
        let events = try OpenAIChatProvider.events(from: Data(#"{"choices":[\#(choice)]}"#.utf8), tools: [])
        #expect(events.last == .messageStop(reason))
        #expect(events.count == 2)
    }

    @Test("A body that isn't a reply is an error")
    func malformed() {
        #expect(throws: ServerLLMError.self) {
            try OpenAIChatProvider.events(from: Data(#"{"error":{"message":"no such model"}}"#.utf8), tools: [])
        }
    }

    @Test("The agent runs the tool on the device and sends back what it returned")
    func turn() async throws {
        let ran = Ran()
        let requests = try await Self.answer("Water today?", tool: ran.tool(Self.water), gate: nil, text: "1.25 litres.")
        #expect(ran.arguments == [["day": "today"]])
        #expect(requests.count == 2)
        #expect(Self.path(requests.last?["messages"], 3, "content") == "\"1250 ml\"")
    }

    @Test("A call the user doesn't allow never runs, whichever model asked for it")
    func denied() async throws {
        let ran = Ran()
        let write = ToolDefinition(
            name: Self.water.name, description: "Log water", inputSchema: Self.water.inputSchema, effect: .sideEffecting
        )
        let gate = ToolGate(mode: .auto) { _ in .deny(reason: nil) }
        let requests = try await Self.answer("Log water", tool: ran.tool(write), gate: gate, text: "Not logged.")
        #expect(ran.arguments.isEmpty)
        #expect(requests.count == 2)
    }

    // MARK: Private

    private static let water = ToolDefinition(
        name: "health__water",
        description: "Water drunk on a day",
        inputSchema: .object(properties: ["day": .string()], required: ["day"]),
        effect: .readOnly
    )

    private static func call(_ id: String) -> ToolCall {
        ToolCall(id: id, name: "health__water", arguments: ["day": "today"])
    }

    private static func provider(session: URLSession = .shared) -> OpenAIChatProvider {
        OpenAIChatProvider(
            baseURL: URL(string: "https://llm.example/v1") ?? URL(fileURLWithPath: "/"),
            model: "m",
            token: "t",
            temperature: 0.2,
            session: session
        )
    }

    /// Plays one turn against a stub server that asks for the tool, then
    /// answers `text`. Returns the bodies it was sent.
    private static func answer(
        _ question: String,
        tool: AnyTool,
        gate: ToolGate?,
        text: String
    ) async throws -> [[String: JSONValue]] {
        StubServer.reset(replies: [
            """
            {"choices":[{"finish_reason":"tool_calls","message":{"content":null,"tool_calls":[{"id":"c1",
            "type":"function","function":{"name":"health__water","arguments":"{\\"day\\":\\"today\\"}"}}]}}]}
            """,
            #"{"choices":[{"finish_reason":"stop","message":{"content":"\#(text)"}}]}"#,
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubServer.self]
        let agent = Agent(config: AgentConfig(
            provider: self.provider(session: URLSession(configuration: configuration)),
            tools: [tool],
            systemPrompt: "Be brief.",
            toolGate: gate
        ))
        var reply = ""
        for try await event in agent.stream(.message(.user(question))) {
            if case let .textDelta(delta) = event {
                reply += delta
            }
        }
        #expect(reply == text)
        return StubServer.bodies
    }

    private static func path(_ value: JSONValue?, _ keys: any Sendable...) -> JSONValue? {
        keys.reduce(value) { value, key in
            switch (value, key) {
            case let (.object(fields)?, key as String): fields[key]
            case let (.array(items)?, index as Int) where items.indices.contains(index): items[index]
            default: nil
            }
        }
    }
}

// MARK: - Ran

/// The arguments a tool was run with.
private final class Ran: @unchecked Sendable {
    // MARK: Internal

    var arguments: [JSONValue] {
        self.lock.withLock { self.seen }
    }

    func tool(_ definition: ToolDefinition) -> AnyTool {
        AnyTool(definition: definition) { arguments, _ in
            self.lock.withLock { self.seen.append(arguments) }
            return "1250 ml"
        }
    }

    // MARK: Private

    private let lock = NSLock()
    private var seen: [JSONValue] = []
}

// MARK: - StubServer

/// Answers each request with the next reply, and keeps what it was sent.
private final class StubServer: URLProtocol, @unchecked Sendable {
    // MARK: Internal

    static var bodies: [[String: JSONValue]] {
        self.lock.withLock { self.sent }
    }

    static func reset(replies: [String]) {
        self.lock.withLock {
            self.replies = replies
            self.sent = []
        }
    }

    override static func canInit(with _: URLRequest) -> Bool {
        true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let body = self.request.httpBody ?? self.request.httpBodyStream.map(Self.read) ?? Data()
        let reply = Self.lock.withLock { () -> String in
            Self.sent.append((try? JSONDecoder().decode([String: JSONValue].self, from: body)) ?? [:])
            return Self.replies.isEmpty ? "{}" : Self.replies.removeFirst()
        }
        if let url = self.request.url,
           let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        self.client?.urlProtocol(self, didLoad: Data(reply.utf8))
        self.client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    // MARK: Private

    private static let lock = NSLock()
    private nonisolated(unsafe) static var replies: [String] = []
    private nonisolated(unsafe) static var sent: [[String: JSONValue]] = []

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(contentsOf: buffer[..<count])
        }
        return data
    }
}
