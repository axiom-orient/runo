import Foundation
import Runo
import RunoDomain
import LanguageModelCore
import LanguageModelRuntime
import RunoSkills

/// Immutable composition recipe. Workspace, registry, kernel and runtime keep their own authority.
/// This value creates no tasks and owns no mutable session or provider state.
struct ManagedAgentAssembler: Sendable {
  let dataStore: AgentDataStore
  let providers: ModelProviderRegistry
  let knowledge: ManagedKnowledge
  private var requiresPrivateKnowledge: Bool { knowledge.isPrivate }
  let workspace: AgentWorkspace
  let approval: AgentApproval
  let observer: (any RuntimeObserver)?
  let configuration: AgentConfiguration
  let capabilities: [any AgentCapability]
  let toolPacks: [any ToolPack]
  let tools: [any ToolExecutor]
  let promptAugmentors: [any PromptAugmentor]
  let skillScriptRunner: any SkillScriptRunner
  let skillIntentService: any SkillIntentService

  /// Only a newly started session may use the current workspace settings.
  func pinnedSnapshot(for session: SessionSnapshot, agentID: String) async throws
    -> (id: String, value: ManagedExecutionSnapshot)
  {
    let metadata = session.metadata
    guard let soul = metadata[AgentManager.soulSnapshotMetadataKey]?.stringValue else {
      throw ManagedAgentError.soulSnapshotChanged
    }
    guard let skills = metadata[AgentManager.skillSnapshotMetadataKey]?.stringValue else {
      throw ManagedAgentError.skillSnapshotChanged
    }
    guard let response = metadata[AgentManager.responseSnapshotMetadataKey]?.stringValue else {
      throw AgentResponseError.snapshotChanged
    }
    guard let id = metadata[AgentManager.executionSnapshotMetadataKey]?.stringValue else {
      throw ManagedAgentError.executionSnapshotUnavailable
    }
    let stored = try await workspace.loadExecutionSnapshot(agentID: agentID, digest: id)
    guard stored.soulDigest == soul else { throw ManagedAgentError.soulSnapshotChanged }
    guard stored.skillDigest == skills else { throw ManagedAgentError.skillSnapshotChanged }
    guard stored.responseDigest == response else { throw AgentResponseError.snapshotChanged }
    return (id, stored)
  }

  /// Read and reconcile only against original contracts. No live tool is constructed.
  func effectRecoveryAccess(for snapshot: SessionSnapshot, agentID: String,
                            includesNewCalls: Bool = false) async throws -> AgentRecoveryAccess {
    if !includesNewCalls, let contracts = try AgentRecoveryAccess.embeddedContracts(in: snapshot) {
      return try recoveryAccess(contracts: contracts)
    }
    let stored = try await pinnedSnapshot(for: snapshot, agentID: agentID)
    return try recoveryAccess(contracts: stored.value.tools)
  }

  func recoveryAccess(contracts: [ToolDefinition] = []) throws -> AgentRecoveryAccess {
    try AgentRecoveryAccess(storage: dataStore.storage, contractOnlyDefinitions: contracts, configuration: configuration)
  }

  func toolCatalog(agentID: String) async throws -> AgentToolCatalog {
    let skillWorkspace = try await workspace.skillWorkspace(agentID: agentID)
    let library = SkillLibrary(workspace: skillWorkspace)
    let skillSnapshot = try await AgentSkillSnapshot.make(library: library)
    let scope = try await makeSkillToolScope(skillSnapshot)
    let catalog = try AgentToolCatalog(
      capabilities: capabilities,
      toolPacks: toolPacks,
      tools: tools,
      contractOnlyDefinitions: SkillToolPack.contractDefinitions(for: scope),
      configuration: configuration
    )
    try knowledge.validateCatalog(catalog.definitions)
    if requiresPrivateKnowledge {
      let owner = try await workspace.definition(id: agentID).knowledgeOwnership
      let mode = try await workspace.responseConfiguration(agentID: agentID).conversationMode
      try knowledge.validate(agentID: agentID, mode: mode, ownership: owner)
    }
    return catalog
  }

  func make(
    agentID: String,
    selection: ModelProviderSelection,
    pinnedTo session: SessionSnapshot? = nil,
    turn: [String: JSONValue] = [:],
    initialSkill: ManagedAgentSkillChoice? = nil
  ) async throws -> ManagedAgentAssembly {
    guard session == nil || initialSkill == nil else {
      throw AgentError.invalidConfiguration("An initial Skill choice requires a new session.")
    }
    let acceptedSkill: (library: SkillLibrary, snapshot: AgentSkillSnapshot)?
    if let initialSkill {
      let library = SkillLibrary(workspace: try await workspace.skillWorkspace(agentID: agentID))
      let snapshot = try await AgentSkillSnapshot.make(
        library: library, requiring: initialSkill.name, expectedDigest: initialSkill.skillDigest)
      acceptedSkill = (library, snapshot)
    } else {
      acceptedSkill = nil
    }
    let pinned: (id: String, value: ManagedExecutionSnapshot)?
    let promptSnapshot: AgentPromptSnapshot
    let response: AgentResponseConfiguration
    if let session {
      let snapshot = try await pinnedSnapshot(for: session, agentID: agentID)
      pinned = snapshot
      response = snapshot.value.response
      promptSnapshot = AgentPromptSnapshot(systemPrompt: snapshot.value.systemPrompt, soulDigest: snapshot.value.soulDigest)
    } else {
      pinned = nil
      (promptSnapshot, response) = try await workspace.conversationProfile(agentID: agentID)
    }
    let responseDigest = try response.snapshotDigest()
    if let pinned, pinned.value.responseDigest != responseDigest { throw AgentResponseError.snapshotChanged }
    if turn[PromptAugmentationRequest.localContextKey] != nil, response.conversationMode != .character {
      throw AgentResponseError.invalidRequest
    }
    if requiresPrivateKnowledge {
      let owner = try await workspace.definition(id: agentID).knowledgeOwnership
      try knowledge.validate(agentID: agentID, mode: response.conversationMode, ownership: owner)
    }
    let responseAugmentors: [any PromptAugmentor] = [
      try AgentResponsePromptAugmentor(configuration: response, agentID: agentID)
    ]
    let library: SkillLibrary
    let skillSnapshot: AgentSkillSnapshot
    if let acceptedSkill {
      (library, skillSnapshot) = (acceptedSkill.library, acceptedSkill.snapshot)
    } else {
      library = SkillLibrary(workspace: try await workspace.skillWorkspace(agentID: agentID))
      if let pinned {
        skillSnapshot = try await AgentSkillSnapshot.restore(library: library, snapshot: pinned.value)
      } else {
        skillSnapshot = try await AgentSkillSnapshot.make(library: library)
      }
    }

    let scope = try await makeSkillToolScope(skillSnapshot)
    let catalog = try AgentToolCatalog(
      capabilities: capabilities, toolPacks: toolPacks, tools: tools,
      contractOnlyDefinitions: SkillToolPack.contractDefinitions(for: scope),
      configuration: configuration
    )
    if let pinned, pinned.value.tools != catalog.definitions { throw ManagedAgentError.toolSnapshotChanged }
    try knowledge.validateCatalog(catalog.definitions)
    let hasSkills = !skillSnapshot.selectedSkills.isEmpty
    let needsToolCalls = requiresPrivateKnowledge || hasSkills || !catalog.definitions.isEmpty
    if needsToolCalls { try await preflightToolProvider(selection, hasSkills: hasSkills) }
    let snapshotID: String
    if let pinned { snapshotID = pinned.id }
    else {
      snapshotID = try await workspace.saveExecutionSnapshot(
        ManagedExecutionSnapshot(prompt: promptSnapshot, response: response, responseDigest: responseDigest,
                                 skillSnapshot: skillSnapshot, tools: catalog.definitions),
        agentID: agentID
      )
    }

    let access = try await providers.acquireRuntime(selection, requiring: requiresPrivateKnowledge ? .onDevice : nil)
    let runtime = access.runtime
    do {
      var resolvedCapabilities = capabilities
      if needsToolCalls && !runtime.capabilities.contains(.toolCalls) { throw missingTools(runtime.providerID, hasSkills: hasSkills) }
      if !skillSnapshot.selectedSkills.isEmpty {
        resolvedCapabilities.append(
          SkillAgentIntegration(
            snapshot: skillSnapshot.executionSnapshot,
            scope: scope,
            secretLibrary: library,
            scriptRunner: skillScriptRunner,
            intentService: skillIntentService
          )
        )
      }

      let agent = try Agent(
        modelRuntime: runtime,
        storage: dataStore.storage,
        instructions: promptSnapshot.systemPrompt,
        capabilities: resolvedCapabilities,
        toolPacks: toolPacks,
        tools: tools,
        promptAugmentors: promptAugmentors,
        turnPromptAugmentors: responseAugmentors,
        approval: approval,
        observer: observer,
        configuration: configuration
      )
      guard await agent.availableTools() == catalog.definitions else {
        throw ManagedAgentError.toolSnapshotChanged
      }
      return ManagedAgentAssembly(
        agent: agent,
        runtimeAccess: access,
        soulDigest: promptSnapshot.soulDigest,
        responseDigest: responseDigest,
        skillSnapshot: skillSnapshot,
        executionSnapshotID: snapshotID
      )
    } catch {
      let assemblyFailure: Result<ManagedAgentAssembly, any Error> = .failure(error)
      let cleanupError: (any Error)?
      do {
        try await access.release()
        cleanupError = nil
      } catch {
        cleanupError = error
      }
      return try OperationCleanupCompletionPolicy.resolve(
        operation: assemblyFailure,
        cleanupError: cleanupError
      )
    }
  }

  private func makeSkillToolScope(_ snapshot: AgentSkillSnapshot) async throws -> ManagedSkillToolScope {
    try await ManagedSkillToolScope.make(
      snapshot: snapshot.executionSnapshot, scriptRunner: skillScriptRunner, intentService: skillIntentService)
  }

  private func missingTools(_ providerID: String, hasSkills: Bool) -> any Error {
    if requiresPrivateKnowledge {
      return AgentError.unavailableProvider("기기에서 도구를 호출할 수 있는 모델이 필요합니다.")
    }
    guard hasSkills else { return AgentError.missingToolCapability }
    return ManagedAgentError.selectedProviderCannotUseSkills(providerID)
  }

  private func preflightToolProvider(_ selection: ModelProviderSelection, hasSkills: Bool) async throws {
    if !requiresPrivateKnowledge {
      guard await providers.providers().contains(where: { $0.id == selection.providerID && $0.kind == .onDevice })
      else { return }
    }

    let catalog = try await providers.models(providerID: selection.providerID, requiring: .onDevice)
    if let modelID = selection.modelID {
      guard let model = catalog.first(where: { $0.id == modelID }) else {
        throw ModelGenerationFailure(.invalidRequest, "Unknown model: \(modelID)")
      }
      guard model.capabilities.contains(.toolCalls) else {
        throw missingTools(selection.providerID, hasSkills: hasSkills)
      }
      return
    }

    if requiresPrivateKnowledge || !catalog.isEmpty, catalog.allSatisfy({ !$0.capabilities.contains(.toolCalls) }) {
      throw missingTools(selection.providerID, hasSkills: hasSkills)
    }
  }

}

struct ManagedAgentAssembly: Sendable {
  let agent: Agent
  let runtimeAccess: ModelRuntimeAccess
  let soulDigest: String
  let responseDigest: String
  let skillSnapshot: AgentSkillSnapshot
  let executionSnapshotID: String
}
