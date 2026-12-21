import Foundation
import LanguageModelCore

/// Projects an already constructed runtime to its execution capability.
/// Agent constructors accept owners and borrowers through the same boundary.
public protocol ModelRuntimeExecutionSource: Sendable {
  var execution: ModelRuntimeExecution { get }
}

/// Execute against the existing runtime without control of its whole lifetime.
public struct ModelRuntimeExecution: ModelRuntimeExecutionSource {
  private let runtime: ModelRuntime

  fileprivate init(_ runtime: ModelRuntime) { self.runtime = runtime }

  public var execution: ModelRuntimeExecution { self }
  public var id: ModelRuntimeID { runtime.id }
  public var modelDescriptor: ModelDescriptor { runtime.modelDescriptor }
  public var conversationScope: UUID? { runtime.conversationScope }
  public var providerID: String { runtime.providerID }
  public var capabilities: ModelCapabilities { runtime.capabilities }

  public func status() async -> ModelRuntimeStatus { await runtime.status() }

  public func reserve(_ request: ModelRequest) async throws -> ModelRunReservation {
    try await runtime.reserve(request)
  }

  @discardableResult
  public func release(_ reservation: ModelRunReservation) async -> Bool {
    await runtime.release(reservation)
  }

  public func start(_ reservation: ModelRunReservation) async throws -> ModelRun {
    try await runtime.start(reservation)
  }

  public func start(_ request: ModelRequest) async throws -> ModelRun {
    try await runtime.start(request)
  }

  public func generate(
    _ request: ModelRequest,
    onEvent: @escaping @Sendable (ModelEvent) -> Void = { _ in }
  ) async throws -> ModelTurn {
    try await runtime.generate(request, onEvent: onEvent)
  }
}

extension ModelRuntime: ModelRuntimeExecutionSource {
  public nonisolated var execution: ModelRuntimeExecution { ModelRuntimeExecution(self) }
}

/// Ownership returned by a provider to an operation-scoped consumer.
public struct ModelRuntimeAccess: Sendable {
  public enum Ownership: Sendable, Equatable {
    case owned
    case borrowed
  }

  public let runtime: ModelRuntimeExecution
  private let ownedRuntime: ModelRuntime?

  private init(_ runtime: ModelRuntime, ownership: Ownership) {
    self.runtime = runtime.execution
    ownedRuntime = ownership == .owned ? runtime : nil
  }

  public var ownership: Ownership { ownedRuntime == nil ? .borrowed : .owned }

  public static func owned(_ runtime: ModelRuntime) -> Self { Self(runtime, ownership: .owned) }
  public static func borrowed(_ runtime: ModelRuntime) -> Self { Self(runtime, ownership: .borrowed) }

  /// An owned access joins runtime shutdown. A borrower has no ownership to
  /// release; it cancels and joins only its own run or session task.
  public func release() async throws {
    if let ownedRuntime { try await ownedRuntime.shutdown() }
  }
}
