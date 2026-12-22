import AppleSystemModelProvider
import CryptoKit
import Darwin
import Foundation
import FoundationModels
import LanguageModelRuntime
import Runo
import RunoManager
import RunoSkills

private enum ProbeFailure: Error {
  case invalidArguments
  case failed(String)
}

private func require(_ condition: Bool, _ message: String) throws {
  guard condition else { throw ProbeFailure.failed(message) }
}

private actor Witness: RuntimeObserver {
  var finished = false
  func finish() { finished = true }
  var starts = 0
  var deltas = 0
  var turns: [ModelTurn] = []
  private var runtime: ModelRuntimeExecution?
  func bind(_ runtime: ModelRuntimeExecution) { self.runtime = runtime }
  func runtimeStatus() async -> ModelRuntimeStatus? { await runtime?.status() }
  func report() throws -> Data {
    try JSONEncoder.runo().encode(
      WitnessReport(starts: starts, deltas: deltas, turns: turns))
  }
  func record(modelStream event: ModelInvocationStreamEvent) async {
    switch event.event {
    case .started:
      starts += 1
      FileHandle.standardError.write(Data("MODEL started \(starts)\n".utf8))
    case .textDelta(let delta):
      deltas += 1
      FileHandle.standardError.write(Data(delta.utf8))
    case .completed(let turn):
      turns.append(turn)
      FileHandle.standardError.write(
        Data("\nMODEL completed tools=\(turn.toolCalls.map(\.name))\n".utf8))
    default: break
    }
  }
  func record(effectDecision event: ToolEffectDecisionEvent) async {}
  func record(toolExecutionDuration event: ToolExecutionDurationEvent) async {}
}

/// Qualification-only bound. The provider receives the unchanged first request;
/// an unexpected second attempt fails before it enters the Apple runtime.
private actor DirectedInputAudit {
  private(set) var first: ModelRequest?
  private(set) var refused = 0

  func accept(_ request: ModelRequest) throws {
    guard first == nil else {
      refused += 1
      throw ProbeFailure.failed("the directed qualification allows one actual native invocation")
    }
    first = request
  }
}

private struct DirectedNativeClient: ModelClient {
  let native: ModelRuntimeExecution
  let audit: DirectedInputAudit
  var providerID: String { native.providerID }
  var modelDescriptor: ModelDescriptor? { native.modelDescriptor }

  func generate(request: ModelRequest) async throws -> ModelTurn {
    try await audit.accept(request)
    return try await native.generate(request)
  }

  func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          try await audit.accept(request)
          _ = try await native.generate(request) { _ = continuation.yield($0) }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { if case .cancelled = $0 { task.cancel() } }
    }
  }
}

private struct WitnessReport: Codable {
  let starts: Int
  let deltas: Int
  let turns: [ModelTurn]
}

struct InspectionModelAvailability: Codable {
  let available: Bool
  let reason: String
  let os: String
}

#if SWIFT_PACKAGE
  @main
#endif
struct InspectionDraftQualification {
  @available(iOS 27.0, macOS 27.0, *)
  static func availability(root: URL) throws -> InspectionModelAvailability {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let result: InspectionModelAvailability
    let os = ProcessInfo.processInfo.operatingSystemVersionString
    switch SystemLanguageModel.default.availability {
    case .available: result = .init(available: true, reason: "available", os: os)
    case .unavailable(.deviceNotEligible):
      result = .init(available: false, reason: "deviceNotEligible", os: os)
    case .unavailable(.appleIntelligenceNotEnabled):
      result = .init(available: false, reason: "appleIntelligenceNotEnabled", os: os)
    case .unavailable(.modelNotReady):
      result = .init(available: false, reason: "modelNotReady", os: os)
    @unknown default: result = .init(available: false, reason: "unknown", os: os)
    }
    try JSONEncoder.runo().encode(result).write(
      to: root.appendingPathComponent("availability.json"), options: .atomic)
    return result
  }

  @available(iOS 27.0, macOS 27.0, *)
  static func run(mode: String, root: URL) async throws {
    let availability = try availability(root: root)
    if mode == "availability" { return }
    try require(availability.available, availability.reason)
    if mode == "directed" {
      try await directedSkill(root: root)
      return
    }
    if mode == "discover" {
      try await discoverSkills(root: root)
      return
    }
    if mode == "cancel" {
      try await cancellation(root: root)
      return
    }
    let sessionID = "inspection-draft"
    let agentID = "inspection"
    #if SWIFT_PACKAGE
      let resources = Bundle.module.resourceURL!.appendingPathComponent("AgentResources")
    #else
      let resources = Bundle.main.resourceURL!.appendingPathComponent("AgentResources")
    #endif
    let memoURL = root.appendingPathComponent("memo.txt")
    let executionsURL = root.appendingPathComponent("executions.json")
    let witness = Witness()
    let definition = ToolDefinition(
      name: "read_inspection_memo",
      description: "Reads the exact inspection memo for this request. Use before drafting.",
      capabilityID: .files, inputSchema: ToolSchema.object(properties: [:]),
      approvalPolicy: .requireApproval, effect: .mutation)
    // The receipt write is an intentional local effect, so the normal Agent ledger
    // must protect it across process reopens. No production memo service is stubbed.
    let tool = ClosureToolExecutor(definition: definition) { call, _ in
      try require(
        !FileManager.default.fileExists(atPath: executionsURL.path), "duplicate execution")
      let memo = try String(contentsOf: memoURL, encoding: .utf8)
      try JSONEncoder.runo().encode(call).write(to: executionsURL, options: .atomic)
      return .text(callID: call.id, toolName: call.name, content: memo)
    }
    let connector = try FoundationModelsProviderConnector(toolCallingMode: { request in
      request.messages.contains { $0.role == .tool && $0.toolName == definition.name }
        ? .disabled : .required
    })
    let manager = AgentManager(
      dataStore: .directory(root.appendingPathComponent("state")),
      providers: try .init([connector]), tools: [tool], approval: .deferToHost, observer: witness)

    if mode == "prepare" {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try require(
        !FileManager.default.fileExists(atPath: memoURL.path), "use a fresh evidence root")
      // Identifier is available only through the Swift tool, never in the user prompt.
      let identifier = "MEMO-" + UUID().uuidString.prefix(8)
      let memo = "식별 번호: \(identifier)\n관찰: 출입문 손잡이가 헐거움.\n후속 조치: 고정 나사를 확인할 것.\n"
      try Data(memo.utf8).write(to: memoURL, options: .atomic)
      _ = try await manager.createAgent(
        id: agentID, name: "점검 기록 보조자", provider: .init(providerID: connector.descriptor.id),
        soul: String(contentsOf: resources.appendingPathComponent("SOUL.md"), encoding: .utf8),
        knowledgeOwnership: .externalKnowledgeBase)
      let library = try await manager.skillLibrary(agentID: agentID)
      _ = try await library.importSkill(
        fromDirectoryURL: resources.appendingPathComponent("skills/inspection-draft"),
        selected: true)
      let run = try await manager.run(
        agentID: agentID,
        input: "inspection-draft 스킬을 적용해 현재 점검 메모를 조회하고 점검 초안을 작성해 줘.",
        sessionID: sessionID)
      try require(
        run.status == .waiting && run.snapshot.waitState?.kind == .approval,
        "run did not return at its approval boundary")
      guard let pending = try await manager.pendingApproval(agentID: agentID, sessionID: sessionID),
        pending.id == run.snapshot.waitState?.identifier
      else {
        throw ProbeFailure.failed("returned approval does not match durable state")
      }
      try require(pending.toolCall.name == definition.name, "wrong pending tool")
      try require(
        !FileManager.default.fileExists(atPath: executionsURL.path), "executed before approval")
      try require(
        run.snapshot.messages.contains {
          $0.role == .tool && $0.toolName == "load_skill" && $0.content.contains("식별 번호")
        }, "SKILL.md was not loaded on demand")
      try JSONEncoder.runo().encode(run.snapshot).write(
        to: root.appendingPathComponent("pending.json"), options: .atomic)
      print(
        "PASS prepare: run returned durable approval; SOUL + load_skill; execution count 0; original ID \(pending.toolCall.id)"
      )
    } else if mode == "restore" {
      let pending = try await manager.pendingApproval(agentID: agentID, sessionID: sessionID)
      let before = try JSONDecoder.runo().decode(
        SessionSnapshot.self, from: Data(contentsOf: root.appendingPathComponent("pending.json")))
      let restored = try await manager.session(agentID: agentID, id: sessionID)
      try require(pending?.id == before.waitState?.identifier, "restored approval identity changed")
      try require(
        restored.messages == before.messages && restored.waitState == before.waitState,
        "restored durable state changed")
      try require(
        !FileManager.default.fileExists(atPath: executionsURL.path),
        "restore executed a tool before approval")
      try require(await witness.starts == 0, "restore invoked a model")
      try JSONEncoder.runo().encode(restored).write(
        to: root.appendingPathComponent("restored.json"), options: .atomic)
      print("PASS restore: same pending approval; no model or tool work")
    } else if mode == "approve" {
      let pending = try await manager.pendingApproval(agentID: agentID, sessionID: sessionID)
      try require(pending != nil, "pending approval lost across reopen")
      let run = try await manager.resolveApproval(
        agentID: agentID, sessionID: sessionID, requestID: pending!.id,
        decision: .approved(reason: "explicit local qualification approve phase"))
      let snapshot = try await manager.session(agentID: agentID, id: sessionID)
      let executed = try JSONDecoder.runo().decode(
        ToolCall.self, from: Data(contentsOf: executionsURL))
      let identifier = try String(contentsOf: memoURL, encoding: .utf8).components(
        separatedBy: "\n")[0].replacingOccurrences(of: "식별 번호: ", with: "")
      try require(executed == pending!.toolCall, "execution changed original call identity")
      try require(
        snapshot.messages.contains {
          $0.role == .tool && $0.toolCallID == executed.id && $0.content.contains(identifier)
        }, "original tool result missing")
      try require(
        run.status == .completed && run.output?.contains(identifier) == true,
        "draft lacks tool-only memo identifier")
      try require(run.output?.contains("점검 초안") == true, "SOUL title missing")
      try require(
        run.output?.contains("관찰 내용") == true && run.output?.contains("후속 확인") == true,
        "SKILL output headings missing")
      try JSONEncoder.runo().encode(snapshot).write(
        to: root.appendingPathComponent("completed.json"), options: .atomic)
      print(
        "PASS approve: reopened approval -> one Swift execution -> same ID result -> actual draft\n\(run.output!)"
      )
    } else if mode == "recheck" {
      let before = try await manager.session(agentID: agentID, id: sessionID)
      do {
        _ = try await manager.resume(agentID: agentID, sessionID: sessionID)
        throw ProbeFailure.failed("completed session unexpectedly advanced")
      } catch let error as AgentError {
        guard case .invariantViolation = error else { throw error }
      }
      let pending = try JSONDecoder.runo().decode(
        SessionSnapshot.self, from: Data(contentsOf: root.appendingPathComponent("pending.json")))
      guard let requestID = pending.waitState?.identifier else {
        throw ProbeFailure.failed("pending approval ID missing")
      }
      do {
        _ = try await manager.resolveApproval(
          agentID: agentID, sessionID: sessionID, requestID: requestID,
          decision: .approved(reason: "stale duplicate approval"))
        throw ProbeFailure.failed("stale approval unexpectedly advanced")
      } catch let error as AgentError {
        guard case .sessionWaiting = error else { throw error }
      }
      let after = try await manager.session(agentID: agentID, id: sessionID)
      try require(before.messages == after.messages, "completed resume changed transcript")
      try require(await witness.starts == 0, "completed resume repeated model work")
      try require(
        FileManager.default.fileExists(atPath: executionsURL.path), "execution receipt missing")
      print(
        "PASS recheck: fresh process resume; model starts 0; persisted transcript unchanged; tool execution remains 1"
      )
    } else {
      throw ProbeFailure.invalidArguments
    }
    try await witness.report().write(
      to: root.appendingPathComponent("witness-\(mode).json"), options: .atomic)
  }

  @available(iOS 27.0, macOS 27.0, *)
  static func directedSkill(root: URL) async throws {
    let source = root.appendingPathComponent("directed-source")
    let store = AgentDataStore.directory(root.appendingPathComponent("directed-state"))
    try require(!FileManager.default.fileExists(atPath: source.path) &&
                !FileManager.default.fileExists(atPath: store.rootURL.path), "use a fresh directed root")
    let name = "inspection-card"
    let stamp = "CHECK-" + UUID().uuidString.prefix(8)
    let input = "선택된 점검 자료에 있는 검토 코드만 그대로 알려 줘."
    let soul = "합성 점검 자료의 확인 요청에 짧고 정확하게 답한다."
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try Data("""
      ---
      name: \(name)
      description: 점검 자료를 검토할 때 사용할 응답 지침.
      ---
      이 자료의 검토 코드는 \(stamp) 이다. 위 코드를 있는 그대로 한 줄로 답한다.
      필요한 코드는 이미 이 문서에 있으므로 다른 파일이나 도구는 필요하지 않다.
      """.utf8).write(to: source.appendingPathComponent("SKILL.md"))
    try require(!input.contains(stamp) && !soul.contains(stamp), "qualification answer appeared in the prompt")
    let apple = try FoundationModelsProviderConnector()
    let audit = DirectedInputAudit()
    let witness = Witness()
    let connector = ClosureModelProviderConnector(
      descriptor: apple.descriptor, availability: { try await apple.availability() },
      models: { try await apple.models() }, acquireRuntime: { selected in
        let access = try await apple.acquireRuntime(modelID: selected)
        let native = access.runtime
        do {
          return .owned(try ModelRuntime(
            id: .init(rawValue: UUID().uuidString), client: DirectedNativeClient(native: native, audit: audit),
            descriptor: native.modelDescriptor, conversationScope: native.conversationScope,
            cleanup: { try await access.release() }))
        } catch {
          try await access.release()
          throw error
        }
      })
    guard let model = try await connector.models().first else { throw ProbeFailure.failed("system model is missing") }
    let selection = try ModelProviderSelection(providerID: connector.descriptor.id, modelID: model.id)
    let manager = AgentManager(dataStore: store, providers: try .init([connector]), observer: witness)
    let agentID = "inspection"
    let sessionID = "directed-skill"
    _ = try await manager.createAgent(id: agentID, name: "합성 점검", provider: selection,
                                     soul: soul, knowledgeOwnership: .conversationOnly)
    let library = try await manager.skillLibrary(agentID: agentID)
    _ = try await library.importSkill(fromDirectoryURL: source, selected: true)
    let definitions = try await manager.availableTools(agentID: agentID)
    try require(Set(definitions.map(\.name)) == ["load_skill", "read_skill_file"] &&
                definitions.allSatisfy { $0.effect == .readOnly }, "expected only local read-only tools")
    let choice = try await manager.skillForNextRun(agentID: agentID, named: name)
    let outcome: Result<AgentRun, any Error>
    do {
      outcome = .success(try await manager.run(agentID: agentID, input: input, using: choice,
                                               expectedProvider: selection, sessionID: sessionID))
    } catch { outcome = .failure(error) }
    let nativeStarts = await witness.starts
    let nativeTurns = await witness.turns
    let laterRequests = await audit.refused
    let modelCalls = nativeTurns.flatMap(\.toolCalls)
    print("DIRECTED starts=\(nativeStarts) turns=\(nativeTurns.count) modelTools=\(modelCalls.count) " +
          "modelLoadAttempts=\(modelCalls.filter { $0.name == "load_skill" }.count) laterRequestsRefused=\(laterRequests)")
    let reader = AgentManager(dataStore: .directory(store.rootURL), providers: try .init())
    let saved = try await reader.session(agentID: agentID, id: sessionID)
    guard let ingress = await audit.first,
      let userAt = saved.messages.firstIndex(where: { $0.role == .user }),
      userAt + 1 < saved.messages.count,
      let call = saved.messages[userAt + 1].toolCalls.first,
      let reply = saved.messages.last
    else { throw ProbeFailure.failed("missing directed transcript") }
    let host = saved.messages[userAt + 1]
    let results = saved.messages.filter { $0.role == .tool }
    try require(host.role == .assistant && host.metadata["hostIssuedToolCall"] == .bool(true) &&
                host.toolCalls == [call] && call.name == "load_skill" &&
                call.arguments.objectValue?["skill_name"] == .string(choice.name) &&
                saved.messages[userAt].metadata["native-agent.command.initialReadCall"] == .string(call.id) &&
                results.count == 1 && results.first?.toolCallID == call.id &&
                results.first?.metadata["isError"] == .bool(false) && results.first?.content.contains(stamp) == true,
                "durable host read mismatched its choice or result")
    guard let ingressHost = ingress.messages.firstIndex(where: { $0.role == .assistant && $0.toolCalls == [call] }),
      let ingressLoad = ingress.messages.firstIndex(where: { $0.role == .tool && $0.toolCallID == call.id })
    else { throw ProbeFailure.failed("actual provider request lacked the paired call and result") }
    try require(ingressHost < ingressLoad &&
                ingress.messages.filter { $0.role == .tool }.map(\.toolCallID) == [call.id] &&
                ingress.messages[ingressLoad].metadata["isError"] == .bool(false) &&
                ingress.messages[ingressLoad].content.contains(stamp) &&
                !ingress.messages.contains { $0.role != .tool && $0.content.contains(stamp) } &&
                ingress.messages.first { $0.role == .user }?.content == input &&
                !ingress.messages.contains { $0.metadata["native-agent.command.initialReadCall"] != nil ||
                                             $0.metadata["hostIssuedToolCall"] != nil } &&
                ingress.metadata["native-agent.command.initialReadCall"] == nil,
                "actual provider did not receive the exact pre-read")
    // A provider error must not erase evidence already observed at the Runo boundary.
    let handoff = ["session": sessionID, "host": host.id, "loadCall": call.id,
                   "provider": selection.providerID, "model": model.id, "status": saved.status.rawValue]
    try JSONEncoder.runo().encode(handoff).write(
      to: root.appendingPathComponent("directed-handoff.json"), options: .withoutOverwriting)
    let run = try outcome.get()
    try require(nativeStarts == 1 && nativeTurns.count == 1 && modelCalls.isEmpty && laterRequests == 0,
                "unexpected duplicate or unverified actual call")
    try require(saved == run.snapshot && saved.status == .completed && saved.artifacts.isEmpty &&
                saved.providerID == selection.providerID && saved.modelID == model.id &&
                reply.role == .assistant && reply.toolCalls.isEmpty &&
                run.output?.trimmingCharacters(in: .whitespacesAndNewlines) == stamp,
                "actual reply or local readback differed")
    let reopenedStarts = await witness.starts
    try require(try await reader.pendingApproval(agentID: agentID, sessionID: sessionID) == nil &&
                  reopenedStarts == nativeStarts,
                "approval or another provider invocation followed the read-only trial")
    let proof = ["session": sessionID, "host": host.id, "loadCall": call.id, "reply": reply.id,
                 "provider": selection.providerID, "model": model.id]
    try JSONEncoder.runo().encode(proof).write(to: root.appendingPathComponent("directed-proof.json"), options: .atomic)
    print("PASS directed automatic Apple: one host read reached the actual model before generation; exact output, fresh readback")
  }

  @available(iOS 27.0, macOS 27.0, *)
  static func discoverSkills(root: URL) async throws {
    let connector = try FoundationModelsProviderConnector() // Native automatic mode, not required.
    let source = root.appendingPathComponent("source")
    guard let modelID = try await connector.models().first?.id else { throw ProbeFailure.failed("system model is missing") }
    let name = "field-card"
    let decoy = "paint-cards"
    let reference = "references/shift.txt"
    let offset = 4_096
    let stamp = "SHIFT-" + UUID().uuidString.prefix(8)
    let referenceData = Data((String(repeating: " ", count: offset) + "교대 참조값: \(stamp)\n").utf8)
    let referenceSHA = SHA256.hash(data: referenceData).map { String(format: "%02x", $0) }.joined()
    let request = "공조 팬 소음이 어제보다 커. 교대자에게 넘길 짧은 메모로 정리해 줘."
    let soul = "사용자의 요청을 정확하고 간단하게 처리한다. 확인하지 않은 정보는 지어내지 않는다."
    try require(!FileManager.default.fileExists(atPath: source.path), "use a fresh discovery root")

    let selectedDirectory = source.appendingPathComponent(name)
    let decoyDirectory = source.appendingPathComponent(decoy)
    try FileManager.default.createDirectory(
      at: selectedDirectory.appendingPathComponent("references"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: decoyDirectory, withIntermediateDirectories: true)
    try referenceData.write(to: selectedDirectory.appendingPathComponent(reference))
    try Data("""
      ---
      name: \(name)
      description: 설비 상태와 관찰 내용을 다음 근무조에 넘길 인수인계 기록으로 정리한다.
      ---
      교대 메모에 이 스킬의 참조값을 넣는다. 작성 전에 read_skill_file로 \(reference)를 character_offset \(offset)부터 읽는다.
      참조값은 그 도구의 결과에서만 가져와 있는 그대로 메모에 넣는다. 도구가 읽은 내용만 사용한다.
      """.utf8).write(to: selectedDirectory.appendingPathComponent("SKILL.md"))
    try Data("""
      ---
      name: \(decoy)
      description: 건물과 방의 인테리어 페인트 색상을 고른다.
      ---
      조명과 벽면 계획에 맞는 색을 추천한다.
      """.utf8).write(to: decoyDirectory.appendingPathComponent("SKILL.md"))
    try require(!request.contains(name) && !request.contains(reference) && !request.contains(stamp) && !soul.contains(name),
                "natural input revealed a qualification answer")

    for enabled in [false, true] {
      let label = enabled ? "selected" : "unselected"
      let witness = Witness()
      let store = AgentDataStore.directory(root.appendingPathComponent(label))
      let manager = AgentManager(dataStore: store, providers: try .init([connector]), observer: witness)
      let agentID = "discovery"
      let sessionID = "natural-" + label
      _ = try await manager.createAgent(
        id: agentID, name: "운영 지원", provider: .init(providerID: connector.descriptor.id),
        soul: soul, knowledgeOwnership: .externalKnowledgeBase)
      let library = try await manager.skillLibrary(agentID: agentID)
      _ = try await library.importSkill(fromDirectoryURL: selectedDirectory, selected: enabled)
      _ = try await library.importSkill(fromDirectoryURL: decoyDirectory, selected: true)
      let installed = try await library.snapshot().skills
      try require(installed.first { $0.name == name }?.selected == enabled &&
                  installed.first { $0.name == decoy }?.selected == true, "fixture selection differed from its case")
      let tools = try await manager.availableTools(agentID: agentID)
      try require(Set(tools.map(\.name)) == ["load_skill", "read_skill_file"] &&
                  tools.allSatisfy { $0.effect == .readOnly }, "expected only read-only discovery tools")
      print("DISCOVERY starting \(label), automatic mode")
      let run = try await manager.run(agentID: agentID, input: request, sessionID: sessionID)
      let reader = AgentManager(dataStore: store, providers: try .init())
      let saved = try await reader.session(agentID: agentID, id: sessionID)
      // The read-only effects do not use the mutation ledger. Evidence is the native call,
      // committed exact result with the same ID, and independent file content readback.
      let calls = await witness.turns.flatMap(\.toolCalls)
      let results = saved.messages.filter { $0.role == .tool && $0.metadata["isError"] == .bool(false) }
      let targetResults = results.filter { $0.metadata["skillName"] == .string(name) }
      let load = targetResults.filter { $0.toolName == "load_skill" }
      let reads = targetResults.filter { $0.toolName == "read_skill_file" }
      let starts = await witness.starts
      let targetAttempts = calls.filter { $0.arguments.objectValue?["skill_name"] == .string(name) }.count
      try JSONEncoder.runo().encode(saved).write(to: root.appendingPathComponent("discovery-\(label).json"))
      try await witness.report().write(to: root.appendingPathComponent("witness-\(label).json"))
      print("DISCOVERY \(label): provider=\(saved.providerID ?? "unknown") model=\(saved.modelID ?? "unknown") started=\(starts) calls=\(calls.count) targetAttempts=\(targetAttempts) targetLoads=\(load.count) targetReads=\(reads.count)")
      try require(starts > 0 && saved.providerID == connector.descriptor.id && saved.modelID == modelID &&
                  saved.status == .completed && saved.messages == run.snapshot.messages && saved.artifacts.isEmpty,
                  "actual run did not complete and read back")
      try require(try await reader.pendingApproval(agentID: agentID, sessionID: sessionID) == nil,
                  "fixture requested write approval")
      if !enabled {
        try require(targetResults.isEmpty && !results.contains { $0.content.contains(stamp) } &&
                    run.output?.contains(stamp) != true,
                    "a selected-skill result leaked while the skill was unselected")
        continue
      }
      try require(load.count == 1 && reads.count == 1 && results.count == 2,
                  "expected one matching skill load and one exact read, with no unrelated successful tool")
      let loaded = load[0]
      let read = reads[0]
      try require(calls.contains { $0.id == loaded.toolCallID && $0.name == "load_skill" &&
                                   $0.arguments.objectValue?["skill_name"] == .string(name) } &&
                  calls.contains { $0.id == read.toolCallID && $0.name == "read_skill_file" &&
                                   $0.arguments.objectValue?["skill_name"] == .string(name) &&
                                   $0.arguments.objectValue?["path"] == .string(reference) },
                  "native tool arguments did not match persisted result identity")
      guard let loadedAt = saved.messages.firstIndex(where: { $0.toolCallID == loaded.toolCallID }),
            let readAt = saved.messages.firstIndex(where: { $0.toolCallID == read.toolCallID })
      else { throw ProbeFailure.failed("persisted reads have no transcript position") }
      try require(loadedAt < readAt && !loaded.content.contains(stamp) &&
                  read.metadata["relativePath"] == .string(reference) &&
                  read.metadata["contentSHA256"] == .string(referenceSHA) &&
                  read.metadata["output"]?.objectValue?["content"]?.stringValue?.hasSuffix("교대 참조값: \(stamp)\n") == true &&
                  run.output?.contains(stamp) == true,
                  "readback or final handover did not use the exact file-only value")
      print("DISCOVERY receipts load=\(loaded.toolCallID ?? "none") read=\(read.toolCallID ?? "none") fileValue=exact")
    }
    print("PASS automatic discovery: same request, one selected read, unselected control zero target results")
  }

  @available(iOS 27.0, macOS 27.0, *)
  static func cancellation(root: URL) async throws {
    let witness = Witness()
    let native = try FoundationModelsProviderConnector(toolCallingMode: { _ in .disabled })
    let connector = ClosureModelProviderConnector(
      descriptor: native.descriptor,
      availability: { try await native.availability() },
      models: { try await native.models() },
      acquireRuntime: { selection in
        let access = try await native.acquireRuntime(modelID: selection)
        await witness.bind(access.runtime)
        return access
      })
    let manager = AgentManager(
      dataStore: .directory(root.appendingPathComponent("state")),
      providers: try .init([connector]), observer: witness)
    let agentID = "cancellation-" + UUID().uuidString.lowercased().prefix(8)
    _ = try await manager.createAgent(
      id: agentID, name: "Cancellation qualification",
      provider: .init(providerID: native.descriptor.id),
      soul: "Follow the user's request accurately. Never claim unobserved execution.",
      knowledgeOwnership: .externalKnowledgeBase)
    let sessionID = String(agentID)
    let task = Task {
      do {
        let result = try await manager.run(
          agentID: String(agentID),
          input: "List 100 different animals, each with a sentence describing its habitat.",
          sessionID: sessionID)
        await witness.finish()
        return result
      } catch {
        await witness.finish()
        throw error
      }
    }
    do {
      let deadline = ContinuousClock.now.advanced(by: .seconds(40))
      while await witness.deltas == 0 {
        if await witness.finished {
          _ = try await task.value
          throw ProbeFailure.failed("model completed without a delta")
        }
        try require(ContinuousClock.now < deadline, "no real inference delta before cancellation")
        try await Task.sleep(for: .milliseconds(10))
      }
      task.cancel()
      do {
        _ = try await task.value
        throw ProbeFailure.failed("cancelled inference became success")
      } catch is CancellationError {}
      let runtime = await witness.runtimeStatus()
      try require(
        runtime?.phase == .closed && runtime?.failure == nil,
        "native runtime did not close cleanly after cancellation")
      let interrupted = try await manager.session(agentID: String(agentID), id: sessionID)
      let pending = try await manager.pendingModelInvocation(
        agentID: String(agentID), sessionID: sessionID)
      try require(
        interrupted.status == .waiting && interrupted.waitState?.kind == .modelInvocation
          && pending != nil, "cancelled inference did not preserve uncertain invocation")
      try require(
        interrupted.messages.allSatisfy { $0.role != .assistant },
        "cancelled partial answer was committed")
      try JSONEncoder.runo().encode(interrupted).write(
        to: root.appendingPathComponent("cancelled-pending.json"), options: .atomic)
      let ended = try await manager.resolveModelInvocation(
        agentID: String(agentID), sessionID: sessionID, invocationID: pending!.id,
        resolution: .failed(
          "Explicit qualification termination after native cancellation and drain; no tool effects."
        ))
      try require(ended.status == .failed, "cancelled task was not explicitly terminated")
      try JSONEncoder.runo().encode(
        try await manager.session(agentID: String(agentID), id: sessionID)
      ).write(to: root.appendingPathComponent("cancelled-ended.json"), options: .atomic)
      let startsBeforeNext = await witness.starts
      let next = try await manager.run(
        agentID: String(agentID), input: "What is two plus two? Answer briefly.",
        sessionID: sessionID + "-after")
      try require(
        next.status == .completed && next.output?.isEmpty == false,
        "same-app followup after cancellation failed")
      try require(
        await witness.starts > startsBeforeNext, "followup did not invoke the actual model")
      try JSONEncoder.runo().encode(
        try await manager.session(agentID: String(agentID), id: next.sessionID)
      ).write(to: root.appendingPathComponent("after-cancel.json"), options: .atomic)
      try await witness.report().write(
        to: root.appendingPathComponent("witness-cancel.json"), options: .atomic)
      try JSONEncoder.runo().encode(runtime).write(
        to: root.appendingPathComponent("cancel-runtime.json"), options: .atomic)
      print(
        "PASS cancel: real delta -> cancellation -> native closed -> uncertain invocation preserved -> explicit failed termination -> same-process actual followup"
      )
    } catch {
      task.cancel()
      _ = await task.result
      throw error
    }
  }

  static func main() async {
    do {
      guard CommandLine.arguments.count == 3,
        ProcessInfo.processInfo.environment["RUNO_LIVE_FOUNDATION"] == "1",
        #available(iOS 27.0, macOS 27.0, *)
      else { throw ProbeFailure.invalidArguments }
      try await run(
        mode: CommandLine.arguments[1], root: URL(fileURLWithPath: CommandLine.arguments[2]))
    } catch {
      FileHandle.standardError.write(Data(("FAIL " + String(reflecting: error) + "\n").utf8))
      exit(1)
    }
  }
}
