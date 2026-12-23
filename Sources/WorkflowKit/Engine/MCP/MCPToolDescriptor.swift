import Foundation
import Halyard

// MARK: - MCPToolDescriptor

/// One tool an MCP server advertised through `tools/list`. The
/// picker UI uses these to populate a chooser so users can pick
/// a tool by name rather than copying it out of vendor docs.
///
/// `inputSchemaJSON` is the server's `inputSchema` payload
/// re-serialised as pretty-printed JSON — kept as a string so
/// callers can preview it verbatim without modeling JSONSchema
/// themselves. `nil` when the server omits a schema.
public struct MCPToolDescriptor: Sendable, Equatable, Identifiable {
    // MARK: Lifecycle

    public init(
        name: String,
        description: String?,
        inputSchemaJSON: String?,
        readOnlyHint: Bool? = nil,
        destructiveHint: Bool? = nil,
        uiResourceURI: String? = nil,
        isOfferedToModel: Bool = true,
        isCallableByView: Bool = true
    ) {
        self.name = name
        self.description = description
        self.inputSchemaJSON = inputSchemaJSON
        self.readOnlyHint = readOnlyHint
        self.destructiveHint = destructiveHint
        self.uiResourceURI = uiResourceURI
        self.isOfferedToModel = isOfferedToModel
        self.isCallableByView = isCallableByView
    }

    // MARK: Public

    public let name: String
    public let description: String?
    public let inputSchemaJSON: String?
    /// The server's `annotations.readOnlyHint`, if it sent one.
    public let readOnlyHint: Bool?
    /// The server's `annotations.destructiveHint`, if it sent one.
    public let destructiveHint: Bool?
    /// The `ui://` view this tool's result is shown in, if the server
    /// declares one (MCP Apps). Fetch it with `MCPClient.readResource`.
    public let uiResourceURI: String?
    /// False for a tool the server keeps for its own view (MCP Apps
    /// `visibility`). A host must leave it out of the model's tools.
    public let isOfferedToModel: Bool
    /// False for a tool the server's own view may not call.
    public let isCallableByView: Bool

    public var id: String {
        self.name
    }

    /// What a call does, for a `ToolGate` (G3), from the server's hints
    /// (`ToolEffect.fromHints`).
    public var effect: ToolEffect {
        ToolEffect.fromHints(readOnly: self.readOnlyHint, destructive: self.destructiveHint)
    }
}
