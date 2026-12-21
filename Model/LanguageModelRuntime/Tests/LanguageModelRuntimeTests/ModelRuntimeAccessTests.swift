import Foundation
import LanguageModelCore
import Testing

@testable import LanguageModelRuntime

@Suite("Explicit owned and borrowed runtime access")
struct ModelRuntimeAccessTests {
  @Test func explicitOwnedConnectorsKeepOwnedCleanup() async throws {
    let runtime = try runtimeFixture()
    let connector = try ownedConnector(runtime)
    let registry = try ModelProviderRegistry([connector])
    let access = try await registry.acquireRuntime(selection())
    #expect(access.ownership == .owned)
    #expect(access.runtime.id == runtime.id)
    try await access.release()
    try await access.release()
    #expect(await runtime.status().phase == .closed)
  }

  @Test func registryAndAppleBorrowTheSameHostRuntimeAcrossOperations() async throws {
    let runtime = try runtimeFixture()
    let backend = LocalBackend(load: { runtime }, releaseResident: {})
    let registry = try ModelProviderRegistry([
      try await backend.providerConnector(displayName: "Local")
    ])
    let first = try await registry.acquireRuntime(selection())
    let second = try await registry.acquireRuntime(selection())
    #expect(first.ownership == .borrowed && second.ownership == .borrowed)
    let exposed: ModelRuntimeExecution = first.runtime
    #expect(!((exposed as Any) is ModelRuntime))

    let requestA = ModelRequest(sessionID: "borrower-a", messages: [.init(role: .user, content: "a")], tools: [])
    let requestB = ModelRequest(sessionID: "borrower-b", messages: [.init(role: .user, content: "b")], tools: [])
    let reservation = try await exposed.reserve(requestA)
    do {
      _ = try await second.runtime.reserve(requestB)
      Issue.record("A second borrowed handle opened a separate invocation slot.")
    } catch let failure as ModelRuntimeFailure {
      #expect(failure.code == .busy)
    }
    try await second.release()
    #expect(await runtime.status().phase == .reserved)
    #expect(await runtime.status().activeRunID == reservation.runID)
    #expect(await exposed.release(reservation))
    #expect(await exposed.release(reservation) == false)
    #expect(try await second.runtime.generate(requestB).content == "fixture")
    try await first.release()
    #expect(await runtime.status().phase == .idle)
    try await backend.shutdown()
    #expect(await runtime.status().phase == .closed)
  }

  @Test func wrongBorrowedProviderIsRejectedWithoutClosingTheHost() async throws {
    let runtime = try runtimeFixture()
    let wrong = WrongIdentityConnector(access: .borrowed(runtime))
    let registry = try ModelProviderRegistry([wrong])
    await #expect(throws: ModelGenerationFailure.self) {
      _ = try await registry.acquireRuntime(
        try ModelProviderSelection(providerID: wrong.descriptor.id))
    }
    #expect(await runtime.status().phase == .idle)
    try await runtime.shutdown()
  }

  @Test func wrongOwnedProviderIsRejectedAndReleased() async throws {
    let runtime = try runtimeFixture()
    let wrong = WrongIdentityConnector(access: .owned(runtime))
    let registry = try ModelProviderRegistry([wrong])
    await #expect(throws: ModelGenerationFailure.self) {
      _ = try await registry.acquireRuntime(
        try ModelProviderSelection(providerID: wrong.descriptor.id))
    }
    #expect(await runtime.status().phase == .closed)
  }

  @Test func closedBackendIsUnavailableRatherThanReloadedOrSubstituted() async throws {
    let runtime = try runtimeFixture()
    let backend = LocalBackend(load: { runtime }, releaseResident: {})
    let connector = try await backend.providerConnector(displayName: "Local")
    let registry = try ModelProviderRegistry([connector])
    try await backend.shutdown()
    await #expect(throws: ModelGenerationFailure.self) {
      _ = try await registry.acquireRuntime(selection())
    }
    #expect(await backend.status() == .closed)
  }

  @Test func differentModelIsRejectedWithoutAffectingTheSelectedModel() async throws {
    let runtime = try runtimeFixture()
    let backend = LocalBackend(load: { runtime }, releaseResident: {})
    let connector = try await backend.providerConnector(displayName: "Local")
    await #expect(throws: ModelGenerationFailure.self) {
      _ = try await connector.acquireRuntime(modelID: "other")
    }
    let access = try await connector.acquireRuntime(modelID: nil)
    #expect(access.ownership == .borrowed && access.runtime.id == runtime.id)
    #expect(try await connector.models() == [runtime.modelDescriptor])
    try await backend.shutdown()
  }
}

private struct AccessFixture: ModelClient {
    nonisolated func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        scriptedModelEvents(descriptor: modelDescriptor) { try await self.generate(request: request) }
    }

  let providerID = "test.access"
  var modelDescriptor: ModelDescriptor? {
    .init(id: "model", providerID: providerID, capabilities: .textOnly)
  }
  func generate(request: ModelRequest) async throws -> ModelTurn { ModelTurn(content: "fixture") }
}
private func runtimeFixture() throws -> ModelRuntime {
  try ModelRuntime(id: .init(rawValue: "test.runtime"), client: AccessFixture())
}
private func selection() throws -> ModelProviderSelection {
  try .init(providerID: "test.access", modelID: "model")
}
private func ownedConnector(_ runtime: ModelRuntime) throws -> ClosureModelProviderConnector {
  ClosureModelProviderConnector(
    descriptor: try .init(id: runtime.providerID, displayName: "Owned", kind: .onDevice),
    availability: { .available }, models: { [runtime.modelDescriptor] },
    acquireRuntime: { _ in .owned(runtime) })
}
private struct WrongIdentityConnector: ModelProviderConnector {
  let access: ModelRuntimeAccess
  var descriptor: ModelProviderDescriptor {
    try! .init(id: "wrong.provider", displayName: "Wrong", kind: .onDevice)
  }
  func availability() async throws -> ModelProviderAvailability { .available }
  func models() async throws -> [ModelDescriptor] { [] }

  func acquireRuntime(modelID: String?) async throws -> ModelRuntimeAccess { access }
}
