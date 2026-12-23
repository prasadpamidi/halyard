import Foundation
import Halyard
import MCP
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

// MARK: - MCPClient

/// MCP (Model Context Protocol) client bound to a single server
/// endpoint. The value is a cheap handle: the connection lives in
/// `MCPSessionPool`, one session per server, credential and client
/// identity, so building a client per call site reuses the live
/// session instead of running a handshake per call (D5). It used to
/// connect for every call on the grounds that this matched "MCP's
/// session-per-call model"; MCP has no such model.
///
/// Backed by the official `modelcontextprotocol/swift-sdk`
/// (`HTTPClientTransport` over Streamable HTTP). We hand-rolled this
/// originally to keep the dep graph tight, but a minimal JSON-only
/// client only worked against servers we configured ourselves: the
/// MCP SDKs (TS, Python, Swift) *default to SSE* responses, so a
/// third-party server we don't control would reply `text/event-stream`
/// and our `JSONSerialization` parse would throw "couldn't be read".
/// The official transport parses both SSE and JSON responses, manages
/// the session, and models every content-block type — that's what
/// "works against arbitrary servers" actually requires.
///
/// We run with `opensStandaloneStream: false`: the transport still parses
/// an SSE *response* to our POST (the case that used to break), but does
/// not open a long-lived GET SSE listener — many servers don't support
/// that, and one-shot tool calls don't need server-initiated push.
///
/// The SDK speaks both protocol eras: it tries the stateless 2026-07-28
/// revision first and falls back to the `initialize` handshake.
public struct MCPClient: Sendable {
    // MARK: Lifecycle

    public init(
        serverURL: URL,
        credential: MCPCredential? = nil,
        clientName: String = "Avyra",
        clientVersion: String = "1.0",
        reusesSession: Bool = true,
        onAuthorizationChallenge: MCPAuthorizationHandler? = nil
    ) {
        self.init(
            serverURL: serverURL,
            credential: credential,
            clientName: clientName,
            clientVersion: clientVersion,
            pool: reusesSession ? .shared : nil,
            onAuthorizationChallenge: onAuthorizationChallenge,
            makeTransport: { Self.makeTransport(endpoint: serverURL, credential: $0) }
        )
    }

    /// For tests: `pool` keeps sessions (`nil` connects per call, as
    /// before D5) and `makeTransport` builds each connection.
    init(
        serverURL: URL,
        credential: MCPCredential?,
        clientName: String,
        clientVersion: String,
        pool: MCPSessionPool?,
        onAuthorizationChallenge: MCPAuthorizationHandler? = nil,
        makeTransport: @escaping @Sendable (MCPCredential?) -> any Transport
    ) {
        self.serverURL = serverURL
        self.credential = credential
        self.clientName = clientName
        self.clientVersion = clientVersion
        self.pool = pool
        self.onAuthorizationChallenge = onAuthorizationChallenge
        self.makeTransport = makeTransport
    }

    // MARK: Public

    /// Close every pooled session. Call when the app goes to the
    /// background: a connection held across a suspension is found dead
    /// on return, and reopening then is cheaper than mid-turn.
    public static func closeAllSessions() async {
        await MCPSessionPool.shared.closeAll()
    }

    /// Invoke `name` with the supplied arguments and return the
    /// concatenated text-content blocks — the canonical textual tool
    /// output, and the back-compatible shape every existing caller
    /// expects. A server-reported error (`isError: true`) re-throws as
    /// `MCPError.serverError` so the engine surfaces tool-side failures
    /// the same way as transport ones.
    ///
    /// Callers that need the embedded UI resource a tool returns after
    /// the call (an HTML card, an image, …) should use
    /// ``callToolDetailed(name:arguments:)`` instead — this method
    /// drops everything that isn't text, by design, to preserve the
    /// old return type.
    public func callTool(
        name: String,
        arguments: [String: JSONValue]
    ) async throws -> String {
        let result = try await self.callToolDetailed(name: name, arguments: arguments)
        if result.isError {
            let detail = result.text.isEmpty ? "<no detail>" : result.text
            throw MCPError.serverError(code: -1, message: detail)
        }
        return result.text
    }

    /// Invoke `name` and return the full result — every content block
    /// (text, image, audio, embedded resource, resource link) plus the
    /// server's `isError` flag. This is the path that surfaces a
    /// `ui://…` HTML resource a tool emits to be rendered post-call:
    /// `result.firstHTMLResource?.text` is the markup.
    ///
    /// Unlike ``callTool(name:arguments:)`` this does *not* throw on
    /// `isError` — the caller inspects `result.isError` and the error
    /// content itself, since an erroring tool may still return a
    /// useful body.
    ///
    /// A call is sent again on a new session only when it cannot have
    /// reached the server (the session had closed or expired, or the
    /// host was unreachable), so a call that changes something never
    /// runs twice.
    public func callToolDetailed(
        name: String,
        arguments: [String: JSONValue]
    ) async throws -> MCPCallResult {
        try await self.withConnectedClient(retry: .ifNotSent) { client in
            let result = try await client.callTool(
                name: name,
                arguments: Self.toValueMap(arguments)
            )
            return MCPCallResult(
                content: result.content.map(Self.mapContent),
                isError: result.isError,
                structuredContent: result.structuredContent.flatMap(Self.jsonValue)
            )
        }
    }

    /// Discover which tools the server exposes. Drains pagination so a
    /// server that returns tools across multiple `nextCursor` pages is
    /// fully enumerated. Returns an empty list when the server
    /// advertises no tools — distinct from a transport failure, which
    /// throws `MCPError`.
    public func listTools() async throws -> [MCPToolDescriptor] {
        try await self.withConnectedClient(retry: .onConnectionFailure) { client in
            var collected: [MCP.Tool] = []
            var cursor: String?
            var pages = 0
            repeat {
                let page = try await client.listTools(cursor: cursor)
                collected.append(contentsOf: page.tools)
                cursor = page.nextCursor
                pages += 1
            } while cursor != nil && pages < Self.maximumPages
            return collected.map(Self.mapTool)
        }
    }

    /// Enumerate the server's resources, draining pagination.
    ///
    /// A tool is something the model *calls*; a resource is content the
    /// host can read or render. MCP Apps arrive here: a `ui://` resource
    /// whose MIME type carries `profile=mcp-app` is an interactive view
    /// rather than data (`MCPResourceDescriptor.isInteractiveUI`).
    public func listResources() async throws -> [MCPResourceDescriptor] {
        try await self.withConnectedClient(retry: .onConnectionFailure) { client in
            var collected: [MCP.Resource] = []
            var cursor: String?
            var pages = 0
            repeat {
                let page = try await client.listResources(cursor: cursor)
                collected.append(contentsOf: page.resources)
                cursor = page.nextCursor
                pages += 1
            } while cursor != nil && pages < Self.maximumPages
            return collected.map {
                MCPResourceDescriptor(
                    uri: $0.uri,
                    name: $0.name,
                    description: $0.description,
                    mimeType: $0.mimeType,
                    size: $0.size
                )
            }
        }
    }

    /// Read one resource by URI. A resource may have several parts, each
    /// text or base64 `blob`.
    public func readResource(uri: String) async throws -> [MCPResourceContent] {
        try await self.withConnectedClient(retry: .onConnectionFailure) { client in
            try await client.readResource(uri: uri).contents.map(Self.mapResource)
        }
    }

    // MARK: Internal

    /// A server whose cursor never ends would otherwise hold the caller
    /// forever. Real servers use one or two pages.
    static let maximumPages = 50

    // MARK: Private

    private let serverURL: URL
    private let credential: MCPCredential?
    private let clientName: String
    private let clientVersion: String
    private let pool: MCPSessionPool?
    private let onAuthorizationChallenge: MCPAuthorizationHandler?
    private let makeTransport: @Sendable (MCPCredential?) -> any Transport

    private static func makeTransport(
        endpoint: URL,
        credential: MCPCredential?
    ) -> any Transport {
        let authorization = Self.authorizationHeader(for: credential)
        return MCP.HTTPClientTransport(
            endpoint: endpoint,
            opensStandaloneStream: false,
            requestModifier: { request in
                if let authorization {
                    request.setValue(authorization, forHTTPHeaderField: "Authorization")
                }
            }
        )
    }

    /// Build the `Authorization` header value for a credential.
    /// `bearer` → `Bearer <token>`; `basic` → RFC 7617
    /// `Basic <base64(user:pass)>`.
    private static func authorizationHeader(for credential: MCPCredential?) -> String? {
        switch credential {
        case .none:
            return nil
        case let .bearer(token):
            return "Bearer \(token)"
        case let .basic(username, password):
            let data = Data("\(username):\(password)".utf8)
            return "Basic \(data.base64EncodedString())"
        }
    }

    // MARK: Conversions

    private static func toValueMap(_ values: [String: JSONValue]) -> [String: MCP.Value] {
        values.mapValues(self.toValue)
    }

    /// `JSONValue` → the SDK's `Value`. `JSONValue.integer` is `Int64`;
    /// `Value.int` is `Int` (64-bit on every Apple platform we ship),
    /// so the cast is lossless in practice.
    private static func toValue(_ value: JSONValue) -> MCP.Value {
        switch value {
        case .null:
            .null
        case let .bool(flag):
            .bool(flag)
        case let .integer(number):
            .int(Int(number))
        case let .number(number):
            .double(number)
        case let .string(text):
            .string(text)
        case let .array(items):
            .array(items.map(Self.toValue))
        case let .object(fields):
            .object(fields.mapValues(Self.toValue))
        }
    }

    /// The SDK's `Value` → `JSONValue`, through JSON because that is what
    /// both of them model.
    private static func jsonValue(_ value: MCP.Value) -> JSONValue? {
        guard let data = try? JSONEncoder().encode(value) else {
            return nil
        }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    /// Map one SDK content block to our `MCPContent`. `@unknown
    /// default` keeps us forward-compatible: a block type added in a
    /// future SDK degrades to `.unknown` instead of failing to compile
    /// or — worse — being silently dropped.
    private static func mapContent(_ content: MCP.ContentBlock) -> MCPContent {
        switch content {
        case let .text(text, _, _):
            .text(text)
        case let .image(data, mimeType, _, _):
            .image(data: data.base64EncodedString(), mimeType: mimeType)
        case let .audio(data, mimeType, _, _):
            .audio(data: data.base64EncodedString(), mimeType: mimeType)
        case let .resource(resource, _, _):
            .resource(Self.mapResource(resource))
        case let .resourceLink(resource):
            .resourceLink(uri: resource.uri, name: resource.name, mimeType: resource.mimeType)
        case let .unknown(type, _):
            .unknown(rawType: type)
        @unknown default:
            .unknown(rawType: "unsupported")
        }
    }

    private static func mapResource(_ resource: MCP.Resource.Content) -> MCPResourceContent {
        switch resource.body {
        case let .text(text):
            MCPResourceContent(uri: resource.uri, mimeType: resource.mimeType, text: text, blob: nil)
        case let .blob(data):
            MCPResourceContent(
                uri: resource.uri,
                mimeType: resource.mimeType,
                text: nil,
                blob: data.base64EncodedString()
            )
        }
    }

    private static func mapTool(_ tool: MCP.Tool) -> MCPToolDescriptor {
        MCPToolDescriptor(
            name: tool.name,
            description: tool.description,
            inputSchemaJSON: self.schemaJSON(tool.inputSchema),
            readOnlyHint: tool.annotations.readOnlyHint,
            destructiveHint: tool.annotations.destructiveHint,
            uiResourceURI: self.uiResourceURI(tool),
            isOfferedToModel: self.isVisible(tool, to: "model"),
            isCallableByView: self.isVisible(tool, to: "app")
        )
    }

    /// `_meta.ui.visibility`. A tool that doesn't say is open to both.
    private static func isVisible(_ tool: MCP.Tool, to audience: String) -> Bool {
        guard let audiences = tool.meta?.fields["ui"]?.objectValue?["visibility"]?.arrayValue else {
            return true
        }
        return audiences.contains { $0.stringValue == audience }
    }

    /// `_meta.ui.resourceUri`, or the flat `ui/resourceUri` key servers
    /// used before the MCP Apps spec settled.
    private static func uiResourceURI(_ tool: MCP.Tool) -> String? {
        let fields = tool.meta?.fields
        let uri = fields?["ui"]?.objectValue?["resourceUri"]?.stringValue
            ?? fields?["ui/resourceUri"]?.stringValue
        return uri.flatMap { $0.hasPrefix("ui://") ? $0 : nil }
    }

    /// Re-serialise the tool's input schema (`Value`) to pretty JSON so
    /// callers can preview it / decode it into their own JSONSchema.
    /// A `.null` schema (server omitted one) maps to `nil`, matching
    /// the descriptor's "no schema" contract.
    private static func schemaJSON(_ schema: MCP.Value) -> String? {
        if case .null = schema {
            return nil
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(schema),
              let string = String(data: data, encoding: .utf8) else {
            return nil
        }
        return string
    }

    /// Normalise any thrown error into our `MCPError` taxonomy so the
    /// Run sheet renders one consistent set of messages regardless of
    /// whether the failure originated in our code or the SDK.
    private static func mapError(_ error: Error) -> Error {
        if let ours = error as? MCPError {
            return ours
        }
        if let sdk = error as? MCP.MCPError {
            switch sdk {
            case let .transportError(status as HTTPStatusError):
                return Self.mapStatus(status)
            case let .transportError(underlying):
                return MCPError.networkFailure(underlying.localizedDescription)
            case .connectionClosed:
                return MCPError.networkFailure("The MCP server closed the connection.")
            case let .serverError(code, message, _):
                return MCPError.serverError(code: code.rawValue, message: message)
            case .parseError:
                return MCPError.malformedResponse(sdk.errorDescription ?? "Parse error")
            default:
                return MCPError.serverError(
                    code: sdk.code.rawValue,
                    message: sdk.errorDescription ?? "MCP protocol error"
                )
            }
        }
        return MCPError.networkFailure(error.localizedDescription)
    }

    private static func mapStatus(_ status: HTTPStatusError) -> MCPError {
        guard status.statusCode == 401 || status.statusCode == 403 else {
            return .httpStatus(code: status.statusCode, bodyExcerpt: status.localizedDescription)
        }
        return .authorizationRequired(self.challenge(from: status))
    }

    private static func challenge(from status: HTTPStatusError) -> MCPAuthorizationChallenge {
        let bearer = HTTPAuthorizationChallenge(
            statusCode: status.statusCode,
            headers: status.headers,
            endpoint: URL(fileURLWithPath: "/")
        ).bearerChallenge
        return MCPAuthorizationChallenge(
            statusCode: status.statusCode,
            error: bearer?.error,
            errorDescription: bearer?.parameters["error_description"],
            scopes: bearer?.scopes,
            resourceMetadataURL: bearer?.resourceMetadataURL
        )
    }

    /// Distinguishes credentials without putting a secret in a key.
    /// A collision costs one needless reconnect.
    private static func fingerprint(_ credential: MCPCredential?) -> Int {
        var hasher = Hasher()
        switch credential {
        case .none:
            hasher.combine(0)
        case let .bearer(token):
            hasher.combine(1)
            hasher.combine(token)
        case let .basic(username, password):
            hasher.combine(2)
            hasher.combine(username)
            hasher.combine(password)
        }
        return hasher.finalize()
    }

    /// Run `body` on a connected client. When the server refuses it with a
    /// 401 or 403 and the host supplies a new credential, run it once
    /// more with that. The server didn't run what it refused, so this is
    /// safe for calls that change something.
    private func withConnectedClient<T: Sendable>(
        retry: MCPSessionPool.Retry,
        _ body: @Sendable (MCP.Client) async throws -> T
    ) async throws -> T {
        do {
            return try await self.run(credential: self.credential, retry: retry, body)
        } catch let MCPError.authorizationRequired(challenge) {
            guard let renewed = await self.onAuthorizationChallenge?(challenge) else {
                throw MCPError.authorizationRequired(challenge)
            }
            return try await self.run(credential: renewed, retry: retry, body)
        }
    }

    /// Run `body` on the pooled session for this server (D5), or without
    /// a pool on a new connection torn down after the call. SDK errors
    /// are normalised into `MCPError` so callers see one taxonomy.
    private func run<T: Sendable>(
        credential: MCPCredential?,
        retry: MCPSessionPool.Retry,
        _ body: @Sendable (MCP.Client) async throws -> T
    ) async throws -> T {
        let makeTransport = self.makeTransport
        guard let pool else {
            return try await self.withOneOffClient(makeTransport(credential), body)
        }
        let key = MCPSessionKey(
            endpoint: self.serverURL,
            credentialFingerprint: Self.fingerprint(credential),
            clientName: self.clientName,
            clientVersion: self.clientVersion
        )
        do {
            return try await pool.withClient(
                key: key,
                retry: retry,
                makeTransport: { makeTransport(credential) },
                body: body
            )
        } catch {
            throw Self.mapError(error)
        }
    }

    private func withOneOffClient<T: Sendable>(
        _ transport: any Transport,
        _ body: @Sendable (MCP.Client) async throws -> T
    ) async throws -> T {
        let client = MCP.Client(name: self.clientName, version: self.clientVersion)
        do {
            _ = try await client.connect(transport: transport)
            let result = try await body(client)
            await client.disconnect()
            return result
        } catch {
            await client.disconnect()
            throw Self.mapError(error)
        }
    }
}
