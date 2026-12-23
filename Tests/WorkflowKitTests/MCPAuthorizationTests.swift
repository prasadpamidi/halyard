import Foundation
import MCP
@testable import WorkflowKit
import XCTest

/// What happens when a server answers 401 or 403.
final class MCPAuthorizationTests: XCTestCase {
    // MARK: Internal

    func testRefusalCarriesTheChallenge() async throws {
        let client = Self.client(refusals: [Self.expired], tokens: Tokens())
        do {
            _ = try await client.callTool(name: "echo", arguments: [:])
            XCTFail("a 401 must fail the call")
        } catch let WorkflowKit.MCPError.authorizationRequired(challenge) {
            XCTAssertEqual(challenge.statusCode, 401)
            XCTAssertEqual(challenge.error, "invalid_token")
            XCTAssertEqual(challenge.resourceMetadataURL?.path, "/.well-known/oauth-protected-resource")
            XCTAssertFalse(challenge.needsMoreScope)
        }
    }

    /// The call the server refused is sent once more, with the new token.
    func testNewCredentialRetriesTheCallOnce() async throws {
        let tokens = Tokens()
        let client = Self.client(refusals: [Self.expired], tokens: tokens) { _ in .bearer("new") }
        let text = try await client.callTool(name: "echo", arguments: [:])
        XCTAssertEqual(text, "call 2")
        XCTAssertEqual(tokens.all, ["old", "new"])
    }

    /// Resources go the same way as tools.
    func testNewCredentialRetriesResourceCallsOnce() async throws {
        let listTokens = Tokens()
        let listing = Self.client(refusals: [Self.expired], tokens: listTokens) { _ in .bearer("new") }
        let resources = try await listing.listResources()
        XCTAssertEqual(resources.count, 2)
        XCTAssertEqual(listTokens.all, ["old", "new"])

        let readTokens = Tokens()
        let reading = Self.client(refusals: [Self.expired], tokens: readTokens) { _ in .bearer("new") }
        let contents = try await reading.readResource(uri: "ui://echo/card")
        XCTAssertEqual(contents.first?.text, "<h1>hi</h1>")
        XCTAssertEqual(readTokens.all, ["old", "new"])
    }

    /// A token refused twice isn't tried a third time.
    func testSecondRefusalFails() async throws {
        let tokens = Tokens()
        let client = Self.client(refusals: [Self.expired, Self.expired], tokens: tokens) { _ in .bearer("new") }
        do {
            _ = try await client.callTool(name: "echo", arguments: [:])
            XCTFail("the second refusal must fail the call")
        } catch WorkflowKit.MCPError.authorizationRequired {
            XCTAssertEqual(tokens.all, ["old", "new"])
        }
    }

    func testInsufficientScopeNamesTheScope() async throws {
        let client = Self.client(refusals: [Self.needsScope], tokens: Tokens())
        do {
            _ = try await client.callTool(name: "echo", arguments: [:])
            XCTFail("a 403 must fail the call")
        } catch let WorkflowKit.MCPError.authorizationRequired(challenge) {
            XCTAssertTrue(challenge.needsMoreScope)
            XCTAssertEqual(challenge.scopes, ["files:read", "files:write"])
        }
    }

    /// Avyra tells a sign-in problem from other failures by these words.
    func testMessageSaysAuthenticationRequired() {
        let error = WorkflowKit.MCPError.authorizationRequired(MCPAuthorizationChallenge(statusCode: 401))
        XCTAssertTrue(error.localizedDescription.contains("Authentication required"))
    }

    /// Hosts also log and match the error itself, so its dump has to say it.
    func testDescriptionSaysAuthenticationRequired() {
        let error = WorkflowKit.MCPError.authorizationRequired(MCPAuthorizationChallenge(statusCode: 401))
        XCTAssertTrue(String(describing: error).contains("HTTP 401: authentication required"))
        let scope = MCPAuthorizationChallenge(statusCode: 403, error: "insufficient_scope", scopes: ["b", "a"])
        XCTAssertEqual(String(describing: scope), "HTTP 403: access refused, insufficient_scope, needs a b")
    }

    // MARK: Private

    private final class Tokens: @unchecked Sendable {
        // MARK: Internal

        var all: [String] {
            self.lock.withLock { self.used }
        }

        func add(_ credential: MCPCredential?) {
            guard case let .bearer(token) = credential else {
                return
            }
            self.lock.withLock { self.used.append(token) }
        }

        // MARK: Private

        private let lock = NSLock()
        private var used: [String] = []
    }

    private static let expired = HTTPStatusError(statusCode: 401, headers: [
        "WWW-Authenticate": """
        Bearer error="invalid_token", resource_metadata="https://example.test/.well-known/oauth-protected-resource"
        """,
    ])

    private static let needsScope = HTTPStatusError(statusCode: 403, headers: [
        "Www-Authenticate": #"Bearer error="insufficient_scope", scope="files:read files:write""#,
    ])

    private static func client(
        refusals: [HTTPStatusError],
        tokens: Tokens,
        onChallenge: MCPAuthorizationHandler? = nil
    ) -> MCPClient {
        let tally = FakeMCPTransport.Tally()
        let failures = Dictionary(uniqueKeysWithValues: refusals.enumerated().map { index, status in
            (index + 1, MCP.MCPError.transportError(status) as any Error)
        })
        return MCPClient(
            serverURL: URL(string: "https://example.test/mcp")!,
            credential: .bearer("old"),
            clientName: "test",
            clientVersion: "1.0",
            pool: nil,
            onAuthorizationChallenge: onChallenge,
            makeTransport: { credential in
                tokens.add(credential)
                return FakeMCPTransport(tally: tally, failCalls: failures)
            }
        )
    }
}
