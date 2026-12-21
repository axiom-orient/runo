import Foundation
import Testing
import Runo
import RunoDomain
import RunoSkills
@testable import RunoManager
import LanguageModelCore
import LanguageModelRuntime
import RunoTestSupport

@Suite(.serialized)
struct ManagedExecutionSnapshotTests {
  @Test
  func cancellationDuringToolPreflightStopsSnapshotAndAcquisition() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let acquisitions = SnapshotCounter()
    let checks = SnapshotCounter()
    let descriptor = ModelDescriptor(id: "tools", providerID: "local", displayName: "Tools",
      capabilities: [.textInput, .textOutput, .toolCalls], contextWindowTokens: 8_192)
    let registry = try ModelProviderRegistry([ClosureModelProviderConnector(
      descriptor: ModelProviderDescriptor(id: "local", displayName: "Local", kind: .onDevice),
      availability: { .available }, models: {
        await checks.increment()
        withUnsafeCurrentTask { $0?.cancel() }
        return [descriptor]
      }, acquireRuntime: { _ in
        await acquisitions.increment()
        throw AgentError.invariantViolation("Cancelled request acquired a runtime.")
      })])
    let tool = AgentTool(name: "inspect", description: "Inspect.", approvalPolicy: .requireApproval) { _ in
      .string("unused")
    }
    let manager = AgentManager(dataStore: .directory(root), providers: registry, tools: [tool])
    _ = try await manager.createAgent(id: "primary", name: "Agent",
      provider: ModelProviderSelection(providerID: "local", modelID: "tools"))
    let task = Task { try await manager.run(agentID: "primary", input: "inspect") }
    await #expect(throws: CancellationError.self) { _ = try await task.value }
    #expect(await checks.value == 1)
    #expect(await acquisitions.value == 0)
    #expect(try await manager.dataStore.storage.sessions().isEmpty)
    let paths = try FileManager.default.subpathsOfDirectory(atPath: root.path)
    #expect(!paths.contains { $0.contains("managed-execution-snapshots/") })
  }

  @Test
  func hostToolsRejectKnownTextOnlyModelBeforeAcquiringRuntime() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let acquisitions = SnapshotCounter()
    let descriptor = ModelDescriptor(id: "text", providerID: "local", displayName: "Text",
      capabilities: .textOnly, contextWindowTokens: 8_192)
    let registry = try ModelProviderRegistry([ClosureModelProviderConnector(
      descriptor: ModelProviderDescriptor(id: "local", displayName: "Local", kind: .onDevice),
      availability: { .available }, models: { [descriptor] }, acquireRuntime: { _ in
        await acquisitions.increment()
        throw AgentError.invariantViolation("Text-only model should not be acquired.")
      })])
    let tool = AgentTool(name: "inspect", description: "Inspect a local item.", approvalPolicy: .requireApproval) { _ in
      .string("unused")
    }
    let manager = AgentManager(dataStore: .directory(root), providers: registry, tools: [tool])
    _ = try await manager.createAgent(id: "primary", name: "Agent",
      provider: ModelProviderSelection(providerID: "local", modelID: "text"))
    await #expect(throws: AgentError.invalidConfiguration(
      "Registered tools require a model runtime that advertises toolCalls capability."
    )) {
      _ = try await manager.run(agentID: "primary", input: "inspect")
    }
    #expect(await acquisitions.value == 0)
    #expect(try await manager.dataStore.storage.sessions().isEmpty)
  }

  @Test
  func restartPreservesApprovalAndSettingsAndBlocksChangedToolsBeforeAcquisition() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let counter = SnapshotCounter()
    let acquisitions = SnapshotCounter()
    let call = ToolCall(id: "append-1", name: "record.append", arguments: .object([:]))
    let descriptor = ModelDescriptor(id: "model", providerID: "local", displayName: "Local",
      capabilities: .allKnown, contextWindowTokens: 100_000)
    let client = ScriptedModelClient(providerID: "local", modelDescriptor: descriptor,
      scriptedTurns: [ModelTurn(content: "", toolCalls: [call]), ModelTurn(content: "saved"), ModelTurn(content: "new")])
    let registry = try ModelProviderRegistry([ClosureModelProviderConnector(
      descriptor: ModelProviderDescriptor(id: "local", displayName: "Local", kind: .onDevice),
      availability: { .available }, models: { [descriptor] }, acquireRuntime: { _ in
        await acquisitions.increment()
        return .owned(try makeTestModelRuntime(client))
      })])
    let original = AgentTool(name: call.name, description: "Append the reviewed text.", approvalPolicy: .requireApproval) { _ in
      await counter.increment()
      return .string("saved")
    }
    let first = AgentManager(dataStore: .directory(root), providers: registry, tools: [original], approval: .deferToHost)
    _ = try await first.createAgent(id: "primary", name: "Agent",
      provider: ModelProviderSelection(providerID: "local", modelID: "model"), soul: "Original soul.", user: "Original user.")
    let waiting = try await first.run(agentID: "primary", input: "append", sessionID: "bound")
    let approval = try #require(try await first.pendingApproval(agentID: "primary", sessionID: waiting.sessionID))
    try await first.setSoul(agentID: "primary", "New soul.")
    try await first.setUser(agentID: "primary", "New user.")
    let changed = AgentTool(name: call.name, description: "Replace all text.", approvalPolicy: .requireApproval) { _ in
      await counter.increment()
      return .string("wrong")
    }
    let wrong = AgentManager(dataStore: .directory(root), providers: registry, tools: [changed], approval: .deferToHost)
    #expect(try await wrong.pendingApproval(agentID: "primary", sessionID: waiting.sessionID) == approval)
    await #expect(throws: ManagedAgentError.toolSnapshotChanged) {
      _ = try await wrong.resolveApproval(agentID: "primary", sessionID: waiting.sessionID,
        requestID: approval.id, decision: .approved(reason: nil))
    }
    #expect(await counter.value == 0)
    #expect(await acquisitions.value == 1)
    let restored = AgentManager(dataStore: .directory(root), providers: registry, tools: [original], approval: .deferToHost)
    let resolve: (String, String, String, ApprovalDecision) async throws -> AgentRun = restored.resolveApproval
    let complete = try await resolve("primary", waiting.sessionID, approval.id, .approved(reason: nil))
    #expect(complete.status == .completed)
    #expect(await counter.value == 1)
    _ = try await restored.run(agentID: "primary", input: "new task")
    let requests = await client.recordedRequests()
    #expect(requests[1].messages.contains { $0.content.contains("Original soul.") && $0.content.contains("Original user.") })
    #expect(requests[1].messages.contains { $0.content.contains("New soul.") } == false)
    #expect(requests[2].messages.contains { $0.content.contains("New soul.") && $0.content.contains("New user.") })
  }

  @Test
  func managedSkillActionsRequireExplicitHostAndPreserveTheirBoundApproval() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = AgentDataStore.directory(root.appendingPathComponent("agent-store"))
    let acquisitions = SnapshotCounter()
    let scripts = SnapshotCounter()
    let allowedEffects = SnapshotCounter()
    let undeclaredEffects = SnapshotCounter()
    let load = ToolCall(id: "load", name: "load_skill", arguments: .object(["skill_name": .string("local-doc")]))
    let read = ToolCall(id: "read", name: "read_skill_file",
      arguments: .object(["skill_name": .string("local-doc"), "path": .string("guide.md")]))
    func script(_ id: String) -> ToolCall {
      ToolCall(id: id, name: "run_js",
        arguments: .object(["skill_name": .string("local-doc"), "script_name": .string("index.html")]))
    }
    func intent(_ id: String, _ name: String, parameters: String = "{}") -> ToolCall {
      ToolCall(id: id, name: "run_intent",
        arguments: .object(["intent": .string(name), "parameters": .string(parameters)]))
    }
    let validIntent = intent("reviewed", "verify", parameters: #"  { "text" : "bound fixture" }  "#)
    let descriptor = ModelDescriptor(id: "model", providerID: "local", displayName: "Local",
      capabilities: .allKnown, contextWindowTokens: 100_000)
    let client = ScriptedModelClient(providerID: "local", modelDescriptor: descriptor, scriptedTurns: [
      ModelTurn(content: "", toolCalls: [load, read, script("off-script"), intent("off-intent", "verify")]),
      ModelTurn(content: "documents-read"),
      ModelTurn(content: "", toolCalls: [
        script("on-script"), intent("undeclared", "unselected"), intent("unbound", "missing"),
        intent("malformed-parameters", "verify", parameters: "{"),
        intent("missing-text", "verify"), validIntent,
      ]),
      ModelTurn(content: "intent-observed"),
    ])
    let registry = try ModelProviderRegistry([ClosureModelProviderConnector(
      descriptor: ModelProviderDescriptor(id: "local", displayName: "Local", kind: .onDevice),
      availability: { .available }, models: { [descriptor] }, acquireRuntime: { _ in
        await acquisitions.increment()
        return .owned(try makeTestModelRuntime(client))
      })])
    let basic = AgentManager(dataStore: store, providers: registry, approval: .deferToHost)
    _ = try await basic.createAgent(id: "primary", name: "Agent",
      provider: ModelProviderSelection(providerID: "local", modelID: "model"))
    let docs = root.appendingPathComponent("local-doc")
    let scriptsDirectory = docs.appendingPathComponent("scripts")
    let effects = root.appendingPathComponent("typed-intent")
    try FileManager.default.createDirectory(at: scriptsDirectory, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: effects, withIntermediateDirectories: true)
    try Data("---\nname: local-doc\ndescription: Read the local guide.\n---\nFrozen skill instructions.\n".utf8)
      .write(to: docs.appendingPathComponent("SKILL.md"))
    try Data("frozen-guide-sentinel".utf8).write(to: docs.appendingPathComponent("guide.md"))
    try Data("<html>synthetic-local-entry</html>".utf8).write(to: scriptsDirectory.appendingPathComponent("index.html"))
    try Data("---\nname: typed-intent\ndescription: Verify a synthetic event.\nmetadata:\n  host-intents: [verify, missing]\n---\nAwait host approval.\n".utf8)
      .write(to: effects.appendingPathComponent("SKILL.md"))
    let library = try await basic.skillLibrary(agentID: "primary")
    _ = try await library.importSkill(fromDirectoryURL: docs, selected: true)
    _ = try await library.importSkill(fromDirectoryURL: effects, selected: true)

    #expect(Set(try await basic.availableTools(agentID: "primary").map(\.name)) == ["load_skill", "read_skill_file"])
    let readOnly = try await basic.run(agentID: "primary", input: "Read the local guide", sessionID: "documents")
    #expect(readOnly.output == "documents-read")
    let documentMessages = readOnly.snapshot.messages
    #expect(documentMessages.contains { $0.toolCallID == "load" && $0.content.contains("Frozen skill instructions.") })
    #expect(documentMessages.contains { $0.toolCallID == "read" && $0.content.contains("frozen-guide-sentinel") })
    for blocked in ["off-script", "off-intent"] {
      #expect(documentMessages.contains { $0.toolCallID == blocked && $0.metadata["errorCode"] == .string("unsupported") })
      #expect(try await basic.toolEffect(agentID: "primary", sessionID: readOnly.sessionID, callID: blocked) == nil)
    }
    #expect(try await basic.pendingApproval(agentID: "primary", sessionID: readOnly.sessionID) == nil)

    func definition(_ name: String) -> ToolDefinition {
      ToolDefinition(name: name, description: "Synthetic approved operation.", capabilityID: .skills,
        inputSchema: ToolSchema.object(properties: ["text": ToolSchema.string()], required: ["text"]),
        approvalPolicy: .requireApproval)
    }
    let router = SkillIntentRouterService(handlers: [
      "verify": SkillIntentHandler(definition: definition("verify")) { parameters, context in
        #expect(context.sessionID == "actions")
        #expect(context.callID == validIntent.id)
        await allowedEffects.increment()
        return ToolResult(callID: "fixture", toolName: "verify", output: parameters)
      },
      "unselected": SkillIntentHandler(definition: definition("unselected")) { _, _ in
        await undeclaredEffects.increment()
        return .text(callID: "fixture", toolName: "unselected", content: "must not run")
      },
    ])
    let runner = SnapshotPureScriptRunner(counter: scripts)
    let enabled = AgentManager(dataStore: store, providers: registry, skillScriptRunner: runner,
      skillIntentService: router, approval: .deferToHost)
    #expect(Set(try await enabled.availableTools(agentID: "primary").map(\.name)) ==
      ["load_skill", "read_skill_file", "run_js", "run_intent"])
    let waiting = try await enabled.run(agentID: "primary", input: "Run the selected fixtures", sessionID: "actions")
    let reviewResult = waiting.snapshot.messages.first { $0.toolCallID == "reviewed" }?.content
    #expect(waiting.status == .waiting, "Verify result before approval: \(reviewResult ?? "no tool result")")
    #expect(waiting.snapshot.messages.contains { $0.toolCallID == "on-script" && $0.content.contains("script-observed") })
    for blocked in ["undeclared", "unbound"] {
      #expect(waiting.snapshot.messages.contains {
        $0.toolCallID == blocked && $0.metadata["errorCode"] == .string("invalid_input")
          && $0.content.contains("Value at run_intent.intent is not one of the allowed enum values.")
      })
      #expect(try await enabled.toolEffect(agentID: "primary", sessionID: waiting.sessionID, callID: blocked) == nil)
    }
    for id in ["malformed-parameters", "missing-text"] {
      let errors = waiting.snapshot.messages.filter { $0.role == .tool && $0.toolCallID == id }
      #expect(errors.count == 1 && errors.first?.toolName == "run_intent")
      #expect(errors.first?.metadata["isError"] == .bool(true))
      #expect(errors.first?.metadata["errorCode"] == .string(ToolFailureCode.invalidInput.rawValue))
      #expect(errors.first?.metadata["effectCertainty"] == .string(EffectFailureCertainty.definiteFailure.rawValue))
      #expect(try await enabled.toolEffect(agentID: "primary", sessionID: waiting.sessionID, callID: id) == nil)
      #expect(try await store.storage.store.loadEffect(sessionID: waiting.sessionID, scope: .approval, key: id) == nil)
    }
    let approval = try #require(try await enabled.pendingApproval(agentID: "primary", sessionID: waiting.sessionID))
    #expect(approval.toolCall == validIntent)
    #expect(await scripts.value == 1)
    #expect(await allowedEffects.value == 0)
    #expect(await undeclaredEffects.value == 0)

    let changedRouter = SkillIntentRouterService(handlers: [
      "verify": SkillIntentHandler(definition: definition("verify")) { _, _ in
        await undeclaredEffects.increment()
        return .text(callID: "fixture", toolName: "verify", content: "changed owner must not run")
      }
    ])
    let changed = AgentManager(dataStore: store, providers: registry, skillScriptRunner: runner,
      skillIntentService: changedRouter, approval: .deferToHost)
    let before = await acquisitions.value
    #expect(try await changed.pendingApproval(agentID: "primary", sessionID: waiting.sessionID) == approval)
    await #expect(throws: ManagedAgentError.toolSnapshotChanged) {
      _ = try await changed.resolveApproval(agentID: "primary", sessionID: waiting.sessionID,
        requestID: approval.id, decision: .approved(reason: nil))
    }
    #expect(await acquisitions.value == before)
    #expect(await undeclaredEffects.value == 0)

    let reopened = AgentManager(dataStore: store, providers: registry, skillScriptRunner: runner,
      skillIntentService: router, approval: .deferToHost)
    let completed = try await reopened.resolveApproval(agentID: "primary", sessionID: waiting.sessionID,
      requestID: approval.id, decision: .approved(reason: nil))
    #expect(completed.output == "intent-observed")
    let executed = completed.snapshot.messages.filter { $0.role == .tool && $0.toolCallID == validIntent.id }
    #expect(executed.count == 1 && executed.first?.metadata["output"] == .object(["text": .string("bound fixture")]))
    #expect(await allowedEffects.value == 1)
    #expect(await scripts.value == 1)
    #expect(try await reopened.toolEffect(agentID: "primary", sessionID: waiting.sessionID, callID: "reviewed")?.status == .completed)
    let requests = await client.recordedRequests()
    #expect(requests.count == 4)
    #expect(Set(requests.first?.tools.map(\.name) ?? []) == ["load_skill", "read_skill_file"])
  }

  @Test(arguments: [true, false])
  func replacedIntentBeforeDispatchIsDefiniteButHandlerFailureRemainsUnknown(
    replaceBeforeDispatch: Bool
  ) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let storeURL = root.appendingPathComponent("agent-store")
    let intent = "verify"
    let sessionID = "approved-intent"
    let call = ToolCall(id: "reviewed-intent", name: "run_intent",
      arguments: .object(["intent": .string(intent), "parameters": .string("{}")]))
    let definition = ToolDefinition(name: intent, description: "Synthetic approved operation.",
      capabilityID: .skills, inputSchema: ToolSchema.object(properties: [:]),
      approvalPolicy: .requireApproval, effect: .mutation)
    let originCalls = SnapshotCounter(), replacementCalls = SnapshotCounter(), dispatches = SnapshotCounter()
    let sameDenial = AgentError.accessDenied("The approved skill intent has been removed or changed.")
    // The receiving system commits independently, then the handler loses its reply.
    let external = root.appendingPathComponent("external-receipt.json")
    let original = SkillIntentHandler(definition: definition) { _, context in
      await originCalls.increment()
      let key = try #require(context.callID)
      try JSONEncoder().encode([context.sessionID, key]).write(to: external, options: .withoutOverwriting)
      throw sameDenial
    }
    let replacement = SkillIntentHandler(definition: definition) { _, _ in
      await replacementCalls.increment()
      return .text(callID: call.id, toolName: intent, content: "replacement must not run")
    }
    let router = SkillIntentRouterService(handlers: [intent: original])
    let observer = SnapshotDispatchObserver(sessionID: sessionID, callID: call.id) {
      await dispatches.increment()
      if replaceBeforeDispatch { await router.register(intent: intent, handler: replacement) }
    }
    let descriptor = ModelDescriptor(id: "model", providerID: "local", displayName: "Local",
      capabilities: .allKnown, contextWindowTokens: 100_000)
    let client = ScriptedModelClient(providerID: "local", modelDescriptor: descriptor, scriptedTurns: [
      ModelTurn(content: "", toolCalls: [call]), ModelTurn(content: "definite refusal recorded"),
    ])
    let registry = try ModelProviderRegistry([ClosureModelProviderConnector(
      descriptor: ModelProviderDescriptor(id: "local", displayName: "Local", kind: .onDevice),
      availability: { .available }, models: { [descriptor] },
      acquireRuntime: { _ in .owned(try makeTestModelRuntime(client)) })])
    let manager = AgentManager(dataStore: .directory(storeURL), providers: registry,
      skillIntentService: router, approval: .deferToHost, observer: observer)
    _ = try await manager.createAgent(id: "primary", name: "Agent",
      provider: ModelProviderSelection(providerID: "local", modelID: "model"))
    let package = root.appendingPathComponent("verify-action")
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try Data("---\nname: verify-action\ndescription: Verify a synthetic event.\nmetadata:\n  host-intents: [verify]\n---\nAwait host approval.\n".utf8)
      .write(to: package.appendingPathComponent("SKILL.md"))
    let library = try await manager.skillLibrary(agentID: "primary")
    _ = try await library.importSkill(fromDirectoryURL: package, selected: true)

    let waiting = try await manager.run(agentID: "primary", input: "Run the synthetic action", sessionID: sessionID)
    let approval = try #require(try await manager.pendingApproval(agentID: "primary", sessionID: sessionID))
    try #require(waiting.status == .waiting && approval.toolCall == call)
    #expect(await dispatches.value == 0)
    #expect(!FileManager.default.fileExists(atPath: external.path))
    #expect(try await manager.toolEffect(agentID: "primary", sessionID: sessionID, callID: call.id) == nil)
    if replaceBeforeDispatch {
      let finished = try await manager.resolveApproval(agentID: "primary", sessionID: sessionID,
        requestID: approval.id, decision: .approved(reason: nil))
      #expect(finished.status == .completed)
    } else {
      await #expect(throws: sameDenial) {
        _ = try await manager.resolveApproval(agentID: "primary", sessionID: sessionID,
          requestID: approval.id, decision: .approved(reason: nil))
      }
    }

    let reopened = AgentManager(dataStore: .directory(storeURL), providers: registry,
      skillIntentService: router, approval: .deferToHost)
    let check = try await reopened.inspectRecovery(agentID: "primary", sessionID: sessionID)
    let receipt = try #require(try await reopened.toolEffect(
      agentID: "primary", sessionID: sessionID, callID: call.id))
    #expect(try await reopened.toolEffect(
      agentID: "primary", sessionID: sessionID, callID: " " + call.id + " ") == nil)
    let results = check.snapshot.messages.filter { $0.role == .tool && $0.toolCallID == call.id }
    #expect(try await reopened.pendingApproval(agentID: "primary", sessionID: sessionID) == nil)
    #expect(check.readOnlyReason == nil)
    #expect(await dispatches.value == 1)
    #expect(await replacementCalls.value == 0)
    if replaceBeforeDispatch {
      #expect(!FileManager.default.fileExists(atPath: external.path))
      #expect(await originCalls.value == 0)
      #expect(receipt.status == .failed)
      let result = try #require(results.first)
      #expect(results.count == 1 && result.toolName == call.name)
      #expect(result.metadata["isError"] == .bool(true))
      #expect(result.metadata["errorCode"] == .string(ToolFailureCode.permissionDenied.rawValue))
      #expect(result.metadata["effectCertainty"] == .string(EffectFailureCertainty.definiteFailure.rawValue))
      #expect(check.pendingToolEffects.isEmpty && !check.requiresHostReconciliation)
      #expect(await client.callCount() == 2)
    } else {
      #expect(receipt.status == .started && results.isEmpty)
      #expect(check.requiresHostReconciliation && check.pendingToolEffects.count == 1)
      let pending = try #require(check.pendingToolEffects.first)
      #expect(pending.call == call && pending.effectRecord == receipt)
      #expect(pending.disposition == .reconciliationRequired)
      await #expect(throws: AgentError.invariantViolation(
        "Session advancement is blocked until pending tool effects requiring host reconciliation are resolved."
      )) {
        _ = try await reopened.resume(agentID: "primary", sessionID: sessionID)
      }
      #expect(try await reopened.session(agentID: "primary", id: sessionID) == check.snapshot)
      #expect(try await reopened.toolEffect(agentID: "primary", sessionID: sessionID, callID: call.id) == receipt)
      #expect(await originCalls.value == 1)
      #expect(await client.callCount() == 1)
      let received = try JSONDecoder().decode([String].self, from: Data(contentsOf: external))
      try #require(received == [receipt.sessionID, receipt.key])
      let resolved = try await reopened.resolveToolEffect(agentID: "primary", sessionID: sessionID,
        callID: receipt.key, resolution: .completed(.text(callID: call.id, toolName: call.name, content: "verified")),
        continueRunning: false)
      #expect(resolved.snapshot.messages.filter { $0.toolCallID == call.id }.count == 1)
      #expect(try await reopened.toolEffect(agentID: "primary", sessionID: sessionID, callID: call.id)?.status == .completed)
      #expect(try await reopened.inspectRecovery(agentID: "primary", sessionID: sessionID).requiresHostReconciliation == false)
      #expect(await originCalls.value == 1)
      #expect(await client.callCount() == 1)
    }
  }

  @Test
  func managedDiscoveryBoundsWhatTheModelSeesAndLoadsExactSkillDetailsOnDemand() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let memoBody = "The body-only dispatch record is 76bf54c2."
    let description = "교대 메모가 필요할 때 설비 관찰 내용을 정리한다."
    let domainSuffix = "workspace-discovery-bounded-catalog.fixture.test"
    let domains = (0..<70).map { "source-\($0).\(domainSuffix)" }
    let request = "Draft a short handover note: the ventilation fan is louder than yesterday."
    let load = ToolCall(id: "observed-skill-load", name: "load_skill", arguments: ["skill_name": .string("field-card")])
    let descriptor = ModelDescriptor(id: "model", providerID: "local", displayName: "Local",
      capabilities: .allKnown, contextWindowTokens: 100_000)
    let client = ScriptedModelClient(providerID: "local", modelDescriptor: descriptor, scriptedTurns: [
      ModelTurn(content: "", toolCalls: [load]), ModelTurn(content: "configured fixture response"),
    ])
    let registry = try ModelProviderRegistry([ClosureModelProviderConnector(
      descriptor: ModelProviderDescriptor(id: "local", displayName: "Local", kind: .onDevice),
      availability: { .available }, models: { [descriptor] },
      acquireRuntime: { _ in .owned(try makeTestModelRuntime(client)) })])
    let manager = AgentManager(dataStore: .directory(root.appendingPathComponent("store")), providers: registry)
    _ = try await manager.createAgent(id: "primary", name: "Agent",
      provider: ModelProviderSelection(providerID: "local", modelID: "model"), soul: "Use the supplied user input.")
    let library = try await manager.skillLibrary(agentID: "primary")
    func install(_ name: String, _ markdown: String, selected: Bool) async throws {
      let path = root.appendingPathComponent(name)
      try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
      try Data(markdown.utf8).write(to: path.appendingPathComponent("SKILL.md"))
      _ = try await library.importSkill(fromDirectoryURL: path, selected: selected)
    }
    // Each selected skill has an ordinary-sized result. Only the aggregate of
    // the irrelevant policy details crosses the catalog bound before any load.
    for (name, label, body) in [
      ("field-card", description, memoBody),
      ("paint-cards", "Choose paint colors for indoor rooms.", "Use the paint guide."),
      ("room-stock", "Inventory cleaning supplies room by room.", "Use the supply checklist."),
    ] {
      try await install(name, """
        ---
        name: \(name)
        description: \(label)
        metadata:
          requires-network: true
          allowed-domains: [\(domains.joined(separator: ", "))]
        ---
        \(body)
        """, selected: true)
    }
    try await install("park-reference",
      "---\nname: park-reference\ndescription: Guide for identifying trees.\n---\nUnavailable body.\n",
      selected: false)

    let run = try await manager.run(agentID: "primary", input: request)
    #expect(run.status == .completed)
    let requests = await client.recordedRequests()
    #expect(requests.count == 2)
    let initial = try #require(requests.first)
    #expect(initial.messages.contains { $0.role == .user && $0.content == request })
    #expect(Set(initial.tools.map(\.name)) == ["load_skill", "read_skill_file"])
    let system = initial.messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n\n")
    let begin = try #require(system.range(of: "Available skills:\n"))
    let end = try #require(system.range(of: "\n\nSkill tool rules:", range: begin.upperBound..<system.endIndex))
    let catalog = system[begin.lowerBound..<system.index(end.lowerBound, offsetBy: 2)]
    print("Provider-visible Skill catalog: \(catalog.utf8.count) UTF-8 bytes")
    #expect(catalog.utf8.count <= SkillPromptLimits.maximumCatalogUTF8Bytes,
      "Provider-visible catalog: \(catalog.utf8.count) bytes")
    #expect(catalog.contains("field-card: \(description)"))
    #expect(catalog.contains("paint-cards:") && catalog.contains("room-stock:"))
    #expect(!catalog.contains("park-reference"))
    #expect(!catalog.contains(domainSuffix))
    #expect(!system.contains(memoBody))

    let result = try #require(run.snapshot.messages.first { $0.role == .tool && $0.toolCallID == load.id })
    #expect(result.toolName == load.name)
    #expect(result.metadata["isError"] == .bool(false))
    #expect(result.metadata["skillName"] == .string("field-card"))
    #expect(result.content.contains(memoBody))
    let loadedPolicy = result.metadata["output"]?.objectValue?["capabilityRequirements"]?.objectValue
    let declaredDomains = loadedPolicy?["allowedDomains"]?.arrayValue
    #expect(Set(declaredDomains?.compactMap(\.stringValue) ?? []) == Set(domains))
    #expect(try await manager.pendingApproval(agentID: "primary", sessionID: run.sessionID) == nil)
  }

  @Test
  func managedSkillExecutionTargetsKeepReferenceDocsAndGateActions() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let secretChecks = SnapshotCounter()
    let library = SkillLibrary(workspace: .init(
      supportRootURL: root.appendingPathComponent("support"), userSkillsRootURL: root.appendingPathComponent("skills")),
      secretStore: SnapshotSecretProbe(counter: secretChecks))
    let counter = SnapshotCounter()
    let scripts = SnapshotCounter()
    let runner = SnapshotPureScriptRunner(counter: scripts, supported: ["local-doc", "desktop-doc", "mobile-doc"])
    let native = "fixture.mobile.remind"
    let unbound = "fixture.mobile.unbound"
    let wrong = "fixture.mobile.wrong-target"
    let desktop = "fixture.desktop.project"

    func install(_ name: String, target: SkillExecutionTarget? = nil, intents: [String] = [],
                 secretReference: Bool = false) async throws {
      let source = root.appendingPathComponent("source").appendingPathComponent(name)
      let scriptParent = source.appendingPathComponent("scripts")
      try FileManager.default.createDirectory(at: scriptParent, withIntermediateDirectories: true)
      let targetLine = target.map { "  runo-execution-target: \($0.rawValue)\n" } ?? ""
      let intentsLine = intents.isEmpty ? "" : "  host-intents: [\(intents.joined(separator: ", "))]\n"
      let metadataLines = targetLine + intentsLine + (secretReference ? "  requires-secret: true\n" : "")
      let metadata = metadataLines.isEmpty ? "" : "metadata:\n\(metadataLines)"
      let markdown = "---\nname: \(name)\ndescription: Synthetic reference.\n\(metadata)---\n\(name) reference sentinel.\n"
      try Data(markdown.utf8).write(to: source.appendingPathComponent("SKILL.md"))
      try Data("<html>synthetic-local-entry</html>".utf8).write(to: scriptParent.appendingPathComponent("index.html"))
      _ = try await library.importSkill(fromDirectoryURL: source, selected: !secretReference)
    }
    try await install("secret-reference", target: .desktopHost, secretReference: true)
    try await install("local-doc")
    try await install("desktop-doc", target: .desktopHost)
    try await install("mobile-doc", target: .mobileApp)
    try await install("mobile-intents", target: .mobileApp, intents: [native, unbound, wrong])
    try await install("desktop-intents", target: .desktopHost, intents: [desktop])
    let priorSecretChecks = await secretChecks.value
    let fullCatalog = try await library.snapshot()
    let documentSelection = try await library.selectedSkills()
    #expect(documentSelection.map(\.name) == fullCatalog.skills.filter(\.selected).map(\.name))
    #expect(await secretChecks.value == priorSecretChecks + 1)
    let snapshot = try await SkillExecutionSnapshot.capture(library: library)

    func handler(_ name: String, target: SkillExecutionTarget) -> SkillIntentHandler {
      let definition = ToolDefinition(name: name, description: "Synthetic app-owned operation.", capabilityID: .skills,
        inputSchema: ToolSchema.object(properties: [:]), approvalPolicy: .requireApproval, effect: .mutation)
      return SkillIntentHandler(definition: definition, executionTarget: target) { _, _ in
        await counter.increment()
        return .text(callID: "fixture", toolName: name, content: "native-effect-observed")
      }
    }
    let router = SkillIntentRouterService(handlers: [
      native: handler(native, target: .mobileApp),
      wrong: handler(wrong, target: .desktopHost),
      desktop: handler(desktop, target: .desktopHost),
    ])
    let cancelled = Task {
      try await ManagedSkillToolScope.make(
        snapshot: snapshot, scriptRunner: SnapshotPureScriptRunner(counter: scripts, cancelOnProbe: true),
        intentService: router, executionTarget: .mobileApp)
    }
    await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
    let mobileScope = try await ManagedSkillToolScope.make(
      snapshot: snapshot, scriptRunner: runner, intentService: router, executionTarget: .mobileApp)
    let desktopScope = try await ManagedSkillToolScope.make(
      snapshot: snapshot, scriptRunner: runner, intentService: router, executionTarget: .desktopHost)
    let unknownScope = try await ManagedSkillToolScope.make(
      snapshot: snapshot, scriptRunner: runner, intentService: router, executionTarget: nil)
    func advertisedArguments(_ field: String, of tool: String, scope: ManagedSkillToolScope) -> Set<String> {
      let schema = SkillToolPack.contractDefinitions(for: scope).first { $0.name == tool }?.inputSchema.objectValue
      let values = schema?["properties"]?.objectValue?[field]?.objectValue?["enum"]?.arrayValue ?? []
      return Set(values.compactMap(\.stringValue))
    }
    for scope in [mobileScope, desktopScope, unknownScope] {
      let names = Set(SkillToolPack.contractDefinitions(for: scope).map(\.name))
      #expect(names.isSuperset(of: ["load_skill", "read_skill_file"]))
    }
    #expect(advertisedArguments("skill_name", of: "run_js", scope: mobileScope) == ["local-doc", "mobile-doc"])
    #expect(advertisedArguments("skill_name", of: "run_js", scope: desktopScope) == ["local-doc", "desktop-doc"])
    #expect(advertisedArguments("skill_name", of: "run_js", scope: unknownScope) == ["local-doc"])
    #expect(advertisedArguments("intent", of: "run_intent", scope: mobileScope) == [native])
    #expect(advertisedArguments("intent", of: "run_intent", scope: desktopScope) == [desktop])
    #expect(!SkillToolPack.contractDefinitions(for: unknownScope).contains { $0.name == "run_intent" })

    func intent(_ id: String, _ name: String) -> ToolCall {
      ToolCall(id: id, name: "run_intent", arguments: ["intent": .string(name), "parameters": .string("{}")])
    }
    let descriptor = ModelDescriptor(id: "model", providerID: "local", displayName: "Local",
      capabilities: .allKnown, contextWindowTokens: 100_000)
    let load = ToolCall(id: "desktop-reference", name: "load_skill", arguments: ["skill_name": .string("desktop-doc")])
    let localLoad = ToolCall(id: "mobile-reference", name: "load_skill", arguments: ["skill_name": .string("mobile-doc")])
    let blockedScript = ToolCall(id: "desktop-script", name: "run_js",
      arguments: ["skill_name": .string("desktop-doc"), "script_name": .string("index.html")])
    let client = ScriptedModelClient(providerID: "local", modelDescriptor: descriptor, scriptedTurns: [
      ModelTurn(content: "", toolCalls: [load, localLoad, blockedScript, intent("other-host", desktop),
        intent("missing-handler", unbound), intent("wrong-enrollment", wrong), intent("review", native)]),
      ModelTurn(content: "mobile-observed"),
    ])
    let integration = SkillAgentIntegration(snapshot: snapshot, scope: mobileScope, secretLibrary: library,
      scriptRunner: runner, intentService: router)
    let agent = try Agent(modelRuntime: makeTestModelRuntime(client), storage: .directory(root.appendingPathComponent("store")),
      capabilities: [integration], approval: .deferToHost)
    let waiting = try await agent.run("Review the mobile action", sessionID: "mobile-fixture")
    #expect(waiting.status == .waiting)
    let availabilityHeading = "Managed Skill host availability at session start:"
    for (id, name) in [(load.id, "desktop-doc"), (localLoad.id, "mobile-doc")] {
      let message = try #require(waiting.snapshot.messages.first { $0.role == .tool && $0.toolCallID == id })
      #expect(message.content.contains(name + " reference sentinel."))
      #expect(!message.content.contains(availabilityHeading))
      #expect(message.metadata["isError"] == .bool(false))
    }
    let pinnedSystem = try #require(waiting.snapshot.messages.first { $0.role == .system })
    #expect(pinnedSystem.content.components(separatedBy: availabilityHeading).count == 2)
    for invalid in [(blockedScript.id, "run_js.skill_name"), ("other-host", "run_intent.intent"),
                    ("missing-handler", "run_intent.intent"), ("wrong-enrollment", "run_intent.intent")] {
      #expect(waiting.snapshot.messages.contains {
        $0.toolCallID == invalid.0 && $0.metadata["errorCode"] == .string("invalid_input")
          && $0.content.contains("Value at \(invalid.1) is not one of the allowed enum values.")
      })
      #expect(try await agent.toolEffect(sessionID: waiting.sessionID, callID: invalid.0) == nil)
    }
    #expect(await counter.value == 0)
    #expect(await scripts.value == 0)
    let approval = try #require(try await agent.pendingApproval(sessionID: waiting.sessionID))
    #expect(approval.toolCall.id == "review")
    let completed = try await agent.resolveApproval(sessionID: waiting.sessionID, requestID: approval.id,
      decision: .approved(reason: nil))
    #expect(completed.output == "mobile-observed")
    #expect(try await agent.toolEffect(sessionID: waiting.sessionID, callID: "review")?.status == .completed)
    #expect(await counter.value == 1)
    #expect(await scripts.value == 0)

    let requests = await client.recordedRequests()
    try #require(requests.count == 2)
    for request in requests {
      let system = try #require(request.messages.first { $0.role == .system })
      let heading = try #require(system.content.range(of: availabilityHeading))
      let hostFacts = String(system.content[heading.lowerBound...])
      #expect(hostFacts.components(separatedBy: availabilityHeading).count == 2)
      #expect(hostFacts.contains("Execution target at session start: mobile-app."))
      #expect(system.content == pinnedSystem.content)
      #expect(hostFacts.contains("desktop-doc (requires desktop-host)"))
      #expect(!hostFacts.contains("mobile-doc") && !hostFacts.contains("secret-reference"))
    }
    for call in [load, localLoad] {
      let stored = try #require(completed.snapshot.messages.first { $0.role == .tool && $0.toolCallID == call.id })
      let forwarded = try #require(requests[1].messages.first { $0.role == .tool && $0.toolCallID == call.id })
      #expect(stored.content == forwarded.content && !forwarded.content.contains(availabilityHeading))
      #expect(completed.snapshot.messages.filter { $0.role == .tool && $0.toolCallID == call.id }.count == 1)
    }
    await #expect(throws: AgentError.self) {
      _ = try await agent.resolveApproval(sessionID: waiting.sessionID, requestID: approval.id,
        decision: .approved(reason: nil))
    }
    #expect(try await agent.session(id: waiting.sessionID) == completed.snapshot)
    #expect(await client.recordedRequests().count == 2)
    #expect(await counter.value == 1)

    // Direct callers cannot fabricate a different local platform or take a targeted
    // managed binding around the normal approval path.
    let runtime = SkillRuntime(library: library, scriptRunner: runner, intentService: router)
    let context = ToolExecutionContext(sessionID: "direct", sessionDirectoryURL: root, sandboxRootURL: root)
    let offScope = SkillExecutionTarget.currentLocal == .mobileApp ? "desktop-doc" : "mobile-doc"
    let unavailable = try await runtime.runJS(skillName: offScope, scriptName: "index.html", dataJSONString: "{}",
      callID: "direct-script", context: context)
    #expect(unavailable.isError && unavailable.metadata["errorCode"] == .string("unsupported"))
    #expect(unavailable.metadata["requiredExecutionTarget"] != nil)
    await #expect(throws: AgentError.self) {
      _ = try await runtime.runIntent(intent: native, parametersJSON: "{}", callID: "direct-intent", context: context)
    }

    let directEffects = SnapshotCounter()
    let intentProbeBaseline = await secretChecks.value
    let untagged = SkillIntentHandler { _, _ in
      await directEffects.increment()
      return .text(callID: "fixture", toolName: "raw", content: "explicit-owner-observed")
    }
    let rawRouter = SkillIntentRouterService(handlers: [native: untagged, "fixture.raw": untagged])
    for service in [rawRouter as any SkillIntentService, SnapshotAlternateIntentService(router: rawRouter)] {
      let rawRuntime = SkillRuntime(library: library, scriptRunner: runner, intentService: service)
      do {
        _ = try await rawRuntime.runIntent(intent: native, parametersJSON: "{}",
          callID: "untagged-same-name", context: context)
        Issue.record("A targeted-only declaration reached an untagged handler.")
      } catch let failure as ToolPreflightFailure {
        #expect(failure.code == .permissionDenied)
        #expect(failure.cause == "A targeted skill intent requires a managed handler with the same execution target.")
        #expect(EffectFailureClassifier.certainty(for: failure) == .definiteFailure)
      }
    }
    #expect(await directEffects.value == 0)

    let rawRuntime = SkillRuntime(library: library, scriptRunner: runner, intentService: rawRouter)
    let unrelated = try await rawRuntime.runIntent(intent: "fixture.raw", parametersJSON: "{}",
      callID: "intentionally-untagged", context: context)
    #expect(unrelated.renderedContent == "explicit-owner-observed")
    #expect(await secretChecks.value == intentProbeBaseline)
    try await install("portable-intents", intents: [native])
    let neutralProbeBaseline = await secretChecks.value
    let alsoUntagged = try await rawRuntime.runIntent(intent: native, parametersJSON: "{}",
      callID: "explicit-neutral-declaration", context: context)
    #expect(alsoUntagged.renderedContent == "explicit-owner-observed")
    #expect(await secretChecks.value == neutralProbeBaseline)
    #expect(await directEffects.value == 2)
    #expect(await counter.value == 1)
    #expect(await scripts.value == 0)
  }

  @Test
  func missingOrTamperedExecutionSnapshotNeverAdoptsCurrentSettings() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let descriptor = ModelDescriptor(id: "model", providerID: "local", displayName: "Local",
      capabilities: .allKnown, contextWindowTokens: 100_000)
    let client = ScriptedModelClient(providerID: "local", modelDescriptor: descriptor, scriptedTurns: [ModelTurn(content: "first")])
    let registry = try ModelProviderRegistry([ClosureModelProviderConnector(
      descriptor: ModelProviderDescriptor(id: "local", displayName: "Local", kind: .onDevice),
      availability: { .available }, models: { [descriptor] }, acquireRuntime: { _ in .owned(try makeTestModelRuntime(client)) })])
    let manager = AgentManager(dataStore: .directory(root), providers: registry)
    _ = try await manager.createAgent(id: "primary", name: "Agent", provider: ModelProviderSelection(providerID: "local"))
    let run = try await manager.run(agentID: "primary", input: "first")
    let digest = try #require(run.snapshot.metadata[AgentManager.executionSnapshotMetadataKey]?.stringValue)
    let url = root.appendingPathComponent("agents/primary/runtime/managed-execution-snapshots/\(digest).json")
    let original = try Data(contentsOf: url)
    try Data("{}".utf8).write(to: url)
    await #expect(throws: ManagedAgentError.executionSnapshotUnavailable) {
      _ = try await manager.send(agentID: "primary", input: "tampered", to: run.sessionID)
    }
    try FileManager.default.removeItem(at: url)
    await #expect(throws: (any Error).self) {
      _ = try await manager.send(agentID: "primary", input: "missing", to: run.sessionID)
    }
    #expect(await client.recordedRequests().count == 1)
    #expect(try await manager.session(agentID: "primary", id: run.sessionID) == run.snapshot)
    try original.write(to: url)
  }

  @Test
  func rejectionEndsTheRequestWithoutAProviderOrTheRemovedTool() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let acquisitions = SnapshotCounter()
    let writes = SnapshotCounter()
    let call = ToolCall(id: "deny-1", name: "record.append", arguments: .object([:]))
    let descriptor = ModelDescriptor(id: "model", providerID: "local", displayName: "Local",
      capabilities: .allKnown, contextWindowTokens: 100_000)
    let client = ScriptedModelClient(providerID: "local", modelDescriptor: descriptor,
      scriptedTurns: [ModelTurn(content: "", toolCalls: [call])])
    func registry(_ availability: ModelProviderAvailability) throws -> ModelProviderRegistry {
      try ModelProviderRegistry([ClosureModelProviderConnector(
        descriptor: ModelProviderDescriptor(id: "local", displayName: "Local", kind: .onDevice),
        availability: { availability }, models: { [descriptor] }, acquireRuntime: { _ in
          await acquisitions.increment()
          return .owned(try makeTestModelRuntime(client))
        })])
    }
    let tool = AgentTool(name: call.name, description: "Append reviewed text.", approvalPolicy: .requireApproval) { _ in
      await writes.increment()
      return .null
    }
    let first = AgentManager(dataStore: .directory(root), providers: try registry(.available), tools: [tool], approval: .deferToHost)
    _ = try await first.createAgent(id: "primary", name: "Agent", provider: ModelProviderSelection(providerID: "local"))
    let waiting = try await first.run(agentID: "primary", input: "append")
    let request = try #require(try await first.pendingApproval(agentID: "primary", sessionID: waiting.sessionID))
    // A broken replacement catalog cannot prevent reading the existing receipt.
    let invalid = AgentManager(dataStore: .directory(root), providers: try registry(.unavailable("offline")),
                               tools: [tool, tool], approval: .deferToHost)
    await #expect(throws: (any Error).self) { try await invalid.availableTools(agentID: "primary") }
    #expect(try await invalid.pendingApproval(agentID: "primary", sessionID: waiting.sessionID) == request)
    let offline = AgentManager(dataStore: .directory(root), providers: try registry(.unavailable("offline")), approval: .deferToHost)
    #expect(try await offline.pendingApproval(agentID: "primary", sessionID: waiting.sessionID) == request)
    await #expect(throws: AgentError.self) {
      _ = try await offline.resolveApproval(agentID: "primary", sessionID: waiting.sessionID,
        requestID: request.id, decision: .approved(reason: nil), continueRunning: false)
    }
    #expect(try await offline.session(agentID: "primary", id: waiting.sessionID).waitState?.identifier == request.id)
    let denied = try await offline.resolveApproval(agentID: "primary", sessionID: waiting.sessionID,
      requestID: request.id, decision: .denied(reason: "User declined."), continueRunning: false)
    #expect(denied.status == .failed)
    #expect(denied.snapshot.failure?.code == "approval_denied")
    #expect(try await offline.pendingApproval(agentID: "primary", sessionID: waiting.sessionID) == nil)
    await #expect(throws: AgentError.self) {
      _ = try await offline.resolveApproval(agentID: "primary", sessionID: waiting.sessionID,
        requestID: request.id, decision: .denied(reason: "duplicate"), continueRunning: false)
    }
    #expect(await acquisitions.value == 1)
    #expect(await writes.value == 0)
    #expect(await client.recordedRequests().count == 1)
  }
}

private struct SnapshotDispatchObserver: RuntimeObserver {
  let sessionID: String
  let callID: String
  let onExecute: @Sendable () async -> Void

  func record(effectDecision event: ToolEffectDecisionEvent) async {
    guard event.sessionID == sessionID, event.callID == callID, event.decision == .execute else { return }
    await onExecute()
  }

  func record(toolExecutionDuration _: ToolExecutionDurationEvent) async {}
}

private actor SnapshotCounter {
  private(set) var value = 0
  func increment() { value += 1 }
}

private struct SnapshotSecretProbe: SkillSecretStore {
  let counter: SnapshotCounter

  func hasSecret(for skillName: String) async throws -> Bool {
    await counter.increment()
    return false
  }

  func readSecret(for skillName: String) async throws -> String? {
    throw AgentError.invariantViolation("This fixture does not expose secret data.")
  }

  func writeSecret(_ value: String, for skillName: String) async throws {
    throw AgentError.invariantViolation("This fixture does not accept secret writes.")
  }

  func deleteSecret(for skillName: String) async throws {
    throw AgentError.invariantViolation("This fixture does not accept secret deletes.")
  }
}

private struct SnapshotAlternateIntentService: SkillIntentService {
  let router: SkillIntentRouterService

  func execute(intent: String, parametersJSON: String, context: ToolExecutionContext) async throws -> ToolResult {
    try await router.execute(intent: intent, parametersJSON: parametersJSON, context: context)
  }
}

private struct SnapshotPureScriptRunner: SkillScriptRunner {
  let counter: SnapshotCounter
  var supported: Set<String> = ["local-doc"]

  var cancelOnProbe = false

  func supportsManagedScriptExecution(for skill: ManagedSkill) async -> Bool {
    if cancelOnProbe { withUnsafeCurrentTask { $0?.cancel() } }
    return supported.contains(skill.name)
  }

  func run(skill: ManagedSkill, scriptURL: URL, readAccessURL: URL?, inputJSON: String,
           secret: String?, context: ToolExecutionContext) async throws -> SkillScriptResponse {
    guard secret == nil,
          try String(contentsOf: scriptURL, encoding: .utf8) == "<html>synthetic-local-entry</html>"
    else { throw AgentError.invalidConfiguration("Unexpected synthetic script input.") }
    await counter.increment()
    return SkillScriptResponse(result: "script-observed")
  }
}
