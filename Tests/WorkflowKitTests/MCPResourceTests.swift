import Foundation
@testable import WorkflowKit
import XCTest

final class MCPResourceTests: XCTestCase {
    // MARK: Internal

    /// An MCP App has *both* a `ui://` URI and the `profile=mcp-app`
    /// parameter. Treating plain `text/html` as an app would hand a
    /// message channel to a server that only meant to serve a document.
    func testInteractiveUIRequiresBothURISchemeAndProfile() {
        XCTAssertTrue(Self.resource("ui://x", "text/html;profile=mcp-app").isInteractiveUI)
        XCTAssertTrue(Self.resource("ui://x", "text/html; profile=mcp-app").isInteractiveUI)
        XCTAssertFalse(Self.resource("ui://x", "text/html").isInteractiveUI)
        XCTAssertFalse(Self.resource("https://x", "text/html;profile=mcp-app").isInteractiveUI)
        XCTAssertFalse(Self.resource("ui://x", nil).isInteractiveUI)
    }

    func testListResourcesDrainsPagination() async throws {
        let resources = try await Self.client().listResources()
        XCTAssertEqual(resources.map(\.uri), ["ui://echo/card", "file://data.csv"])
        XCTAssertEqual(resources.map(\.isInteractiveUI), [true, false])
    }

    /// A cursor that never ends must not hold the caller forever.
    func testListResourcesStopsAtThePageLimit() async throws {
        let resources = try await Self.client(endlessPages: true).listResources()
        XCTAssertEqual(resources.count, MCPClient.maximumPages)
    }

    func testReadResourceReturnsMarkup() async throws {
        let contents = try await Self.client().readResource(uri: "ui://echo/card")
        XCTAssertEqual(contents.first?.text, "<h1>hi</h1>")
        XCTAssertEqual(contents.first?.isHTML, true)
    }

    func testToolDeclaresItsView() async throws {
        let tools = try await Self.client().listTools()
        XCTAssertEqual(tools.first?.uiResourceURI, "ui://echo/card")
    }

    /// A tool a server keeps for its own view must not reach the model.
    func testToolSaysWhoMayCallIt() async throws {
        let tools = try await Self.client().listTools()
        XCTAssertEqual(tools.map(\.name), ["echo", "refresh"])
        XCTAssertEqual(tools.map(\.isOfferedToModel), [true, false])
        XCTAssertEqual(tools.map(\.isCallableByView), [true, true])
    }

    /// The view reads this, not the text written for the model.
    func testCallKeepsTheStructuredResult() async throws {
        let result = try await Self.client().callToolDetailed(name: "echo", arguments: [:])
        XCTAssertEqual(result.text, "call 1")
        XCTAssertEqual(
            result.structuredContent,
            .object(["count": .integer(1), "tags": .array([.string("a"), .string("b")])])
        )
    }

    // MARK: Private

    private static func resource(_ uri: String, _ mime: String?) -> MCPResourceDescriptor {
        MCPResourceDescriptor(uri: uri, name: "n", mimeType: mime)
    }

    /// The shipping client against the in-process fake server.
    private static func client(endlessPages: Bool = false) throws -> MCPClient {
        let tally = FakeMCPTransport.Tally()
        return try MCPClient(
            serverURL: XCTUnwrap(URL(string: "https://example.test/mcp")),
            credential: nil,
            clientName: "test",
            clientVersion: "1.0",
            pool: nil,
            makeTransport: { _ in FakeMCPTransport(tally: tally, endlessPages: endlessPages) }
        )
    }
}
