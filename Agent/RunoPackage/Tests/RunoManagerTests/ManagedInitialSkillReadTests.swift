import Foundation
import Testing
import Runo
import RunoDomain
import RunoSkills
import RunoManager
import LanguageModelCore
import LanguageModelRuntime
import RunoTestSupport

@Suite
struct ManagedInitialSkillReadTests {
  @Test
  func interruptionAfterCreateRetainsOneExactHostReadBeforeInference() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let canonical = AgentDataStore.directory(root.appendingPathComponent("store"))
    let storage = AgentStorage(runtimePersistence: ManagedCheckpointStore(base: canonical.storage.store),
                               executionClaimStore: canonical.storage.executionClaimStore)
    let interrupted = AgentDataStore(rootURL: canonical.rootURL, storage: storage)
    let observer = InitialSkillObserver()
    let descriptor = ModelDescriptor(id: "model", providerID: "local", displayName: "Local",
                                     capabilities: .allKnown, contextWindowTokens: 100_000)
    let client = ScriptedModelClient(providerID: "local", modelDescriptor: descriptor,
      scriptedTurns: [ModelTurn(content: "frozen-answer"), ModelTurn(content: "ordinary-answer")])
    let providers = try ModelProviderRegistry([ClosureModelProviderConnector(
      descriptor: ModelProviderDescriptor(id: "local", displayName: "Local", kind: .onDevice),
      availability: { .available }, models: { [descriptor] }, acquireRuntime: { _ in
        await observer.recordAcquisition()
        return .owned(try makeTestModelRuntime(client))
      })])
    let first = AgentManager(dataStore: interrupted, providers: providers, observer: observer)
    _ = try await first.createAgent(id: "primary", name: "Agent",
      provider: ModelProviderSelection(providerID: "local", modelID: "model"))
    let library = try await first.skillLibrary(agentID: "primary")

    let marker = "skill-probe-" + UUID().uuidString
    for (name, text, selected) in [("target-card", marker, true), ("decoy-card", "decoy", false)] {
      let package = root.appendingPathComponent(name)
      try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
      try Data("---\nname: \(name)\ndescription: Inspect a local card.\n---\n\(text)\n".utf8)
        .write(to: package.appendingPathComponent("SKILL.md"))
      _ = try await library.importSkill(fromDirectoryURL: package, selected: selected)
    }

    for invalid in ["not-installed", "decoy-card"] {
      await #expect(throws: ManagedAgentError.selectedSkillUnavailable) {
        _ = try await first.skillForNextRun(agentID: "primary", named: invalid)
      }
    }
    let choice = try await first.skillForNextRun(agentID: "primary", named: "target-card")
    let prompt = "이 카드를 확인해 줘."
    await #expect(throws: AgentError.invalidConfiguration(
      "Turn origin metadata is reserved."
    )) {
      _ = try await first.run(agentID: "primary", input: prompt, using: choice, sessionID: "forged",
                              metadata: [TurnOrigin.initialReadKey: .string("external")])
    }
    #expect(await observer.acquisitions == 0)
    #expect(await client.recordedRequests().isEmpty)
    #expect(await observer.durations.isEmpty)
    let checkpoint = ManagedCheckpointStore.interrupted
    await #expect(throws: checkpoint) {
      _ = try await first.run(agentID: "primary", input: prompt, using: choice, sessionID: "pending-read")
    }

    // True persisted checkpoint: the facade's first store returned a fault after canonical SQLite
    // commit. Reopen a fresh store and manager rather than holding the original task alive.
    let reopenedStore = AgentDataStore.directory(canonical.rootURL)
    let reopened = AgentManager(dataStore: reopenedStore, providers: providers, observer: observer)
    let pending = try await reopened.session(agentID: "primary", id: "pending-read")
    let userIndex = try #require(pending.messages.firstIndex(where: { $0.role == .user }))
    #expect(pending.messages[userIndex].content == prompt)
    try #require(userIndex + 1 < pending.messages.count)
    let proposed = pending.messages[userIndex + 1]
    let call = try #require(proposed.toolCalls.first)
    #expect(proposed.metadata[TurnOrigin.hostToolKey] == .bool(true))
    #expect(pending.messages[userIndex].metadata[TurnOrigin.initialReadKey] == .string(call.id))
    #expect(call.name == "load_skill" && call.arguments.objectValue?["skill_name"] == .string("target-card"))
    #expect(!pending.messages.contains(where: { $0.toolCallID == call.id }))
    let journal = try #require(reopenedStore.storage.store as? any SessionEventStore)
    let firstEvents = try await journal.loadEvents(sessionID: "pending-read")
    #expect(firstEvents.map(\.kind) == [.sessionCreated, .assistantTurnAppended, .snapshotSaved])
    try #require(firstEvents.count == 3)
    #expect(firstEvents[1].payload.objectValue?["messageID"] == .string(proposed.id))
    #expect(await client.recordedRequests().isEmpty)
    #expect(await observer.durations.isEmpty)

    let live = try await library.packageDocument(skillName: choice.name, relativePath: "SKILL.md")
    _ = try await library.savePackageDocument(live, content: live.content.replacingOccurrences(of: marker, with: "different-live-body"))
    let beforeStale = await observer.acquisitions
    await #expect(throws: ManagedAgentError.skillSnapshotChanged) {
      _ = try await first.run(agentID: "primary", input: prompt, using: choice, sessionID: "rejected-stale")
    }
    #expect(await observer.acquisitions == beforeStale)
    for missing in ["forged", "rejected-stale"] {
      await #expect(throws: AgentError.sessionNotFound(missing)) {
        _ = try await reopened.session(agentID: "primary", id: missing)
      }
    }

    await #expect(throws: AgentError.invariantViolation("The initial read is still pending. Resume the current turn first.")) {
      _ = try await reopened.send(agentID: "primary", input: "must not replace", to: "pending-read")
    }

    await #expect(throws: AgentError.invariantViolation("The initial read is still pending. Resume the current turn first.")) {
      _ = try await reopened.fork(agentID: "primary", sessionID: "pending-read", throughMessageIndex: userIndex + 1,
                                 newSessionID: "must-not-fork",
                                 identity: AgentCommandIdentity(operationID: "fork-at-pending", expectedRevision: pending.revision))
    }
    await #expect(throws: AgentError.sessionNotFound("must-not-fork")) {
      _ = try await reopened.session(agentID: "primary", id: "must-not-fork")
    }
    #expect(try await reopened.session(agentID: "primary", id: "pending-read") == pending)
    #expect(await client.recordedRequests().isEmpty)
    #expect(await observer.durations.isEmpty)

    let done = try await reopened.resume(agentID: "primary", sessionID: "pending-read")
    #expect(done.status == .completed && done.output == "frozen-answer")
    let firstRequest = try #require(await client.recordedRequests().first)
    let requestUser = try #require(firstRequest.messages.firstIndex(where: { $0.role == .user }))
    let firstExchange = Array(firstRequest.messages.dropFirst(requestUser))
    try #require(firstExchange.count == 3)
    #expect(firstExchange[0].content == prompt && firstExchange[0].metadata[TurnOrigin.initialReadKey] == nil)
    #expect(firstRequest.metadata[TurnOrigin.initialReadKey] == nil && firstRequest.metadata[TurnOrigin.hostToolKey] == nil)
    #expect(firstExchange[1].toolCalls == [call] && firstExchange[1].metadata[TurnOrigin.hostToolKey] == nil)
    #expect(firstExchange[2].role == .tool && firstExchange[2].toolCallID == call.id &&
      firstExchange[2].toolName == call.name && firstExchange[2].metadata["isError"] == .bool(false))
    #expect(firstExchange[2].content.contains(marker) && !firstExchange[2].content.contains("different-live-body"))
    let saved = try await journal.loadEvents(sessionID: "pending-read")
    #expect(saved.filter { $0.kind == .toolResultAppended }.compactMap { $0.payload.objectValue?["toolCallID"] } == [.string(call.id)])
    #expect(try await reopened.pendingApproval(agentID: "primary", sessionID: "pending-read") == nil)

    // The same durable source differs only in the selected prefix. A saved
    // successful read alone is not permission to infer again without it.
    let readIndex = try #require(done.messages.firstIndex(where: { $0.toolCallID == call.id }))
    await #expect(throws: AgentError.invariantViolation("This fork must include the settled first reply or a later user turn.")) {
      _ = try await reopened.fork(agentID: "primary", sessionID: "pending-read", throughMessageIndex: readIndex + 1,
                                 newSessionID: "read-without-reply",
                                 identity: AgentCommandIdentity(operationID: "fork-at-read", expectedRevision: done.snapshot.revision))
    }
    await #expect(throws: AgentError.sessionNotFound("read-without-reply")) {
      _ = try await reopened.session(agentID: "primary", id: "read-without-reply")
    }
    #expect(try await reopened.session(agentID: "primary", id: "pending-read") == done.snapshot)
    let historical = try await reopened.fork(
      agentID: "primary", sessionID: "pending-read", throughMessageIndex: done.messages.count, newSessionID: "with-reply",
      identity: AgentCommandIdentity(operationID: "fork-at-reply", expectedRevision: done.snapshot.revision))
    let copied = try await reopened.session(agentID: "primary", id: historical.sessionID)
    #expect(copied.messages.last?.content == "frozen-answer")
    #expect(!copied.messages.contains { $0.role == .tool || TurnOrigin.hasToolProvenance(in: $0.metadata) })

    await #expect(throws: AgentError.invariantViolation(
      "Session pending-read cannot advance from completed; explicit continuation or retry is required."
    )) {
      _ = try await reopened.resume(agentID: "primary", sessionID: "pending-read")
    }
    #expect(await client.recordedRequests().count == 1)
    let ordinary = try await reopened.run(agentID: "primary", input: prompt, sessionID: "ordinary")
    #expect(ordinary.status == .completed && ordinary.output == "ordinary-answer")
    let requests = await client.recordedRequests()
    try #require(requests.count == 2)
    #expect(requests[1].messages.filter { $0.role == .user }.map(\.content) == [prompt])
    #expect(!requests[1].messages.contains { $0.role == .tool || !$0.toolCalls.isEmpty })
    let durations = await observer.durations
    #expect(durations.map(\.callID) == [call.id] && durations.allSatisfy(\.succeeded))

    // The ordinary runtime can save a truncated reply as completed with
    // continuation disabled. This must not turn a prefix into settled history.
    await client.enqueue(ModelTurn(content: "partial", metadata: ["finishReason": .string("length")]))
    let currentChoice = try await reopened.skillForNextRun(agentID: "primary", named: choice.name)
    let partial = try await reopened.run(agentID: "primary", input: prompt, using: currentChoice, sessionID: "truncated")
    #expect(partial.status == .completed && partial.output == "partial")
    #expect(partial.messages.last?.stopReason == nil)
    #expect(partial.messages.last?.metadata["finishReason"] == .string("length"))
    await #expect(throws: AgentError.invariantViolation("This fork must include the settled first reply or a later user turn.")) {
      _ = try await reopened.fork(
        agentID: "primary", sessionID: partial.sessionID, throughMessageIndex: partial.messages.count,
        newSessionID: "must-not-copy-truncated",
        identity: AgentCommandIdentity(operationID: "fork-at-truncation", expectedRevision: partial.snapshot.revision))
    }
    await #expect(throws: AgentError.sessionNotFound("must-not-copy-truncated")) {
      _ = try await reopened.session(agentID: "primary", id: "must-not-copy-truncated")
    }
    #expect(try await reopened.session(agentID: "primary", id: partial.sessionID) == partial.snapshot)
    #expect(await client.recordedRequests().count == 3)
  }
}

@Test
func publicManagedRecoveryDiscoversAndPreparesExactInterruptedModelInvocation() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let sessionID = "managed-model-prewait"
  let input = "Recovery fixture"
  let canonical = AgentDataStore.directory(root)
  let checkpoint = ManagedCheckpointStore(
    base: canonical.storage.store, checkpoint: .beforeModelCompletion(sessionID: sessionID))
  let interrupted = AgentDataStore(rootURL: root, storage: AgentStorage(
    runtimePersistence: checkpoint, executionClaimStore: canonical.storage.executionClaimStore))
  let descriptor = ModelDescriptor(id: "model", providerID: "fixture", displayName: "Fixture",
                                   capabilities: .allKnown, contextWindowTokens: 100_000)
  let client = ScriptedModelClient(providerID: descriptor.providerID, modelDescriptor: descriptor,
                                   scriptedTurns: [ModelTurn(content: "Uncommitted fixture response")])
  let observer = InitialSkillObserver()
  let first = AgentManager(dataStore: interrupted, providers: try ModelProviderRegistry([
    ClosureModelProviderConnector(
      descriptor: ModelProviderDescriptor(id: descriptor.providerID, displayName: "Fixture", kind: .onDevice),
      availability: { .available }, models: { [descriptor] }, acquireRuntime: { _ in
        await observer.recordAcquisition()
        return .owned(try makeTestModelRuntime(client))
      })
  ]))
  let selection = try ModelProviderSelection(providerID: descriptor.providerID, modelID: descriptor.id)
  for owner in ["primary", "other"] {
    _ = try await first.createAgent(id: owner, name: owner, provider: selection)
  }
  let original = try await first.handle(agentID: "primary")
  await #expect(throws: ManagedCheckpointStore.modelCompletionInterrupted) {
    _ = try await original.run(input, sessionID: sessionID)
  }
  #expect(await client.recordedRequests().count == 1)
  #expect(await observer.acquisitions == 1)

  // Reopen the real store without the fault injector or any model provider.
  let reopenedData = AgentDataStore.directory(root)
  let reopened = AgentManager(dataStore: reopenedData, providers: try ModelProviderRegistry())
  let owner = try await reopened.handle(agentID: "primary")
  let other = try await reopened.handle(agentID: "other")
  let store = reopenedData.storage.store
  let journal = try #require(store as? any SessionEventStore)
  let before = try #require(try await store.loadSnapshot(sessionID: sessionID))
  let eventsBefore = try await journal.loadEvents(sessionID: sessionID)
  let admission = try #require(try await store.loadSessionRuntimeAdmission(sessionID: sessionID))
  guard case .unsettled(let key) = admission.modelInvocationAdmission else {
    Issue.record("The real store did not retain one started invocation.")
    return
  }
  let started = try #require(try await store.loadEffect(sessionID: sessionID, scope: .modelInvocation, key: key))
  #expect(before.status == .running && before.waitState == nil && started.status == .started)
  #expect(try await owner.pendingModelInvocation(sessionID: sessionID) == nil)
  await #expect(throws: ManagedAgentError.sessionOwnedByDifferentAgent) {
    _ = try await other.discoverInterruptedModelInvocation(sessionID: sessionID)
  }
  await #expect(throws: ManagedAgentError.sessionOwnedByDifferentAgent) {
    _ = try await other.prepareModelInvocationRecovery(
      sessionID: sessionID, invocationID: key, expectedRevision: before.revision)
  }
  let discovered = try #require(try await owner.discoverInterruptedModelInvocation(sessionID: sessionID))
  #expect(discovered.id == key && discovered.sessionID == sessionID)
  #expect(discovered.providerID == descriptor.providerID && discovered.snapshotRevision == before.revision)
  #expect(discovered.request.messages.filter { $0.role == .user }.map(\.content) == [input])
  #expect(try await store.loadSnapshot(sessionID: sessionID) == before)
  #expect(try await journal.loadEvents(sessionID: sessionID) == eventsBefore)
  #expect(try await store.loadEffect(sessionID: sessionID, scope: .modelInvocation, key: key) == started)

  let stale = AgentError.invariantViolation("The conversation changed. Refresh before preparing model recovery.")
  await #expect(throws: stale) {
    _ = try await owner.prepareModelInvocationRecovery(
      sessionID: sessionID, invocationID: key, expectedRevision: before.revision + 1)
  }
  await #expect(throws: AgentError.invariantViolation(
    "Model recovery preparation does not match a discovered invocation."
  )) {
    _ = try await owner.prepareModelInvocationRecovery(
      sessionID: sessionID, invocationID: key + "-wrong", expectedRevision: before.revision)
  }
  #expect(try await store.loadSnapshot(sessionID: sessionID) == before)
  #expect(try await journal.loadEvents(sessionID: sessionID) == eventsBefore)
  #expect(try await store.loadEffect(sessionID: sessionID, scope: .modelInvocation, key: key) == started)

  let prepared = try await owner.prepareModelInvocationRecovery(
    sessionID: sessionID, invocationID: discovered.id, expectedRevision: discovered.snapshotRevision)
  #expect(prepared.snapshot.revision == before.revision + 1)
  #expect(prepared.status == .waiting && prepared.snapshot.waitState?.kind == .modelInvocation)
  #expect(prepared.snapshot.waitState?.identifier == key && prepared.messages == before.messages)
  #expect(try await owner.pendingModelInvocation(sessionID: sessionID) == discovered)
  #expect(try await reopened.discoverInterruptedModelInvocation(
    agentID: "primary", sessionID: sessionID, expectedRevision: prepared.snapshot.revision) == nil)
  await #expect(throws: AgentError.invariantViolation(
    "The conversation changed. Refresh before checking model recovery."
  )) {
    // A newer wait returning nil is not evidence that the displayed revision can resume.
    _ = try await reopened.discoverInterruptedModelInvocation(
      agentID: "primary", sessionID: sessionID, expectedRevision: before.revision)
  }
  await #expect(throws: stale) {
    _ = try await owner.prepareModelInvocationRecovery(
      sessionID: sessionID, invocationID: key, expectedRevision: before.revision)
  }
  let waiting = try #require(try await store.loadSnapshot(sessionID: sessionID))
  #expect(waiting.revision == prepared.snapshot.revision && waiting.waitState?.identifier == key)
  #expect(try await journal.loadEvents(sessionID: sessionID).filter { $0.kind == .waitEntered }.count == 1)
  #expect(try await store.loadEffect(sessionID: sessionID, scope: .modelInvocation, key: key) == started)

  let reason = "Synthetic failure confirmed by host"
  let resolved = try await owner.resolveModelInvocation(
    sessionID: sessionID, invocationID: key, resolution: .failed(reason))
  let terminal = try #require(try await store.loadSnapshot(sessionID: sessionID))
  let settled = try #require(try await store.loadEffect(sessionID: sessionID, scope: .modelInvocation, key: key))
  #expect(resolved.status == .failed && terminal.status == .failed && terminal.waitState == nil)
  #expect(terminal.messages == before.messages && terminal.revision == waiting.revision + 1)
  #expect(settled.key == started.key && settled.status == .failed && settled.error == reason)
  #expect(try await journal.loadEvents(sessionID: sessionID).filter { $0.kind == .modelInvocationResolved }.count == 1)
  #expect(try await owner.pendingModelInvocation(sessionID: sessionID) == nil)
  #expect(await client.recordedRequests().count == 1)
  #expect(await observer.acquisitions == 1)
}

private actor InitialSkillObserver: RuntimeObserver {
  private(set) var acquisitions = 0
  private(set) var durations: [ToolExecutionDurationEvent] = []
  func recordAcquisition() { acquisitions += 1 }
  func record(effectDecision _: ToolEffectDecisionEvent) {}
  func record(toolExecutionDuration event: ToolExecutionDurationEvent) { durations.append(event) }
}

/// Keeps canonical persistence except for the one chosen interruption boundary.
private struct ManagedCheckpointStore: SessionRuntimeStore {
  enum Checkpoint: Sendable {
    case afterInitialCreate
    case beforeModelCompletion(sessionID: String)
  }
  static let interrupted = AgentError.persistenceFailure("Injected loss of initial create acknowledgement.")
  static let modelCompletionInterrupted = AgentError.persistenceFailure("Injected interruption before model completion commit.")
  let base: any SessionRuntimeStore
  let checkpoint: Checkpoint

  init(base: any SessionRuntimeStore, checkpoint: Checkpoint = .afterInitialCreate) {
    self.base = base
    self.checkpoint = checkpoint
  }

  func createSession(_ snapshot: SessionSnapshot, events: [SessionEvent], effects: [EffectRecord]) async throws {
    try await base.createSession(snapshot, events: events, effects: effects)
    if case .afterInitialCreate = checkpoint, snapshot.sessionID == "pending-read" { throw Self.interrupted }
  }
  func prepare() async throws { try await base.prepare() }
  func loadSessionRuntimeAdmission(sessionID: String) async throws -> SessionRuntimeAdmission? {
    try await base.loadSessionRuntimeAdmission(sessionID: sessionID)
  }
  func loadSnapshot(sessionID: String) async throws -> SessionSnapshot? { try await base.loadSnapshot(sessionID: sessionID) }
  func commit(_ transaction: SessionPersistenceTransaction) async throws {
    if case let .beforeModelCompletion(sessionID) = checkpoint, transaction.snapshot.sessionID == sessionID,
       transaction.effects.contains(where: { $0.scope == .modelInvocation && $0.status == .completed }) {
      throw Self.modelCompletionInterrupted
    }
    try await base.commit(transaction)
  }
  func loadEffect(sessionID: String, scope: EffectScope, key: String) async throws -> EffectRecord? {
    try await base.loadEffect(sessionID: sessionID, scope: scope, key: key)
  }
  func saveEffect(_ effect: EffectRecord) async throws { try await base.saveEffect(effect) }
  func persistArtifact(sessionID: String, artifact: ArtifactWriteRequest, createdAt: Date) async throws -> ArtifactRecord {
    try await base.persistArtifact(sessionID: sessionID, artifact: artifact, createdAt: createdAt)
  }
  func discardUnreferencedArtifact(_ artifact: ArtifactRecord) async throws {
    try await base.discardUnreferencedArtifact(artifact)
  }
  func loadArtifact(sessionID: String, artifactID: String) async throws -> Data {
    try await base.loadArtifact(sessionID: sessionID, artifactID: artifactID)
  }
  func sandboxRootURL() async throws -> URL { try await base.sandboxRootURL() }
  func sessionDirectoryURL(sessionID: String) async throws -> URL { try await base.sessionDirectoryURL(sessionID: sessionID) }
}
