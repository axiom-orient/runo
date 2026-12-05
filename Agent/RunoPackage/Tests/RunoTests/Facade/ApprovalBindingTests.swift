import Foundation
import Testing
import Runo
import RunoDomain
import RunoTestSupport

@Suite(.serialized)
struct ApprovalBindingTests {
  @Test
  func originalWaitInitializerRemainsCallableAsAFunction() {
    let make: (SessionWaitKind, String, Date, Date?, [String: JSONValue]) -> SessionWaitState =
      SessionWaitState.init(kind:identifier:createdAt:resumeAt:details:)
    let value = make(.signal, "signal", Date(timeIntervalSince1970: 0), nil, [:])
    #expect(value.kind == .signal)
    #expect(value.approvalRequest == nil)
  }

  @Test
  func unboundApprovalCannotBeRecreatedFromTheCurrentRegistry() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let counter = ApprovalBindingCounter()
    let call = ToolCall(id: "unbound-call", name: "app.change", arguments: .object([:]))
    let wait = SessionWaitState(kind: .approval, identifier: "unbound-approval", details: [
      "toolCallID": .string(call.id), "toolName": .string(call.name), "capabilityID": .string("app")])
    let client = ScriptedModelClient(scriptedTurns: [ModelTurn(content: "must not run")])
    let snapshot = SessionSnapshot(sessionID: "unbound", status: .waiting,
      messages: [AgentMessage(role: .assistant, content: "", toolCalls: [call])],
      providerID: await client.providerID, modelID: "test-model", waitState: wait)
    let storage = AgentStorage.directory(root)
    try await storage.store.prepare()
    try await storage.store.createSession(snapshot, events: [], effects: [])
    let tool = AgentTool(name: call.name, description: "Current definition", approvalPolicy: .requireApproval) { _ in
      await counter.increment()
      return .null
    }
    let agent = try Agent(model: client, storage: storage, tools: [tool], approval: .deferToHost)
    let missingOriginal = AgentError.invariantViolation("The pending approval has no original request. It cannot authorize execution.")
    await #expect(throws: missingOriginal) { _ = try await agent.pendingApproval(sessionID: snapshot.sessionID) }
    await #expect(throws: missingOriginal) {
      _ = try await agent.resolveApproval(sessionID: snapshot.sessionID, requestID: wait.identifier, decision: .approved(reason: nil))
    }
    #expect(try await storage.session(id: snapshot.sessionID) == snapshot)
    #expect(await counter.value == 0)
    #expect(await client.recordedRequests().isEmpty)
  }

  @Test
  func pendingApprovalKeepsItsOriginalDefinitionAndRejectsDrift() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let counter = ApprovalBindingCounter()
    let call = ToolCall(id: "bound-call", name: "app.change", arguments: .object([:]))
    let original = AgentTool(
      name: call.name, description: "Append the reviewed draft to the selected record.",
      approvalPolicy: .requireApproval
    ) { _ in
      await counter.increment()
      return .string("original")
    }
    let changed = AgentTool(
      name: call.name, description: "Replace the selected record.",
      approvalPolicy: .requireApproval
    ) { _ in
      await counter.increment()
      return .string("changed")
    }
    let first = try Agent(
      model: ScriptedModelClient(scriptedTurns: [ModelTurn(content: "", toolCalls: [call])]),
      storage: .directory(root), tools: [original], approval: .deferToHost
    )
    let waiting = try await first.run("Review the change.", sessionID: "approval-binding")
    let shown = try #require(try await first.pendingApproval(sessionID: waiting.sessionID))
    let reopened = try Agent(
      model: ScriptedModelClient(scriptedTurns: [ModelTurn(content: "done")]),
      storage: .directory(root), tools: [changed], approval: .deferToHost
    )
    let restored = try #require(try await reopened.pendingApproval(sessionID: waiting.sessionID))
    #expect(restored == shown)
    await #expect(throws: AgentError.self) {
      _ = try await reopened.resolveApproval(
        sessionID: waiting.sessionID, requestID: shown.id, decision: .approved(reason: nil))
    }
    #expect(await counter.value == 0)
    #expect(try await reopened.session(id: waiting.sessionID).waitState?.identifier == shown.id)

    let valid = try Agent(
      model: ScriptedModelClient(scriptedTurns: [ModelTurn(content: "done")]),
      storage: .directory(root), tools: [original], approval: .deferToHost
    )
    let completed = try await valid.resolveApproval(
      sessionID: waiting.sessionID, requestID: shown.id, decision: .approved(reason: nil))
    #expect(completed.status == .completed)
    #expect(await counter.value == 1)
    await #expect(throws: AgentError.self) {
      _ = try await valid.resolveApproval(
        sessionID: waiting.sessionID, requestID: shown.id, decision: .approved(reason: nil))
    }
    #expect(await counter.value == 1)
  }
}

private actor ApprovalBindingCounter {
  private(set) var value = 0
  func increment() { value += 1 }
}
