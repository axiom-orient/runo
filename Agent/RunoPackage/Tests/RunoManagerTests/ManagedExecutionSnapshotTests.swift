import Foundation
import Testing
import Runo
import RunoDomain
@testable import RunoManager
import LanguageModelCore
import LanguageModelRuntime
import RunoTestSupport

@Suite(.serialized)
struct ManagedExecutionSnapshotTests {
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

private actor SnapshotCounter {
  private(set) var value = 0
  func increment() { value += 1 }
}
