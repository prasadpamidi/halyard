import Foundation

// MARK: - MCPAuthorizationChallenge

/// What a server said when it refused a request for want of
/// authorization: HTTP 401 (sign in, or sign in again) or 403.
///
/// The parts come from the `Bearer` challenge of the `WWW-Authenticate`
/// header (RFC 6750 §3, RFC 9728 §5.1). All are optional: servers often
/// send a bare 401.
public struct MCPAuthorizationChallenge: Sendable, Equatable {
    // MARK: Lifecycle

    public init(
        statusCode: Int,
        error: String? = nil,
        errorDescription: String? = nil,
        scopes: Set<String>? = nil,
        resourceMetadataURL: URL? = nil
    ) {
        self.statusCode = statusCode
        self.error = error
        self.errorDescription = errorDescription
        self.scopes = scopes
        self.resourceMetadataURL = resourceMetadataURL
    }

    // MARK: Public

    /// 401 or 403.
    public let statusCode: Int
    /// `invalid_token`, `insufficient_scope`, …
    public let error: String?
    public let errorDescription: String?
    /// The scopes this request needs. `nil` when the server didn't say.
    public let scopes: Set<String>?
    /// Where the server describes how to sign in.
    public let resourceMetadataURL: URL?

    /// Whether the caller is signed in but needs more permission, so
    /// asking for `scopes` as well may help.
    public var needsMoreScope: Bool {
        self.statusCode == 403 && self.error == "insufficient_scope"
    }
}

// MARK: CustomStringConvertible

extension MCPAuthorizationChallenge: CustomStringConvertible {
    /// For logs. The error description is left out: it is the server's
    /// text and can be anything.
    public var description: String {
        var parts = [self.statusCode == 401 ? "authentication required" : "access refused"]
        if let error {
            parts.append(error)
        }
        if let scopes, !scopes.isEmpty {
            parts.append("needs \(scopes.sorted().joined(separator: " "))")
        }
        return "HTTP \(self.statusCode): \(parts.joined(separator: ", "))"
    }
}

// MARK: - MCPAuthorizationHandler

/// Called when a server refuses a request with a 401 or 403. Return a
/// new credential to have the request sent once more, or `nil` to let
/// it fail with `MCPError.authorizationRequired`.
///
/// Return a credential only if it differs from the refused one: the
/// same token will be refused again.
public typealias MCPAuthorizationHandler = @Sendable (MCPAuthorizationChallenge) async -> MCPCredential?
