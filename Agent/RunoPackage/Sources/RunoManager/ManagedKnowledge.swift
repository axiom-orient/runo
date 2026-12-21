import LanguageModelCore
import RunoDomain

/// A single private read boundary for a manager. The SDK never chooses an
/// account or silently merges multiple long-term sources.
struct ManagedKnowledge: Sendable {
  private let definitions: [ToolDefinition]
  var isPrivate: Bool { !definitions.isEmpty }
  var scope: JSONValue? { definitions.first?.metadata[ToolDefinition.privateKnowledgeScopeKey] }

  init(tools: [any ToolExecutor], packs: [any ToolPack], capabilities: [any AgentCapability]) {
    let executors = tools + packs.flatMap { $0.executors() } + capabilities.flatMap { $0.executors() }
    definitions = Self.privateReads(executors.map(\.definition))
  }

  private static func privateReads(_ definitions: [ToolDefinition]) -> [ToolDefinition] {
    definitions.filter(\.requiresPrivateKnowledge).sorted { $0.name < $1.name }
  }

  func validateCatalog(_ catalog: [ToolDefinition]) throws {
    guard definitions == Self.privateReads(catalog) else { throw ManagedAgentError.toolSnapshotChanged }
  }

  func validate(agentID: String, mode: AgentConversationMode, ownership: AgentKnowledgeOwnership) throws {
    guard isPrivate else { return }
    guard ownership == .externalKnowledgeBase, let scope, scope.stringValue?.isEmpty == false else {
      throw AgentError.invalidConfiguration("Private reads require one external memory source.")
    }
    let owner = AgentMemoryBinding.owner(agentID: agentID, mode: mode)
    for tool in definitions {
      guard tool.isReadOnly, tool.approvalPolicy == .requireApproval,
            tool.metadata[ToolDefinition.privateKnowledgeScopeKey] == scope,
            tool.metadata[AgentMemoryBinding.ownerKey] == owner else {
        throw AgentError.invalidConfiguration("Bind one approved memory source to this agent and conversation mode.")
      }
    }
  }
}
