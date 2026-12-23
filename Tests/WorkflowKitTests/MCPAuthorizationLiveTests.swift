import Foundation
import Testing
@testable import WorkflowKit

private let mockBase = ProcessInfo.processInfo.environment["MCP_MOCK_URL"]

// MARK: - MCPAuthorizationLiveTests

/// Sign-in handling over real HTTP. Disabled unless `MCP_MOCK_URL` names a
/// mock server's base address, which serves:
///
/// - `/open/mcp`: no sign-in, 2025-11-25
/// - `/modern/mcp`: no sign-in, 2026-07-28 only
/// - `/token/mcp`: accepts the bearer token `test-token`
///
/// Each lists `list_orders`, one tool per page. Avyra's
/// `scripts/mock-mcp/server.py` is one such server.
@Suite(.enabled(if: mockBase != nil))
struct MCPAuthorizationLiveTests {
    // MARK: Internal

    @Test(arguments: ["open", "modern"])
    func bothProtocolErasList(server: String) async throws {
        let tools = try await MCPClient(serverURL: Self.url(server), reusesSession: false).listTools()
        #expect(tools.count == 3)
    }

    @Test
    func refusedTokenIsReplacedOnce() async throws {
        let client = MCPClient(
            serverURL: Self.url("token"),
            credential: .bearer("stale"),
            reusesSession: false
        ) { challenge in
            #expect(challenge.statusCode == 401)
            return .bearer("test-token")
        }
        let tools = try await client.listTools()
        #expect(tools.count == 3)
    }

    @Test
    func refusalWithoutAHandlerIsAnAuthorizationError() async throws {
        let client = MCPClient(serverURL: Self.url("token"), credential: .bearer("stale"), reusesSession: false)
        await #expect {
            _ = try await client.listTools()
        } throws: { error in
            if case MCPError.authorizationRequired = error {
                return true
            }
            return false
        }
    }

    /// A workflow step renews through the compiler's renewer.
    @Test
    func workflowStepRenewsItsCredential() async throws {
        let credentialID = UUID()
        let step = MCPToolStep(
            serverURL: Self.url("token").absoluteString,
            credentialID: credentialID,
            toolName: "list_orders",
            outputBinding: "orders"
        )
        let text = try await WorkflowCompiler.executeMCPTool(
            step: step,
            state: WorkflowState(),
            resolver: { _ in .bearer("stale") },
            renewer: { id, _ in id == credentialID ? .bearer("test-token") : nil }
        )
        #expect(!text.isEmpty)
    }

    // MARK: Private

    private static func url(_ server: String) -> URL {
        URL(string: "\(mockBase ?? "")/\(server)/mcp")!
    }
}
