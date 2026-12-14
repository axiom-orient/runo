import RunoDomain
import LanguageModelCore

/// Separates durable managed-session identity from per-request response options.
/// Reserved identity keys are rejected, never silently overwritten.
struct ManagedRunMetadata: Sendable {
  let session: [String: JSONValue]
  let request: [String: JSONValue]

  init(
    caller: [String: JSONValue],
    agentID: String,
    soulDigest: String,
    skillDigest: String,
    responseDigest: String,
    executionSnapshotID: String,
    knowledgeScope: JSONValue? = nil
  ) throws {
    var session = try Self.validateCaller(caller)
    var request: [String: JSONValue] = [:]
    for key in [AgentResponseOptions.metadataKey, PromptAugmentationRequest.localContextKey] {
      request[key] = session.removeValue(forKey: key)
    }
    self.request = request
    session[ToolDefinition.privateKnowledgeScopeKey] = knowledgeScope
    session[AgentManager.agentMetadataKey] = .string(agentID)
    session[AgentManager.soulSnapshotMetadataKey] = .string(soulDigest)
    session[AgentManager.skillSnapshotMetadataKey] = .string(skillDigest)
    session[AgentManager.responseSnapshotMetadataKey] = .string(responseDigest)
    session[AgentManager.executionSnapshotMetadataKey] = .string(executionSnapshotID)
    self.session = session
  }

  /// Reject a misaddressed scene before storing user input or acquiring a provider.
  static func validateTurn(_ metadata: [String: JSONValue], agentID: String, sessionID: String?,
                           hasUserInput: Bool = true) throws -> [String: JSONValue] {
    let validated = try validateCaller(metadata)
    if !hasUserInput, validated[AgentResponseOptions.metadataKey] != nil {
      throw AgentResponseError.invalidRequest
    }
    if let scene = try AgentResponseOptions.read(validated).scene {
      guard scene.agentID == agentID, scene.sessionID == sessionID else { throw AgentResponseError.invalidRequest }
    }
    return validated
  }

  /// One validation owner for run/send/queue/edit/fork/wait-resume metadata.
  static func validateCaller(_ metadata: [String: JSONValue]) throws -> [String: JSONValue] {
    try TurnOrigin.validateUserMetadata(metadata)
    guard metadata[ToolDefinition.privateKnowledgeScopeKey] == nil,
      metadata[AgentManager.agentMetadataKey] == nil,
      metadata[AgentManager.soulSnapshotMetadataKey] == nil,
      metadata[AgentManager.skillSnapshotMetadataKey] == nil,
      metadata[AgentManager.responseSnapshotMetadataKey] == nil,
      metadata[AgentManager.executionSnapshotMetadataKey] == nil,
      metadata[AgentCommandIdentity.providerTransitionMetadataKey] == nil
    else {
      throw AgentError.invalidConfiguration("Managed Agent metadata keys are reserved.")
    }
    return metadata
  }

}
