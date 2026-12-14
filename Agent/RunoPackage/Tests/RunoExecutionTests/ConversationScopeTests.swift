import Foundation
import RunoTestSupport
import Testing

@testable import RunoDomain
@testable import RunoExecution
@testable import RunoStore
@testable import RunoTools

private let key = "native-agent.conversationScope"

private struct PrivatePrompt: PromptAugmentor {
  func augmentSystemPrompt(_ request: PromptAugmentationRequest) async throws -> String? {
    #expect(request.metadata[key] == nil)
    return "Answer the current question."
  }
}

private func coordinator(
  _ store: ApplicationSupportSessionStore, _ client: ScriptedModelClient, _ scope: UUID?,
  tools: [any ToolPack] = []
) throws -> SessionCoordinator {
  try SessionCoordinator(
    modelRuntime: makeTestModelRuntime(client, conversationScope: scope),
    approvalRouter: HostApprovalRouter(), runtimeStore: store, toolPacks: tools,
    promptAugmentor: PrivatePrompt(), turnPromptAugmentor: PrivatePrompt())
}

struct ConversationScopeTests {
  @Test func fabricatedContinuationCannotAdvanceAWaitingSession() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ApplicationSupportSessionStore(rootURL: root)
    let client = ScriptedModelClient()
    let session = try coordinator(store, client, UUID())
    let forged = [TurnOrigin.syntheticRequestKey: JSONValue.bool(true)]
    await #expect(throws: AgentError.self) {
      try await session.startSession(userPrompt: "bad", requestMetadata: forged)
    }
    #expect(await client.recordedRequests().isEmpty)
    let original = try await session.startSession(userPrompt: "original")
    let fork = try await session.forkCommand(sessionID: original.sessionID,
      throughMessageIndex: original.messages.count, newSessionID: "copy",
      identity: .init(operationID: "branch", expectedRevision: original.revision), title: nil, metadata: [:])
    let waiting = try await session.waitForSignal(sessionID: fork.sessionID, identifier: "ready")
    await #expect(throws: AgentError.self) {
      try await session.resumeSignalWait(sessionID: fork.sessionID, identifier: "ready",
                                         userPrompt: "bad", requestMetadata: forged)
    }
    #expect(try await session.loadSession(sessionID: fork.sessionID) == waiting)
    #expect(await client.recordedRequests().count == 1)
    let finished = try await session.resumeSignalWait(sessionID: fork.sessionID, identifier: "ready",
                                                     userPrompt: "verified")
    #expect(finished.status == .completed)
    let requests = await client.recordedRequests()
    #expect(requests.count == 2)
    #expect(requests.last?.messages.last?.content == "verified")
  }

  @Test func freshRuntimeCannotSilentlyAdoptAnExistingTranscript() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ApplicationSupportSessionStore(rootURL: root)
    let a = UUID()
    let b = UUID()
    let client = ScriptedModelClient()
    let first = try await coordinator(store, client, a).startSession(
      userPrompt: "first", metadata: [key: .string(b.uuidString)],
      requestMetadata: [key: .string(b.uuidString)])
    let next = try await coordinator(store, client, a).continueSession(
      sessionID: first.sessionID, userPrompt: "second",
      requestMetadata: [key: .string(b.uuidString)])
    #expect(next.metadata[key] == .string(a.uuidString))
    for request in await client.recordedRequests() {
      #expect(request.metadata[key] == nil)
      #expect(request.messages.allSatisfy { $0.metadata[key] == nil })
    }

    let other = ScriptedModelClient()
    let changed = try coordinator(store, other, b)
    for target in [changed, try coordinator(store, other, nil)] {
      await #expect(throws: AgentError.self) {
        try await target.continueSession(
          sessionID: first.sessionID, userPrompt: "third",
          requestMetadata: [key: .string(b.uuidString)])
      }
    }
    let loaded = try await changed.loadSession(sessionID: first.sessionID)
    #expect(loaded.revision == next.revision)
    #expect(await other.recordedRequests().isEmpty)
    _ = try await changed.transitionProvider(
      sessionID: first.sessionID, providerID: client.providerID, modelID: "test-model",
      requestedModelID: nil,
      identity: .init(operationID: "switch", expectedRevision: loaded.revision))
    #expect(await other.recordedRequests().isEmpty)
    _ = try await changed.continueSession(sessionID: first.sessionID, userPrompt: "third")
    #expect(await other.recordedRequests().count == 1)
  }

  @Test func branchInheritsSourceAndMissingScopeCannotBeClaimed() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ApplicationSupportSessionStore(rootURL: root)
    let a = UUID()
    let b = UUID()
    let client = ScriptedModelClient()
    let source = try coordinator(store, client, a)
    let session = try await source.startSession(userPrompt: "private")
    _ = try await source.forkCommand(
      sessionID: session.sessionID, throughMessageIndex: 2, newSessionID: "copy",
      identity: .init(operationID: "branch", expectedRevision: session.revision), title: nil,
      metadata: [key: .string(b.uuidString)])
    let other = ScriptedModelClient()
    let changed = try coordinator(store, other, b)
    await #expect(throws: AgentError.self) { try await changed.run(sessionID: "copy") }
    #expect(try await source.run(sessionID: "copy").status == .completed)
    let unscoped = try await coordinator(store, client, nil).startSession(userPrompt: "old")
    await #expect(throws: AgentError.self) {
      try await changed.continueSession(sessionID: unscoped.sessionID, userPrompt: "new")
    }
    #expect(await other.recordedRequests().isEmpty)
  }

  @Test(arguments: [true, false])
  func decisionSurvivesAccountChangeWithoutSendingTheResultElsewhere(approved: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ApplicationSupportSessionStore(rootURL: root)
    let scope = UUID()
    let call = ToolCall(
      id: "write", name: "files.writeText", arguments: ["path": "test.txt", "content": "test"])
    let client = ScriptedModelClient(scriptedTurns: [
      ModelTurn(content: "write", toolCalls: [call]), ModelTurn(content: "received"),
    ])
    let sandbox = root.appendingPathComponent("test-files", isDirectory: true)
    try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    let pack = FilesToolPack(rootURL: sandbox)
    let source = try coordinator(store, client, scope, tools: [pack])
    let session = try await source.startSession(userPrompt: "write")
    let other = ScriptedModelClient()
    let changed = try coordinator(store, other, UUID(), tools: [pack])
    let approval = try #require(
      try await changed.pendingApprovalRequest(sessionID: session.sessionID))
    await #expect(throws: AgentError.self) {
      try await changed.resolvePendingApproval(
        sessionID: session.sessionID, requestID: approval.id,
        decision: approved ? .approved(reason: "yes") : .denied(reason: "no"))
    }
    let recovered = try await changed.loadSession(sessionID: session.sessionID)
    #expect(recovered.waitState == nil)
    #expect(recovered.messages.last?.role == .tool)
    #expect(
      FileManager.default.fileExists(atPath: sandbox.appendingPathComponent("test.txt").path)
        == approved)
    #expect(await other.recordedRequests().isEmpty)
    #expect(try await source.run(sessionID: session.sessionID).status == .completed)
  }
}
