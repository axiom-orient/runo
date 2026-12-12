import Foundation
import Testing
import Runo
import RunoDomain
import RunoManager
import LanguageModelCore
import LanguageModelRuntime
@testable import RunoChatUI
import RunoUIIntegration

@MainActor @Suite(.serialized)
struct RejectedRequestRecoveryTests {
  @Test(arguments: [false, true])
  func changedProviderDoesNotInheritTheOldCooldownAndOnlyTheConsumedDraftIsCleared(edited: Bool) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("runo-rejected-ui-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let rejected = RecoveryClient(id: "remote", rejects: true)
    let local = RecoveryClient(id: "local", rejects: false)
    func connector(_ c: RecoveryClient, kind: ModelProviderKind) throws -> ClosureModelProviderConnector {
      ClosureModelProviderConnector(descriptor: try .init(id: c.providerID, displayName: c.providerID, kind: kind),
        availability: { .available }, models: { [c.modelDescriptor!] }, acquireRuntime: { _ in
          .owned(try ModelRuntime(id: .init(rawValue: UUID().uuidString), client: c, descriptor: c.modelDescriptor, cleanup: {}))
        })
    }
    let registry = try ModelProviderRegistry([connector(rejected, kind: .remote), connector(local, kind: .onDevice)])
    let controller = AgentUIController(dataStore: .directory(root), providers: registry,
      initialProvider: try .init(providerID: "remote", modelID: "model"))
    await controller.open(); controller.draft = "the original request"; controller.submit()
    try await settle(controller)
    #expect(controller.snapshot?.failure?.isKnownRateLimitRejection == true)
    #expect(controller.draft == "the original request")
    let originalID = try #require(controller.snapshot?.sessionID)
    #expect(await controller.useProvider(try .init(providerID: "local", modelID: "model"), openURL: { _ in false }))
    #expect(controller.snapshot?.failure?.details["providerID"] == .string("remote"))
    if edited { controller.draft = "a new unsent draft" }
    controller.retryRejectedRequest(); try await settle(controller)
    #expect(controller.snapshot?.status == .completed)
    #expect(controller.snapshot?.sessionID == originalID)
    #expect(controller.draft == (edited ? "a new unsent draft" : ""))
    #expect(await local.requests.count == 1)
    #expect(await local.requests.last?.messages.last?.content == "the original request")
    #expect(await rejected.requests.count == 1)
  }
  private func settle(_ controller: AgentUIController) async throws {
    let end = ContinuousClock.now.advanced(by: .seconds(5))
    while controller.isBusy || controller.isConnecting {
      guard ContinuousClock.now < end else { throw CocoaError(.featureUnsupported) }
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}
private struct RecoveryRejection: ModelClientFailure {
  let modelFailureOutcome = ModelRequestFailureOutcome.failed
  let modelFailureCode = "rateLimited"
  let modelFailureDetails: [String: JSONValue] = ["status": .integer(429), "retryAt": .string("2099-01-01T00:00:00Z")]
  let errorDescription: String? = "Known HTTP rejection"
}
private actor RecoveryClient: ModelClient {
  nonisolated let providerID: String
  nonisolated let modelDescriptor: ModelDescriptor?
  let rejects: Bool
  var requests: [ModelRequest] = []
  init(id: String, rejects: Bool) { providerID = id; self.rejects = rejects; modelDescriptor = .init(id: "model", providerID: id, capabilities: .textOnly) }
  func generate(request: ModelRequest) async throws -> ModelTurn {
    requests.append(request)
    if rejects { throw RecoveryRejection() }
    return .init(content: "recovered")
  }
  nonisolated func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
    AsyncThrowingStream { c in
      let task = Task {
        c.yield(.started(descriptor: modelDescriptor))
        do { c.yield(.completed(try await generate(request: request))); c.finish() }
        catch { c.finish(throwing: error) }
      }
      c.onTermination = { if case .cancelled = $0 { task.cancel() } }
    }
  }
}
