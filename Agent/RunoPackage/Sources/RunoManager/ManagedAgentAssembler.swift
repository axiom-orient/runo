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

  /// Receipt inspection and reconciliation use the original contracts, never a replacement
  /// executor. Session ownership was checked by the manager before reaching this boundary.
  func effectRecoveryAccess(for snapshot: SessionSnapshot, agentID: String,
                            includesNewCalls: Bool = false) async throws -> AgentRecoveryAccess {
    if !includesNewCalls, let contracts = try AgentRecoveryAccess.embeddedContracts(in: snapshot) {
      return try AgentRecoveryAccess(storage: dataStore.storage, capabilities: [], toolPacks: [],
                                     tools: [], contractOnlyDefinitions: contracts, configuration: configuration)
    }
    guard let reference = snapshot.metadata[AgentManager.executionSnapshotMetadataKey] else {
      return try recoveryAccess(for: snapshot)
    }
    guard let digest = reference.stringValue else { throw ManagedAgentError.executionSnapshotUnavailable }
    let stored = try await workspace.loadExecutionSnapshot(agentID: agentID, digest: digest)
    guard stored.soulDigest == snapshot.metadata[AgentManager.soulSnapshotMetadataKey]?.stringValue,
          stored.responseDigest == snapshot.metadata[AgentManager.responseSnapshotMetadataKey]?.stringValue,
          stored.skillDigest == snapshot.metadata[AgentManager.skillSnapshotMetadataKey]?.stringValue else {
      throw ManagedAgentError.executionSnapshotUnavailable
    }
    return try AgentRecoveryAccess(
      storage: dataStore.storage, capabilities: [], toolPacks: [], tools: [],
      contractOnlyDefinitions: stored.tools, configuration: configuration
    )
  }

  func recoveryAccess(for snapshot: SessionSnapshot) throws -> AgentRecoveryAccess {
    let skillDigest = snapshot.metadata[AgentManager.skillSnapshotMetadataKey]?.stringValue
    let recoveryDefinitions: [ToolDefinition]
    if let skillDigest, skillDigest != AgentSkillSnapshot.emptyDigest {
      recoveryDefinitions = SkillToolPack.contractDefinitions
    } else {
      recoveryDefinitions = []
    }
    return try AgentRecoveryAccess(
      storage: dataStore.storage,
      capabilities: capabilities,
      toolPacks: toolPacks,
      tools: tools,
      contractOnlyDefinitions: recoveryDefinitions,
      configuration: configuration
    )
  }

  func toolCatalog(agentID: String) async throws -> AgentToolCatalog {
    let skillWorkspace = try await workspace.skillWorkspace(agentID: agentID)
    let library = SkillLibrary(workspace: skillWorkspace)
    let skillSnapshot = try await AgentSkillSnapshot.make(library: library)
    let catalog = try AgentToolCatalog(
      capabilities: capabilities,
      toolPacks: toolPacks,
      tools: tools,
      contractOnlyDefinitions: skillSnapshot.selectedSkills.isEmpty ? [] : SkillToolPack.contractDefinitions,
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
    expectedSoulSnapshot: String? = nil,
    expectedSkillSnapshot: String? = nil,
    expectedResponseSnapshot: String? = nil,
    executionSnapshotID: String? = nil,
    turn: [String: JSONValue] = [:]
  ) async throws -> ManagedAgentAssembly {
    let stored: ManagedExecutionSnapshot?
    if let executionSnapshotID {
      stored = try await workspace.loadExecutionSnapshot(agentID: agentID, digest: executionSnapshotID)
    } else { stored = nil }
    let promptSnapshot: AgentPromptSnapshot
    let response: AgentResponseConfiguration
    if let stored {
      response = stored.response
      promptSnapshot = AgentPromptSnapshot(systemPrompt: stored.systemPrompt, soulDigest: stored.soulDigest)
    } else {
      (promptSnapshot, response) = try await workspace.conversationProfile(agentID: agentID)
    }
    if turn[PromptAugmentationRequest.localContextKey] != nil, response.conversationMode != .character {
      throw AgentResponseError.invalidRequest
    }
    if requiresPrivateKnowledge {
      let owner = try await workspace.definition(id: agentID).knowledgeOwnership
      try knowledge.validate(agentID: agentID, mode: response.conversationMode, ownership: owner)
    }
    if let expectedSoulSnapshot, expectedSoulSnapshot != promptSnapshot.soulDigest {
      throw ManagedAgentError.soulSnapshotChanged
    }
    let responseDigest: String
    let revision: String
    if let pinned = stored?.responseDigest ?? expectedResponseSnapshot {
      if let expectedResponseSnapshot, expectedResponseSnapshot != pinned { throw AgentResponseError.snapshotChanged }
      responseDigest = pinned
      revision = try response.policyRevision(matching: pinned)
    } else {
      responseDigest = try response.snapshotDigest()
      revision = AgentResponsePolicyLibrary.revision
    }
    let responseAugmentors: [any PromptAugmentor] = [
      try AgentResponsePromptAugmentor(configuration: response, agentID: agentID, revision: revision)
    ]
    let skillWorkspace = try await workspace.skillWorkspace(agentID: agentID)
    let library = SkillLibrary(workspace: skillWorkspace)
    let skillSnapshot: AgentSkillSnapshot
    if let stored { skillSnapshot = try await AgentSkillSnapshot.restore(library: library, snapshot: stored) }
    else { skillSnapshot = try await AgentSkillSnapshot.make(library: library) }
    if let expectedSkillSnapshot, expectedSkillSnapshot != skillSnapshot.digest {
      throw ManagedAgentError.skillSnapshotChanged
    }

    let catalog = try AgentToolCatalog(
      capabilities: capabilities, toolPacks: toolPacks, tools: tools,
      contractOnlyDefinitions: skillSnapshot.selectedSkills.isEmpty ? [] : SkillToolPack.contractDefinitions,
      configuration: configuration
    )
    if let stored, stored.tools != catalog.definitions { throw ManagedAgentError.toolSnapshotChanged }
    try knowledge.validateCatalog(catalog.definitions)
    let needsToolCalls = requiresPrivateKnowledge || !skillSnapshot.selectedSkills.isEmpty
    if needsToolCalls { try await preflightToolProvider(selection) }
    let snapshotID: String
    if let executionSnapshotID { snapshotID = executionSnapshotID }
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
      if needsToolCalls && !runtime.capabilities.contains(.toolCalls) { throw missingTools(runtime.providerID) }
      if !skillSnapshot.selectedSkills.isEmpty {
        resolvedCapabilities.append(
          SkillAgentIntegration(
            snapshot: skillSnapshot.executionSnapshot,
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

  private func missingTools(_ providerID: String) -> any Error {
    if requiresPrivateKnowledge {
      return AgentError.unavailableProvider("기기에서 도구를 호출할 수 있는 모델이 필요합니다.")
    }
    return ManagedAgentError.selectedProviderCannotUseSkills(providerID)
  }

  private func preflightToolProvider(_ selection: ModelProviderSelection) async throws {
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
        throw missingTools(selection.providerID)
      }
      return
    }

    if requiresPrivateKnowledge || !catalog.isEmpty, catalog.allSatisfy({ !$0.capabilities.contains(.toolCalls) }) {
      throw missingTools(selection.providerID)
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
