import Foundation
import LanguageModelCore

/// Conversation identity is independent of writing operations and memory storage.
public enum AgentConversationMode: String, Sendable, Hashable {
    case general, character
}

/// Host-selected partition shared by optional memory adapters. Neither the model
/// nor a tool argument chooses the account, agent, conversation mode or namespace.
public struct AgentMemoryBinding: Sendable, Hashable {
    public let agentID: String
    public let mode: AgentConversationMode
    public let id: String
    package static let ownerKey = "runo.privateKnowledgeOwner"

    public init(agentID: String, mode: AgentConversationMode, userID: String, namespace: String) throws {
        guard [agentID, userID, namespace].allSatisfy({
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.utf8.count <= 512 && !$0.contains("\0")
        }) else { throw AgentError.invalidConfiguration("Memory requires explicit agent, user and namespace identifiers.") }
        self.agentID = agentID
        self.mode = mode
        id = Self.digest([agentID, mode.rawValue, userID, namespace])
    }

    /// Only opaque identifiers enter tool contracts and the recovery journal.
    public func toolMetadata(sourceID: String) -> [String: JSONValue] {
        [
            ToolDefinition.privateKnowledgeScopeKey: .string(Self.digest([id, sourceID])),
            Self.ownerKey: Self.owner(agentID: agentID, mode: mode),
            "sensitiveData": .bool(true),
        ]
    }

    package static func owner(agentID: String, mode: AgentConversationMode) -> JSONValue {
        .string(digest([agentID, mode.rawValue]))
    }

    private static func digest(_ values: [String]) -> String {
        SHA256HexDigest.digest(JSONValue.array(values.map(JSONValue.string)).stableIdentityString())
    }
}
