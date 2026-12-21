import LanguageModelCore
import Foundation

/// Immutable execution context exposed to tools.
///
/// Tools may inspect their sandbox and session directories, but durable artifact
/// persistence is owned exclusively by the runtime. A tool returns
/// `ArtifactWriteRequest` values through `ToolResult.artifacts`; it cannot write
/// artifact metadata or bypass the session transaction boundary.
public struct ToolExecutionContext: Sendable {
    public let sessionID: String
    public let sessionDirectoryURL: URL
    public let sandboxRootURL: URL

    /// Paired with sessionID, identifies the exact tool call across approval and recovery.
    /// Nil for contexts created directly by the host outside the agent loop.
    public let callID: String?

    public init(
        sessionID: String,
        sessionDirectoryURL: URL,
        sandboxRootURL: URL
    ) {
        self.init(sessionID: sessionID, sessionDirectoryURL: sessionDirectoryURL,
                  sandboxRootURL: sandboxRootURL, callID: nil)
    }

    package func forCall(_ id: String) -> Self {
        Self(sessionID: sessionID, sessionDirectoryURL: sessionDirectoryURL,
             sandboxRootURL: sandboxRootURL, callID: id)
    }

    private init(sessionID: String, sessionDirectoryURL: URL, sandboxRootURL: URL, callID: String?) {
        self.callID = callID
        self.sessionID = sessionID
        self.sessionDirectoryURL = sessionDirectoryURL
        self.sandboxRootURL = sandboxRootURL
    }
}
