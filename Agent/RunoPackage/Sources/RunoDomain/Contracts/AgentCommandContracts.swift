/// Caller-owned identity for one durable Agent command.
///
/// This is a provider- and runtime-neutral value. The runtime validates it
/// against the authoritative session revision before applying a transition.
public struct AgentCommandIdentity: Codable, Sendable, Equatable {
    public static let providerTransitionMetadataKey = "native-agent.command.providerTransitions"
    public let operationID: String
    public let expectedRevision: Int64

    public init(operationID: String, expectedRevision: Int64) {
        self.operationID = operationID
        self.expectedRevision = expectedRevision
    }
}

/// Durable turn provenance belongs to execution, never to host-supplied fields.
package enum TurnOrigin {
    package static let forkKey = "native-agent.command.fork"
    package static let forkIntentsKey = "native-agent.command.forkIntents"
    package static let inheritedCountKey = "native-agent.command.inheritedMessageCount"
    package static let syntheticRequestKey = "syntheticAutoContinuation"
    package static let initialReadKey = "native-agent.command.initialReadCall"
    package static let hostToolKey = "hostIssuedToolCall"

    package static func hasToolProvenance(in metadata: [String: JSONValue]) -> Bool {
        metadata[initialReadKey] != nil || metadata[hostToolKey] != nil
    }

    package static func removeToolProvenance(from metadata: inout [String: JSONValue]) {
        metadata.removeValue(forKey: initialReadKey)
        metadata.removeValue(forKey: hostToolKey)
    }

    /// Only execution may classify input or tool-call origin.
    package static func validateUserMetadata(_ metadata: [String: JSONValue]) throws {
        guard metadata[syntheticRequestKey] == nil, metadata[forkKey] == nil,
              metadata[forkIntentsKey] == nil, metadata[inheritedCountKey] == nil,
              !hasToolProvenance(in: metadata) else {
            throw AgentError.invalidConfiguration("Turn origin metadata is reserved.")
        }
    }
}

/// Receipt for a command recorded by the durable session store.
///
/// The receipt is a result value, not mutable runtime state. Its revision is
/// the authoritative revision produced by the accepted transition.
public struct AgentCommandReceipt: Codable, Sendable, Equatable {
    public let operationID: String
    public let sessionID: String
    public let revision: Int64

    public init(operationID: String, sessionID: String, revision: Int64) {
        self.operationID = operationID
        self.sessionID = sessionID
        self.revision = revision
    }
}
