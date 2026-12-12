import AppleSystemModelProvider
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
  var runtime: ModelRuntime?
  func bind(_ runtime: ModelRuntime) { self.runtime = runtime }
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
