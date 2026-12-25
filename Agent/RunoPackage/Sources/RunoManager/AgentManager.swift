import Foundation
import Runo
import RunoDomain
import LanguageModelCore
import LanguageModelRuntime
import RunoSkills

/// A change to a single profile file, conditional on the value originally displayed.
public enum AgentProfileChange: Sendable {
  case soul(from: String, to: String)
  case user(from: String, to: String)
  case memory(from: String, to: String)
  case response(from: AgentResponseConfiguration, to: AgentResponseConfiguration)
}

/// Host-facing authority for Agent identity, provider selection and one coherent data root.
///
/// The manager does not replace the durable `Agent` kernel. It resolves one explicit provider,
/// assembles Soul + curated memory + a pinned Skill catalog, then delegates execution to `Agent`.
public actor AgentManager {
  public static let agentMetadataKey = "native-agent.agent.id"
  public static let soulSnapshotMetadataKey = "native-agent.agent.soul.sha256"
  public static let responseSnapshotMetadataKey = "native-agent.agent.response.sha256"
  public static let skillSnapshotMetadataKey = "native-agent.agent.skills.sha256"
  public static let executionSnapshotMetadataKey = "native-agent.agent.execution.sha256"

  public let dataStore: AgentDataStore
  public let providers: ModelProviderRegistry
  public nonisolated let requiresPrivateKnowledge: Bool
  /// An attached private reader replaces local curated memory. No provider or source is opened implicitly.
  public nonisolated var defaultKnowledgeOwnership: AgentKnowledgeOwnership {
    requiresPrivateKnowledge ? .externalKnowledgeBase : .localCuratedMemory
  }
  private let workspace: AgentWorkspace
  private let skillChoiceIssuer = UUID()

  private let assembler: ManagedAgentAssembler

  public init(
    dataStore: AgentDataStore,
    providers: ModelProviderRegistry,
    capabilities: [any AgentCapability] = [],
    toolPacks: [any ToolPack] = [],
    tools: [any ToolExecutor] = [],
    promptAugmentors: [any PromptAugmentor] = [],
    skillScriptRunner: (any SkillScriptRunner)? = nil,
    skillIntentService: (any SkillIntentService)? = nil,
    approval: AgentApproval = .denyAll,
    observer: (any RuntimeObserver)? = nil,
    configuration: AgentConfiguration = AgentConfiguration()
  ) {
    self.dataStore = dataStore
    self.providers = providers
    let knowledge = ManagedKnowledge(tools: tools, packs: toolPacks, capabilities: capabilities)
    self.requiresPrivateKnowledge = knowledge.isPrivate
    let workspace = AgentWorkspace(dataStore: dataStore)
    self.workspace = workspace
    self.assembler = ManagedAgentAssembler(
      dataStore: dataStore,
      providers: providers,
      knowledge: knowledge,
      workspace: workspace,
      approval: approval,
      observer: observer,
      configuration: configuration,
      capabilities: capabilities,
      toolPacks: toolPacks,
      tools: tools,
      promptAugmentors: promptAugmentors,
      skillScriptRunner: skillScriptRunner ?? DisabledManagedSkillScriptRunner(),
      skillIntentService: skillIntentService ?? SkillIntentRouterService()
    )
  }

  public func createAgent(
    id: String,
    name: String,
    provider: ModelProviderSelection,
    soul: String = AgentSoul.default,
    user: String = "",
    memory: String = "",
    knowledgeOwnership: AgentKnowledgeOwnership? = nil,
    response: AgentResponseConfiguration = .standard,
    allowsAutomaticProviderSelection: Bool = false
  ) async throws -> AgentDefinition {
    let knowledgeOwnership = knowledgeOwnership ?? defaultKnowledgeOwnership
    try assembler.knowledge.validate(agentID: id, mode: response.conversationMode, ownership: knowledgeOwnership)
    try await validateProvider(provider.providerID)
    return try await workspace.create(
      id: id,
      name: name,
      provider: provider,
      soul: soul,
      user: user,
      memory: memory,
      knowledgeOwnership: knowledgeOwnership,
      response: response,
      allowsAutomaticProviderSelection: allowsAutomaticProviderSelection
    )
  }

  public func agents() async throws -> [AgentDefinition] {
    try await workspace.definitions()
  }

  public func definition(agentID: String) async throws -> AgentDefinition {
    try await workspace.definition(id: agentID)
  }

  public func updateProfile(agentID: String, change: AgentProfileChange) async throws {
    switch change {
    case let .soul(original, value):
      try await workspace.setSoul(agentID: agentID, value, replacing: original)
    case let .user(original, value):
      try await workspace.setUser(agentID: agentID, value, replacing: original)
    case let .memory(original, value):
      try await workspace.setMemory(agentID: agentID, value, replacing: original)
    case let .response(original, value):
      try await validateResponseOwner(agentID: agentID, response: value)
      try await workspace.setResponseConfiguration(agentID: agentID, value, replacing: original)
    }
  }

  public func selectProvider(
    agentID: String,
    _ provider: ModelProviderSelection,
    allowsAutomaticProviderSelection: Bool = false
  ) async throws -> AgentDefinition {
    try await validateProvider(provider.providerID)
    return try await workspace.selectProvider(agentID: agentID, provider: provider, allowsAutomaticProviderSelection: allowsAutomaticProviderSelection)
  }

  public func setSoul(agentID: String, _ value: String) async throws {
    try await workspace.setSoul(agentID: agentID, value)
  }

  public func soul(agentID: String) async throws -> String {
    try await workspace.soul(agentID: agentID)
  }

  public func responseConfiguration(agentID: String) async throws -> AgentResponseConfiguration {
    try await workspace.responseConfiguration(agentID: agentID)
  }

  public func setResponseConfiguration(
    agentID: String, _ value: AgentResponseConfiguration
  ) async throws {
    try await validateResponseOwner(agentID: agentID, response: value)
    try await workspace.setResponseConfiguration(agentID: agentID, value)
  }

  private func validateResponseOwner(agentID: String, response: AgentResponseConfiguration) async throws {
    guard requiresPrivateKnowledge else { return }
    let definition = try await workspace.definition(id: agentID)
    try assembler.knowledge.validate(agentID: agentID, mode: response.conversationMode, ownership: definition.knowledgeOwnership)
  }

  /// No provider is acquired. An existing conversation keeps its original profile.
  public func conversationMode(agentID: String, sessionID: String? = nil) async throws -> AgentConversationMode {
    guard let sessionID else { return try await responseConfiguration(agentID: agentID).conversationMode }
    let snapshot = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    let saved = try await assembler.pinnedSnapshot(for: snapshot, agentID: agentID)
    return saved.value.response.conversationMode
  }

  public func setUser(agentID: String, _ value: String) async throws {
    try await workspace.setUser(agentID: agentID, value)
  }

  public func user(agentID: String) async throws -> String {
    try await workspace.user(agentID: agentID)
  }

  public func setMemory(agentID: String, _ value: String) async throws {
    try await workspace.setMemory(agentID: agentID, value)
  }

  public func memory(agentID: String) async throws -> String {
    try await workspace.memory(agentID: agentID)
  }

  private func validateProvider(_ id: String) async throws {
    guard let provider = await providers.providers().first(where: { $0.id == id }) else {
      throw ModelGenerationFailure(.sourceUnavailable, "Unknown model provider: \(id)")
    }
    if requiresPrivateKnowledge && provider.kind != .onDevice {
      throw ModelGenerationFailure(.policyViolation, "개인 지식을 사용할 때는 기기 내 모델을 선택해 주세요.")
    }
  }

  public func providerCatalog() async -> [ModelProviderDescriptor] {
    let registered = await providers.providers()
    return requiresPrivateKnowledge ? registered.filter { $0.kind == .onDevice } : registered
  }

  public func providerAvailability(providerID: String) async throws -> ModelProviderAvailability {
    let state = try await providers.availability(providerID: providerID, requiring: requiresPrivateKnowledge ? .onDevice : nil)
    guard requiresPrivateKnowledge, state == .available else { return state }
    let models = try await modelCatalog(providerID: providerID)
    return models.isEmpty ? .unavailable("기기에서 도구를 호출할 수 있는 모델이 필요합니다.") : .available
  }

  public func modelCatalog(providerID: String) async throws -> [ModelDescriptor] {
    let models = try await providers.models(providerID: providerID, requiring: requiresPrivateKnowledge ? .onDevice : nil)
    return requiresPrivateKnowledge ? models.filter { $0.capabilities.contains(.toolCalls) } : models
  }

  public func handle(agentID: String) async throws -> ManagedAgent {
    _ = try await workspace.definition(id: agentID)
    return ManagedAgent(id: agentID, manager: self)
  }

  @discardableResult
  public func run(
    agentID: String,
    input: String,
    sessionID: String? = nil,
    title: String? = nil,
    metadata: [String: JSONValue] = [:]
  ) async throws -> AgentRun {
    try await run(agentID: agentID, input: input, expectedProvider: nil, sessionID: sessionID,
                  title: title, metadata: metadata)
  }

  /// Issues a choice for one new text run. Does not modify the selected Skills.
  public func skillForNextRun(agentID: String, named name: String) async throws -> ManagedAgentSkillChoice {
    let library = try await skillLibrary(agentID: agentID)
    let snapshot = try await AgentSkillSnapshot.make(library: library, requiring: name)
    return ManagedAgentSkillChoice(name: name, agentID: agentID, issuer: skillChoiceIssuer,
                                   skillDigest: snapshot.digest)
  }

  /// Uses an exact selected Skill before the first provider request. The standard
  /// read-only load is part of the new turn, not a global selection or a model choice.
  @discardableResult
  public func run(
    agentID: String, input: String, using skill: ManagedAgentSkillChoice,
    expectedProvider: ModelProviderSelection? = nil, sessionID: String? = nil,
    title: String? = nil, metadata: [String: JSONValue] = [:]
  ) async throws -> AgentRun {
    guard skill.agentID == agentID, skill.issuer == skillChoiceIssuer else {
      throw ManagedAgentError.selectedSkillUnavailable
    }
    return try await runText(agentID: agentID, input: input, expectedProvider: expectedProvider,
                             sessionID: sessionID, title: title, metadata: metadata, initialSkill: skill)
  }

  /// Reject a changed destination before acquiring a runtime for a new conversation.
  @discardableResult
  public func run(
    agentID: String,
    input: String,
    expectedProvider: ModelProviderSelection?,
    sessionID: String? = nil,
    title: String? = nil,
    metadata: [String: JSONValue] = [:]
  ) async throws -> AgentRun {
    try await runText(agentID: agentID, input: input, expectedProvider: expectedProvider, sessionID: sessionID,
                      title: title, metadata: metadata, initialSkill: nil)
  }

  private func runText(
    agentID: String, input: String, expectedProvider: ModelProviderSelection?, sessionID: String?,
    title: String?, metadata: [String: JSONValue], initialSkill: ManagedAgentSkillChoice?
  ) async throws -> AgentRun {
    let metadata = try ManagedRunMetadata.validateTurn(metadata, agentID: agentID, sessionID: sessionID)
    let assembly = try await currentAssembly(agentID: agentID, expectedProvider: expectedProvider,
                                             turn: metadata, initialSkill: initialSkill)
    return try await withAssembly(assembly) { assembly in
      let prepared = try ManagedRunMetadata(
        caller: metadata,
        agentID: agentID,
        soulDigest: assembly.soulDigest,
        skillDigest: assembly.skillSnapshot.digest,
        responseDigest: assembly.responseDigest,
        executionSnapshotID: assembly.executionSnapshotID,
        knowledgeScope: assembler.knowledge.scope
      )
      if let initialSkill {
        let read = ToolCall(id: UUID().uuidString, name: "load_skill",
                            arguments: .object(["skill_name": .string(initialSkill.name)]))
        return try await assembly.agent.run(input, sessionID: sessionID, title: title, metadata: prepared.session,
                                            requestMetadata: prepared.request, initialRead: read)
      }
      return try await assembly.agent.run(
        input,
        sessionID: sessionID,
        title: title,
        metadata: prepared.session,
        requestMetadata: prepared.request
      )
    }
  }

  /// Starts a managed session with provider-neutral typed content while preserving the same
  /// Agent identity/provider/Soul/Skill metadata contract as text input.
  @discardableResult
  public func run(
    agentID: String,
    contentParts: [ModelContentPart],
    expectedProvider: ModelProviderSelection? = nil,
    sessionID: String? = nil,
    title: String? = nil,
    metadata: [String: JSONValue] = [:]
  ) async throws -> AgentRun {
    let metadata = try ManagedRunMetadata.validateTurn(metadata, agentID: agentID, sessionID: sessionID)
    let assembly = try await currentAssembly(agentID: agentID, expectedProvider: expectedProvider, turn: metadata)
    return try await withAssembly(assembly) { assembly in
      let prepared = try ManagedRunMetadata(
        caller: metadata,
        agentID: agentID,
        soulDigest: assembly.soulDigest,
        skillDigest: assembly.skillSnapshot.digest,
        responseDigest: assembly.responseDigest,
        executionSnapshotID: assembly.executionSnapshotID,
        knowledgeScope: assembler.knowledge.scope
      )
      return try await assembly.agent.run(
        contentParts: contentParts,
        sessionID: sessionID,
        title: title,
        metadata: prepared.session,
        requestMetadata: prepared.request
      )
    }
  }

  /// Changes a completed durable conversation without discarding messages, tool results or pinned instructions.
  /// This is a metadata transition, never a replay or a cross-provider retry.
  @discardableResult
  public func transitionProvider(agentID: String, sessionID: String,
    to selection: ModelProviderSelection, identity: AgentCommandIdentity) async throws -> AgentCommandReceipt {
    let snapshot = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    if let old = snapshot.metadata[AgentCommandIdentity.providerTransitionMetadataKey]?.objectValue?[identity.operationID]?.objectValue {
      guard old["expectedRevision"] == .integer(identity.expectedRevision),
        old["providerID"] == .string(selection.providerID),
        old["requestedModelID"] == (selection.modelID.map(JSONValue.string) ?? .null),
        case .integer(let revision)? = old["revision"] else {
        throw AgentError.invariantViolation("Provider transition identity was reused with a different intent.")
      }
      return AgentCommandReceipt(operationID: identity.operationID, sessionID: sessionID, revision: revision)
    }
    guard snapshot.revision == identity.expectedRevision, snapshot.permitsProviderTransition,
      snapshot.waitState == nil else {
      throw AgentError.invariantViolation("Provider transition requires the current completed conversation.")
    }
    try AgentRun(snapshot: snapshot).requireProviderTransitionAllowed()
    let recovery = try await assembler.effectRecoveryAccess(for: snapshot, agentID: agentID)
    let inspection = try await recovery.inspectRecovery(snapshot: snapshot)
    if let reason = inspection.readOnlyReason { throw reason }
    guard !inspection.requiresHostReconciliation, inspection.pendingToolEffects.isEmpty else {
      throw AgentError.invariantViolation("Pending effects cannot move to another provider.")
    }
    let target = try await assembler.make(agentID: agentID, selection: selection, pinnedTo: snapshot)
    // Preflight and release before committing. Failed target cleanup cannot publish a new binding.
    let descriptor = try await withAssembly(target) { assembly in
      let runtime = assembly.runtimeAccess.runtime
      let status = await runtime.status()
      let descriptor = runtime.modelDescriptor
      guard status.phase == .idle else {
        throw AgentError.invariantViolation("Target runtime has not settled.")
      }
      let request = ModelRequest(sessionID: sessionID, modelID: descriptor.id, messages: snapshot.messages, tools: [])
      try request.validateGenerationContract()
      try request.validateSupportedCapabilities(runtime.capabilities)
      return descriptor
    }
    return try await target.agent.transitionProvider(sessionID: sessionID, providerID: descriptor.providerID,
      modelID: descriptor.id, requestedModelID: selection.modelID, identity: identity)
  }

  @discardableResult
  public func send(
    agentID: String,
    input: String,
    to sessionID: String,
    metadata: [String: JSONValue] = [:]
  ) async throws -> AgentRun {
    try await send(agentID: agentID, input: input, to: sessionID, expectedRevision: nil, metadata: metadata)
  }

  /// Bind an edited draft to the exact conversation revision displayed by its host.
  @discardableResult
  public func send(
    agentID: String,
    input: String,
    to sessionID: String,
    expectedRevision: Int64?,
    metadata: [String: JSONValue] = [:]
  ) async throws -> AgentRun {
    let metadata = try ManagedRunMetadata.validateTurn(metadata, agentID: agentID, sessionID: sessionID)
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID, expectedRevision: expectedRevision, turn: metadata)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.send(
        input,
        to: sessionID,
        expectedRevision: expectedRevision,
        metadata: metadata
      )
    }
  }

  /// Appends typed content to an existing managed session after validating its pinned execution
  /// identity.
  @discardableResult
  public func send(
    agentID: String,
    contentParts: [ModelContentPart],
    to sessionID: String,
    expectedRevision: Int64? = nil,
    metadata: [String: JSONValue] = [:]
  ) async throws -> AgentRun {
    let metadata = try ManagedRunMetadata.validateTurn(metadata, agentID: agentID, sessionID: sessionID)
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID, expectedRevision: expectedRevision, turn: metadata)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.send(
        contentParts: contentParts,
        to: sessionID,
        expectedRevision: expectedRevision,
        metadata: metadata
      )
    }
  }

  @discardableResult
  public func queue(
    agentID: String,
    input: String,
    to sessionID: String,
    identity: AgentCommandIdentity,
    metadata: [String: JSONValue] = [:]
  ) async throws -> AgentCommandReceipt {
    let metadata = try ManagedRunMetadata.validateTurn(metadata, agentID: agentID, sessionID: sessionID)
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID, turn: metadata)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.queue(
        input,
        to: sessionID,
        identity: identity,
        metadata: metadata
      )
    }
  }

  @discardableResult
  public func edit(
    agentID: String,
    messageID: String,
    replacingWith input: String,
    in sessionID: String,
    identity: AgentCommandIdentity,
    metadata: [String: JSONValue] = [:]
  ) async throws -> AgentCommandReceipt {
    let metadata = try ManagedRunMetadata.validateTurn(metadata, agentID: agentID, sessionID: sessionID)
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID, turn: metadata)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.edit(
        messageID: messageID,
        replacingWith: input,
        in: sessionID,
        identity: identity,
        metadata: metadata
      )
    }
  }

  @discardableResult
  public func retry(
    agentID: String,
    sessionID: String,
    identity: AgentCommandIdentity
  ) async throws -> AgentRun {
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.retry(sessionID: sessionID, identity: identity)
    }
  }

  /// Forks a managed session without losing its Agent ownership or pinned execution identity.
  /// The durable kernel owns fork idempotency; the manager only supplies the reserved managed
  /// metadata that a raw fork intentionally does not infer.
  @discardableResult
  public func fork(
    agentID: String,
    sessionID: String,
    throughMessageIndex: Int,
    newSessionID: String,
    identity: AgentCommandIdentity,
    title: String? = nil,
    metadata: [String: JSONValue] = [:]
  ) async throws -> AgentCommandReceipt {
    let metadata = try ManagedRunMetadata.validateTurn(metadata, agentID: agentID, sessionID: nil, hasUserInput: false)
    // Managed sessions start with one pinned system message.
    guard throughMessageIndex > 0 else {
      throw AgentError.invalidConfiguration("A managed branch must retain its system instructions.")
    }
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID)
    return try await withAssembly(assembly) { assembly in
      var metadata = metadata
      metadata[Self.agentMetadataKey] = .string(agentID)
      metadata[Self.soulSnapshotMetadataKey] = .string(assembly.soulDigest)
      metadata[Self.skillSnapshotMetadataKey] = .string(assembly.skillSnapshot.digest)
      metadata[Self.responseSnapshotMetadataKey] = .string(assembly.responseDigest)
      metadata[Self.executionSnapshotMetadataKey] = .string(assembly.executionSnapshotID)
      metadata[ToolDefinition.privateKnowledgeScopeKey] = assembler.knowledge.scope
      return try await assembly.agent.fork(
        sessionID: sessionID,
        throughMessageIndex: throughMessageIndex,
        newSessionID: newSessionID,
        identity: identity,
        title: title,
        metadata: metadata
      )
    }
  }

  /// Loads a managed session after verifying its Agent ownership. This read path intentionally
  /// remains available when Soul/Skill snapshots drift so a host can inspect why continuation is
  /// blocked; every advancing operation below uses `pinnedAssembly` instead.
  public func session(agentID: String, id sessionID: String) async throws -> SessionSnapshot {
    try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
  }

  public func messages(
    agentID: String,
    sessionID: String,
    offset: Int = 0,
    limit: Int = 100
  ) async throws -> SessionMessagePage {
    let state = try await dataStore.storage.sessionState(id: sessionID)
    try validateSessionOwner(metadata: state.metadata, agentID: agentID)
    return try await dataStore.storage.messages(
      sessionID: sessionID,
      offset: offset,
      limit: limit
    )
  }

  @discardableResult
  public func resume(agentID: String, sessionID: String) async throws -> AgentRun {
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.resume(sessionID: sessionID)
    }
  }

  /// Resume the displayed revision only. Both host callbacks run under the
  /// session's execution claim. confirmTarget accepts the target for execution.
  @discardableResult
  public func resume(
    agentID: String, sessionID: String, expectedRevision: Int64,
    prepareProvider: @Sendable (String) async throws -> Void,
    confirmTarget: @escaping @Sendable () async throws -> Void
  ) async throws -> AgentRun {
    let access = try assembler.recoveryAccess()
    return try await access.resumeReviewed(
      sessionID: sessionID, expectedRevision: expectedRevision, confirmTarget: confirmTarget
    ) { snapshot, advance in
      try await self.resumeReviewed(
        agentID: agentID, snapshot: snapshot, prepareProvider: prepareProvider, advance: advance
      )
    }
  }

  private func resumeReviewed(
    agentID: String, snapshot: SessionSnapshot,
    prepareProvider: @Sendable (String) async throws -> Void,
    advance: @Sendable (Agent) async throws -> SessionSnapshot
  ) async throws -> SessionSnapshot {
    try validateSessionOwner(metadata: snapshot.metadata, agentID: agentID)
    let selection = try pinnedSelection(in: snapshot)
    try Task.checkCancellation()
    try await prepareProvider(selection.providerID)
    try Task.checkCancellation()
    let assembly = try await assembler.make(agentID: agentID, selection: selection, pinnedTo: snapshot)
    return try await withAssembly(assembly) { try await advance($0.agent) }
  }

  public func pendingApproval(
    agentID: String,
    sessionID: String
  ) async throws -> ApprovalRequest? {
    _ = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    return try await assembler.recoveryAccess().pendingApproval(sessionID: sessionID)
  }

  @discardableResult
  public func waitForSignal(
    agentID: String,
    sessionID: String,
    identifier: String,
    details: [String: JSONValue] = [:]
  ) async throws -> AgentRun {
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.waitForSignal(
        sessionID: sessionID,
        identifier: identifier,
        details: details
      )
    }
  }

  @discardableResult
  public func resumeSignalWait(
    agentID: String,
    sessionID: String,
    identifier: String,
    payload: JSONValue = .null,
    userPrompt: String? = nil,
    metadata: [String: JSONValue] = [:]
  ) async throws -> AgentRun {
    let metadata = try ManagedRunMetadata.validateTurn(metadata, agentID: agentID, sessionID: sessionID,
      hasUserInput: userPrompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID, turn: metadata)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.resumeSignalWait(
        sessionID: sessionID,
        identifier: identifier,
        payload: payload,
        userPrompt: userPrompt,
        metadata: metadata
      )
    }
  }

  @discardableResult
  public func waitUntil(
    agentID: String,
    sessionID: String,
    resumeAt: Date,
    identifier: String = UUID().uuidString,
    details: [String: JSONValue] = [:]
  ) async throws -> AgentRun {
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.waitUntil(
        sessionID: sessionID,
        resumeAt: resumeAt,
        identifier: identifier,
        details: details
      )
    }
  }

  @discardableResult
  public func resumeTimeWait(
    agentID: String,
    sessionID: String,
    asOf: Date? = nil,
    userPrompt: String? = nil,
    metadata: [String: JSONValue] = [:]
  ) async throws -> AgentRun {
    let metadata = try ManagedRunMetadata.validateTurn(metadata, agentID: agentID, sessionID: sessionID,
      hasUserInput: userPrompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID, turn: metadata)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.resumeTimeWait(
        sessionID: sessionID,
        asOf: asOf,
        userPrompt: userPrompt,
        metadata: metadata
      )
    }
  }

  @discardableResult
  public func timeoutWait(
    agentID: String,
    sessionID: String,
    identifier: String,
    reason: String = "Pending wait timed out."
  ) async throws -> AgentRun {
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.timeoutWait(
        sessionID: sessionID,
        identifier: identifier,
        reason: reason
      )
    }
  }

  public func pendingModelInvocation(
    agentID: String,
    sessionID: String
  ) async throws -> AgentPendingModelInvocation? {
    _ = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    return try await assembler.recoveryAccess().pendingModelInvocation(sessionID: sessionID)
  }

  /// Reads an interrupted invocation whose recovery wait has not been written.
  /// Pin the displayed revision when a nil result would enable normal continuation.
  /// Read an already-established wait with `pendingModelInvocation` instead.
  public func discoverInterruptedModelInvocation(
    agentID: String, sessionID: String, expectedRevision: Int64? = nil
  ) async throws -> AgentPendingModelInvocation? {
    let snapshot = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    if let expectedRevision, snapshot.revision != expectedRevision {
      throw AgentError.invariantViolation("The conversation changed. Refresh before checking model recovery.")
    }
    return try await assembler.recoveryAccess().discoverInterruptedModelInvocation(
      sessionID: sessionID, expectedRevision: snapshot.revision
    )
  }

  /// Restores the discovered revision's wait without settling or retrying the call.
  /// Resolve the wait separately using `resolveModelInvocation`.
  @discardableResult
  public func prepareModelInvocationRecovery(
    agentID: String, sessionID: String, invocationID: String, expectedRevision: Int64
  ) async throws -> AgentRun {
    let snapshot = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    guard snapshot.revision == expectedRevision else {
      throw AgentError.invariantViolation("The conversation changed. Refresh before preparing model recovery.")
    }
    return try await assembler.recoveryAccess().prepareModelInvocationRecovery(
      sessionID: sessionID, invocationID: invocationID, expectedRevision: expectedRevision
    )
  }

  @discardableResult
  public func resolveModelInvocation(
    agentID: String,
    sessionID: String,
    invocationID: String,
    resolution: AgentModelInvocationResolution
  ) async throws -> AgentRun {
    let snapshot = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    let recovery: AgentRecoveryAccess
    if case .completed(let turn) = resolution, !turn.toolCalls.isEmpty {
      recovery = try await assembler.effectRecoveryAccess(for: snapshot, agentID: agentID, includesNewCalls: true)
    } else {
      recovery = try assembler.recoveryAccess()
    }
    let reconciliation = try await recovery.resolveModelInvocation(
      sessionID: sessionID,
      invocationID: invocationID,
      resolution: resolution
    )
    guard reconciliation.requiresContinuation else { return reconciliation.run }
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.resume(sessionID: sessionID)
    }
  }

  public func inspectRecovery(
    agentID: String,
    sessionID: String
  ) async throws -> AgentRecoveryInspection {
    let snapshot = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    let recovery: AgentRecoveryAccess
    do {
      recovery = try await assembler.effectRecoveryAccess(for: snapshot, agentID: agentID)
    } catch AgentError.ambiguousToolCallHistory {
      // Validate this exact transcript for inspection without binding execution contracts.
      recovery = try assembler.recoveryAccess()
    }
    return try await recovery.inspectRecovery(snapshot: snapshot)
  }

  @discardableResult
  public func resolveToolEffect(
    agentID: String,
    sessionID: String,
    callID: String,
    resolution: AgentToolEffectResolution,
    continueRunning: Bool = true
  ) async throws -> AgentRun {
    let snapshot = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    let recovery = try await assembler.effectRecoveryAccess(for: snapshot, agentID: agentID)
    let reconciled = try await recovery.resolveToolEffect(
      sessionID: sessionID,
      callID: callID,
      resolution: resolution
    )
    guard continueRunning else { return reconciled }
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.resume(sessionID: sessionID)
    }
  }

  @discardableResult
  public func retryPendingExecutionClaimRelease(
    agentID: String,
    sessionID: String
  ) async throws -> Bool {
    _ = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    return try await assembler.recoveryAccess().retryPendingExecutionClaimRelease(sessionID: sessionID)
  }

  @discardableResult
  public func resolveApproval(
    agentID: String,
    sessionID: String,
    requestID: String,
    decision: ApprovalDecision
  ) async throws -> AgentRun {
    try await resolveApproval(agentID: agentID, sessionID: sessionID, requestID: requestID,
                              decision: decision, continueRunning: true)
  }

  @discardableResult
  public func resolveApproval(
    agentID: String,
    sessionID: String,
    requestID: String,
    decision: ApprovalDecision,
    continueRunning: Bool
  ) async throws -> AgentRun {
    if !continueRunning {
      guard !decision.isApproved else {
        throw AgentError.invalidConfiguration("Approved actions must continue through the execution owner.")
      }
      _ = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
      return try await assembler.recoveryAccess().rejectApproval(
        sessionID: sessionID, requestID: requestID, decision: decision)
    }
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.resolveApproval(
        sessionID: sessionID,
        requestID: requestID,
        decision: decision
      )
    }
  }

  public func loadArtifact(
    agentID: String,
    sessionID: String,
    artifactID: String
  ) async throws -> Data {
    _ = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    return try await assembler.recoveryAccess().loadArtifact(sessionID: sessionID, artifactID: artifactID)
  }

  @discardableResult
  public func executeTool(
    agentID: String,
    _ call: ToolCall,
    in sessionID: String
  ) async throws -> AgentRun {
    let assembly = try await pinnedAssembly(agentID: agentID, sessionID: sessionID)
    return try await withAssembly(assembly) { assembly in
      try await assembly.agent.executeTool(call, in: sessionID)
    }
  }

  public func availableTools(agentID: String) async throws -> [ToolDefinition] {
    try await assembler.toolCatalog(agentID: agentID).definitions
  }

  public func discoverTools(
    agentID: String,
    intent: String,
    limit: Int = 8
  ) async throws -> [ToolCapabilitySummary] {
    try await assembler.toolCatalog(agentID: agentID).discover(intent: intent, limit: limit)
  }

  public func toolContract(
    agentID: String,
    named name: String
  ) async throws -> ToolDefinition? {
    try await assembler.toolCatalog(agentID: agentID).contract(named: name)
  }

  public func toolEffect(
    agentID: String,
    sessionID: String,
    callID: String
  ) async throws -> EffectRecord? {
    _ = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    return try await assembler.recoveryAccess().toolEffect(sessionID: sessionID, callID: callID)
  }

  public func skillLibrary(agentID: String) async throws -> SkillLibrary {
    let skillWorkspace = try await workspace.skillWorkspace(agentID: agentID)
    return SkillLibrary(workspace: skillWorkspace)
  }


  /// Per-operation access is always released. Existing connectors transfer an
  /// owned wrapper and retain their shutdown behavior; LocalBackend connectors
  /// lend the host's runtime without transferring shutdown authority. Operation
  /// and cleanup failures remain separate and neither becomes fake success.
  private func withAssembly<Value>(
    _ assembly: ManagedAgentAssembly,
    operation: (ManagedAgentAssembly) async throws -> Value
  ) async throws -> Value {
    let operationResult: Result<Value, any Error>
    do {
      operationResult = .success(try await operation(assembly))
    } catch {
      operationResult = .failure(error)
    }

    let cleanupError: (any Error)?
    do {
      try await assembly.runtimeAccess.release()
      cleanupError = nil
    } catch {
      cleanupError = error
    }

    return try OperationCleanupCompletionPolicy.resolve(
      operation: operationResult,
      cleanupError: cleanupError
    )
  }

  private func currentAssembly(
    agentID: String, expectedProvider: ModelProviderSelection? = nil, turn: [String: JSONValue] = [:],
    initialSkill: ManagedAgentSkillChoice? = nil
  ) async throws -> ManagedAgentAssembly {
    let definition = try await workspace.definition(id: agentID)
    if let expectedProvider, definition.provider != expectedProvider {
      throw AgentError.invariantViolation("The selected model changed. Refresh before sending.")
    }
    return try await assembler.make(agentID: agentID, selection: definition.provider, turn: turn, initialSkill: initialSkill)
  }

  private func ownedSessionSnapshot(
    agentID: String,
    sessionID: String
  ) async throws -> SessionSnapshot {
    let snapshot = try await dataStore.storage.session(id: sessionID)
    try validateSessionOwner(metadata: snapshot.metadata, agentID: agentID)
    return snapshot
  }

  private func validateSessionOwner(metadata: [String: JSONValue], agentID: String) throws {
    guard metadata[Self.agentMetadataKey]?.stringValue == agentID else {
      throw ManagedAgentError.sessionOwnedByDifferentAgent
    }
    guard metadata[ToolDefinition.privateKnowledgeScopeKey] == assembler.knowledge.scope else {
      throw ManagedAgentError.toolSnapshotChanged
    }
  }

  private func pinnedAssembly(
    agentID: String,
    sessionID: String,
    expectedRevision: Int64? = nil,
    turn: [String: JSONValue] = [:]
  ) async throws -> ManagedAgentAssembly {
    let snapshot = try await ownedSessionSnapshot(agentID: agentID, sessionID: sessionID)
    if let expectedRevision, snapshot.revision != expectedRevision {
      throw AgentError.invariantViolation("The conversation changed. Refresh before sending.")
    }
    let selection = try pinnedSelection(in: snapshot)
    return try await assembler.make(agentID: agentID, selection: selection, pinnedTo: snapshot, turn: turn)
  }

  private func pinnedSelection(in snapshot: SessionSnapshot) throws -> ModelProviderSelection {
    try ToolCallIdentityPolicy.requireUnambiguousHistory(snapshot.messages)
    guard let providerID = snapshot.providerID, let modelID = snapshot.modelID else {
      throw ManagedAgentError.sessionMissingProviderIdentity
    }
    return try ModelProviderSelection(providerID: providerID, modelID: modelID)
  }


}

private struct DisabledManagedSkillScriptRunner: SkillScriptRunner {
  func run(
    skill: ManagedSkill,
    scriptURL: URL,
    readAccessURL: URL?,
    inputJSON: String,
    secret: String?,
    context: ToolExecutionContext
  ) async throws -> SkillScriptResponse {
    throw AgentError.unsupportedSurface(
      "Skill script execution is not configured for managed Agent \(context.sessionID)."
    )
  }
}
