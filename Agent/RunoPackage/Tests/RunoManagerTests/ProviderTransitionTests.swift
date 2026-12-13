import Foundation
import Testing
import Runo
import RunoDomain
import LanguageModelCore
import LanguageModelRuntime
import RunoTestSupport
@testable import RunoManager

@Suite(.serialized)
struct ProviderTransitionTests {
  private func client(_ id: String, _ turns: [ModelTurn]) -> ScriptedModelClient {
    ScriptedModelClient(providerID: id,
      modelDescriptor: ModelDescriptor(id: "model", providerID: id, capabilities: .allKnown, contextWindowTokens: 100_000),
      scriptedTurns: turns)
  }
  private func connector(_ c: any ModelClient, scope: UUID? = nil) throws
    -> ClosureModelProviderConnector
  {
    let model = try #require(c.modelDescriptor)
    return ClosureModelProviderConnector(descriptor: try ModelProviderDescriptor(id: c.providerID, displayName: c.providerID, kind: .onDevice),
      availability: { .available }, models: { [model] },
      acquireRuntime: { _ in .owned(try makeTestModelRuntime(c, conversationScope: scope)) })
  }
  private func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("runo-provider-transition-" + UUID().uuidString) }

  @Test func reopeningTheSameModelRequiresTheOriginalConversationScope() async throws {
    let directory = root()
    defer { try? FileManager.default.removeItem(at: directory) }
    let scope = UUID()
    let a = client("same", [.init(content: "private answer"), .init(content: "resumed")])
    let b = client("same", [.init(content: "unexpected")])
    func open(_ client: ScriptedModelClient, _ account: UUID) throws -> AgentManager {
      let registry = try ModelProviderRegistry([connector(client, scope: account)])
      return AgentManager(dataStore: .directory(directory), providers: registry)
    }
    let first = try open(a, scope)
    _ = try await first.createAgent(
      id: "agent", name: "Agent", provider: .init(providerID: "same", modelID: "model"))
    let run = try await first.run(agentID: "agent", input: "private", sessionID: "history")
    let other = try open(b, UUID())
    await #expect(throws: AgentError.self) {
      try await other.send(agentID: "agent", input: "blocked", to: "history")
    }
    let saved = try await other.session(agentID: "agent", id: "history")
    #expect(saved.revision == run.snapshot.revision)
    #expect(saved.messages == run.snapshot.messages)
    #expect(await b.recordedRequests().isEmpty)
    let restored = try open(a, scope)
    _ = try await restored.send(agentID: "agent", input: "continue", to: "history")
    #expect(await a.callCount() == 2)
  }

  @Test func completeHistoryAndPinnedSoulMoveWithoutReexecutingToolEffects() async throws {
    let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
    let counter = ProbeCounter()
    let source = client("source", [.init(content: "", toolCalls: [.init(id: "original-call", name: "probe", arguments: .object([:]))]), .init(content: "source complete")])
    let target = client("target", [.init(content: "target complete")])
    let registry = try ModelProviderRegistry([connector(source), connector(target)])
    let manager = AgentManager(dataStore: .directory(directory), providers: registry, tools: [Probe(counter: counter)], approval: .deferToHost)
    _ = try await manager.createAgent(id: "a", name: "A", provider: .init(providerID: "source", modelID: "model"), soul: "ORIGINAL SOUL")
    let run = try await manager.run(agentID: "a", input: "first", sessionID: "history")
    #expect(run.snapshot.status == .completed)
    #expect(await counter.calls == 1)
    try await manager.setSoul(agentID: "a", "NEW SOUL FOR FUTURE SESSIONS")
    let identity = AgentCommandIdentity(operationID: "switch-once", expectedRevision: run.snapshot.revision)
    let receipt = try await manager.transitionProvider(agentID: "a", sessionID: "history", to: .init(providerID: "target", modelID: "model"), identity: identity)
    let moved = try await manager.session(agentID: "a", id: "history")
    #expect(moved.messages == run.snapshot.messages)
    #expect(moved.artifacts == run.snapshot.artifacts)
    #expect(moved.providerID == "target")
    _ = try await manager.send(agentID: "a", input: "continue", to: "history")
    let request = try #require(await target.recordedRequests().last)
    #expect(request.messages.contains { $0.role == .system && $0.content.contains("ORIGINAL SOUL") })
    #expect(!request.messages.contains { $0.content.contains("NEW SOUL") })
    #expect(request.messages.contains { $0.role == .assistant && $0.toolCalls.first?.id == "original-call" })
    #expect(request.messages.contains { $0.role == .tool && $0.toolCallID == "original-call" })
    #expect(await counter.calls == 1)
    let replay = try await manager.transitionProvider(agentID: "a", sessionID: "history", to: .init(providerID: "target", modelID: "model"), identity: identity)
    #expect(replay == receipt)
    #expect(await target.callCount() == 1)
    await #expect(throws: AgentError.self) {
      _ = try await manager.transitionProvider(agentID: "a", sessionID: "history", to: .init(providerID: "source", modelID: "model"), identity: identity)
    }
  }

  @Test func pendingApprovalCannotMoveOrExecute() async throws {
    let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
    let counter = ProbeCounter()
    let source = client("source", [.init(content: "", toolCalls: [.init(id: "pending-call", name: "probe", arguments: .object([:]))])])
    let target = client("target", [.init(content: "must not run")])
    let manager = AgentManager(dataStore: .directory(directory), providers: try ModelProviderRegistry([connector(source), connector(target)]),
      tools: [Probe(counter: counter, requiresApproval: true)], approval: .deferToHost)
    _ = try await manager.createAgent(id: "a", name: "A", provider: .init(providerID: "source", modelID: "model"))
    let run = try await manager.run(agentID: "a", input: "apply", sessionID: "pending")
    #expect(run.snapshot.status == .waiting)
    await #expect(throws: AgentError.self) {
      _ = try await manager.transitionProvider(agentID: "a", sessionID: "pending", to: .init(providerID: "target", modelID: "model"),
        identity: .init(operationID: "forbidden", expectedRevision: run.snapshot.revision))
    }
    #expect(await counter.calls == 0)
    #expect(await target.callCount() == 0)
  }

  @Test func received429CanMoveButFailedDrainCannot() async throws {
    for brokenDrain in [false, true] {
      let directory = root(); defer { try? FileManager.default.removeItem(at: directory) }
      let source = RejectedModel(brokenDrain: brokenDrain)
      let target = client("target", [.init(content: "recovered")])
      let manager = AgentManager(dataStore: .directory(directory), providers: try ModelProviderRegistry([connector(source), connector(target)]))
      _ = try await manager.createAgent(id: "a", name: "A", provider: .init(providerID: source.providerID, modelID: "model"))
      do { _ = try await manager.run(agentID: "a", input: "original", sessionID: "rejected"); Issue.record("Rejected request must throw") } catch { }
      let failed = try await manager.session(agentID: "a", id: "rejected")
      let identity = AgentCommandIdentity(operationID: "recover", expectedRevision: failed.revision)
      if brokenDrain {
        #expect(!failed.permitsProviderTransition)
        await #expect(throws: (any Error).self) {
          _ = try await manager.transitionProvider(agentID: "a", sessionID: "rejected", to: .init(providerID: "target", modelID: "model"), identity: identity)
        }
      } else {
        #expect(failed.failure?.isKnownRateLimitRejection == true)
        _ = try await manager.transitionProvider(agentID: "a", sessionID: "rejected", to: .init(providerID: "target", modelID: "model"), identity: identity)
        let moved = try await manager.session(agentID: "a", id: "rejected")
        #expect(moved.messages == failed.messages)
        _ = try await manager.retry(agentID: "a", sessionID: "rejected", identity: .init(operationID: "explicit-retry", expectedRevision: moved.revision))
        #expect(await target.recordedRequests().last?.messages.last?.content == "original")
        #expect(await target.callCount() == 1)
      }
    }
  }
}

private actor ProbeCounter { var calls = 0; func increment() { calls += 1 } }
private struct Probe: ToolExecutor {
  let counter: ProbeCounter
  var requiresApproval = false
  var definition: ToolDefinition {
    ToolDefinition(name: "probe", description: "Count one effect", capabilityID: "probe",
      inputSchema: .object(["type": .string("object")]), approvalPolicy: requiresApproval ? .requireApproval : .automatic,
      effect: requiresApproval ? .mutation : .readOnly)
  }
  func execute(call: ToolCall, context: ToolExecutionContext) async throws -> ToolResult {
    await counter.increment()
    return .text(callID: call.id, toolName: call.name, content: "PERSISTED RESULT")
  }
}
private struct Rejection: ModelClientFailure {
  let modelFailureOutcome = ModelRequestFailureOutcome.failed
  let modelFailureCode = "rateLimited"
  let modelFailureDetails: [String: JSONValue] = ["status": .integer(429), "retryAt": .string("2099-01-01T00:00:00Z")]
  let errorDescription: String? = "Known rejection"
}
private struct RejectedModel: ModelClientWithOwnedInvocation {
  let brokenDrain: Bool
  let providerID = "rejected"
  var modelDescriptor: ModelDescriptor? { .init(id: "model", providerID: providerID, capabilities: .textOnly) }
  func generate(request: ModelRequest) async throws -> ModelTurn { throw Rejection() }
  func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> { invocation(request: request, onStarted: {}).events }
  func invocation(request: ModelRequest, onStarted: @escaping @Sendable () -> Void) -> ModelClientInvocation {
    onStarted()
    let events = AsyncThrowingStream<ModelEvent, any Error> { c in c.yield(.started(descriptor: modelDescriptor)); c.finish(throwing: Rejection()) }
    return .init(events: events, cancel: {}, waitForCompletion: {
      if brokenDrain { throw ModelExecutorDrainFailure("Simulated unjoined worker", retaining: Rejection()) }
    })
  }
}
