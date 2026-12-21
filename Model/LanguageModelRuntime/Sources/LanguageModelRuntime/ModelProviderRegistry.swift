import Foundation
import LanguageModelCore

/// Broad execution locality. Authentication and readiness are reported separately.
public enum ModelProviderKind: String, Codable, Hashable, Sendable {
  case onDevice
  case remote
}

/// Stable provider identity exposed to agent-management code.
public struct ModelProviderDescriptor: Codable, Hashable, Sendable, Identifiable {
  public static let maximumIdentifierUTF8Bytes = 128
  public static let maximumDisplayNameUTF8Bytes = 256

  public let id: String
  public let displayName: String
  public let kind: ModelProviderKind

  public init(id: String, displayName: String, kind: ModelProviderKind) throws {
    let normalizedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
    let normalizedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard Self.isValidIdentifier(normalizedID), !normalizedName.isEmpty,
      normalizedName.utf8.count <= Self.maximumDisplayNameUTF8Bytes
    else {
      throw ModelGenerationFailure(.invalidRequest, "Model provider identity is invalid.")
    }
    self.id = normalizedID
    self.displayName = normalizedName
    self.kind = kind
  }

  private enum CodingKeys: String, CodingKey { case id, displayName, kind }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      id: container.decode(String.self, forKey: .id),
      displayName: container.decode(String.self, forKey: .displayName),
      kind: container.decode(ModelProviderKind.self, forKey: .kind)
    )
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(displayName, forKey: .displayName)
    try container.encode(kind, forKey: .kind)
  }

  static func isValidIdentifier(_ value: String) -> Bool {
    guard !value.isEmpty, value.utf8.count <= Self.maximumIdentifierUTF8Bytes else { return false }
    return value.utf8.allSatisfy { byte in
      switch byte {
      case 45, 46, 48...57, 65...90, 95, 97...122: true
      default: false
      }
    }
  }
}

/// Readiness is explicit. It never means that the registry may silently choose another provider.
public enum ModelProviderAvailability: Sendable, Equatable {
  case available
  case authenticationRequired
  case unavailable(String)
}

/// Explicit provider/model choice persisted by higher-level agent management.
/// A nil model identifier means "use this provider's documented default/recommended model".
public struct ModelProviderSelection: Codable, Hashable, Sendable {
  public static let maximumModelIdentifierUTF8Bytes = 512

  public let providerID: String
  public let modelID: String?

  public init(providerID: String, modelID: String? = nil) throws {
    let providerID = providerID.trimmingCharacters(in: .whitespacesAndNewlines)
    let modelID = modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
    guard ModelProviderDescriptor.isValidIdentifier(providerID),
      modelID.map({ !$0.isEmpty && $0.utf8.count <= Self.maximumModelIdentifierUTF8Bytes }) ?? true
    else {
      throw ModelGenerationFailure(.invalidRequest, "Model provider selection is invalid.")
    }
    self.providerID = providerID
    self.modelID = modelID
  }

  private enum CodingKeys: String, CodingKey { case providerID, modelID }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    try self.init(
      providerID: container.decode(String.self, forKey: .providerID),
      modelID: container.decodeIfPresent(String.self, forKey: .modelID)
    )
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(providerID, forKey: .providerID)
    try container.encodeIfPresent(modelID, forKey: .modelID)
  }
}

/// Adapter boundary between account/model discovery and one concrete `ModelRuntime`.
///
/// A connector may own authentication or model preparation state. It must not perform
/// cross-provider routing or fallback. `acquireRuntime(modelID:)` returns the selected runtime and its ownership.
public protocol ModelProviderConnector: Sendable {
  var descriptor: ModelProviderDescriptor { get }
  func availability() async throws -> ModelProviderAvailability
  func models() async throws -> [ModelDescriptor]
  func acquireRuntime(modelID: String?) async throws -> ModelRuntimeAccess
}

/// Closure-backed connector for local/custom providers without another wrapper type.
public struct ClosureModelProviderConnector: ModelProviderConnector {
  public let descriptor: ModelProviderDescriptor
  private let availabilityClosure: @Sendable () async throws -> ModelProviderAvailability
  private let modelsClosure: @Sendable () async throws -> [ModelDescriptor]
  private let accessClosure: @Sendable (String?) async throws -> ModelRuntimeAccess

  public init(
    descriptor: ModelProviderDescriptor,
    availability: @escaping @Sendable () async throws -> ModelProviderAvailability,
    models: @escaping @Sendable () async throws -> [ModelDescriptor],
    acquireRuntime: @escaping @Sendable (String?) async throws -> ModelRuntimeAccess
  ) {
    self.descriptor = descriptor
    self.availabilityClosure = availability
    self.modelsClosure = models
    self.accessClosure = acquireRuntime
  }

  public func availability() async throws -> ModelProviderAvailability {
    try await availabilityClosure()
  }

  public func models() async throws -> [ModelDescriptor] {
    try await modelsClosure()
  }

  public func acquireRuntime(modelID: String?) async throws -> ModelRuntimeAccess {
    try await accessClosure(modelID)
  }
}

/// Process-local registry for explicit provider discovery and selection.
///
/// The registry deliberately has no fallback, ranking or automatic routing. A caller selects a
/// provider; the resulting `ModelRuntime` remains the sole invocation lifecycle authority.
public actor ModelProviderRegistry {
  private struct Registration: Sendable {
    let identity = UUID()
    let connector: any ModelProviderConnector
  }

  private var registrations: [String: Registration] = [:]

  public init(_ connectors: [any ModelProviderConnector] = []) throws {
    for connector in connectors {
      let id = connector.descriptor.id
      guard registrations[id] == nil else {
        throw ModelGenerationFailure(.invalidRequest, "Duplicate model provider: \(id)")
      }
      registrations[id] = Registration(connector: connector)
    }
  }

  public func register(_ connector: any ModelProviderConnector) throws {
    let id = connector.descriptor.id
    guard registrations[id] == nil else {
      throw ModelGenerationFailure(.invalidRequest, "Duplicate model provider: \(id)")
    }
    registrations[id] = Registration(connector: connector)
  }

  @discardableResult
  public func unregister(providerID: String) -> Bool {
    registrations.removeValue(forKey: providerID) != nil
  }

  public func providers() -> [ModelProviderDescriptor] {
    registrations.values.map(\.connector.descriptor).sorted { $0.id < $1.id }
  }

  public func availability(providerID: String) async throws -> ModelProviderAvailability {
    try await availability(providerID: providerID, requiring: nil)
  }

  public func availability(providerID: String, requiring kind: ModelProviderKind?) async throws -> ModelProviderAvailability {
    try Task.checkCancellation()
    let registration = try registration(for: providerID, requiring: kind)
    let result = try await registration.connector.availability()
    try requireCurrent(registration, for: providerID)
    return result
  }

  public func models(providerID: String) async throws -> [ModelDescriptor] {
    try await models(providerID: providerID, requiring: nil)
  }

  public func models(providerID: String, requiring kind: ModelProviderKind?) async throws -> [ModelDescriptor] {
    try Task.checkCancellation()
    let registration = try registration(for: providerID, requiring: kind)
    let models = try await registration.connector.models()
    try requireCurrent(registration, for: providerID)
    try Self.validate(models: models, providerID: providerID)
    return models
  }

  public func acquireRuntime(_ selection: ModelProviderSelection) async throws -> ModelRuntimeAccess
  {
    try await acquireRuntime(selection, requiring: nil)
  }

  /// Check the actual connector used for this acquisition, before any provider I/O.
  public func acquireRuntime(_ selection: ModelProviderSelection, requiring kind: ModelProviderKind?)
    async throws -> ModelRuntimeAccess
  {
    try Task.checkCancellation()
    let registration = try registration(for: selection.providerID, requiring: kind)
    let availability = try await registration.connector.availability()
    try requireCurrent(registration, for: selection.providerID)
    switch availability {
    case .available:
      break
    case .authenticationRequired:
      throw ModelGenerationFailure(
        .authenticationRequired,
        "Provider \(selection.providerID) requires authentication."
      )
    case .unavailable(let reason):
      throw ModelGenerationFailure(
        .sourceUnavailable,
        reason.isEmpty ? "Provider \(selection.providerID) is unavailable." : reason
      )
    }

    let access = try await registration.connector.acquireRuntime(modelID: selection.modelID)
    do {
      try requireCurrent(registration, for: selection.providerID)
    } catch {
      // The caller may cancel or this registration may be replaced while the
      // connector is suspended. Release only owned access before rejecting it.
      try await access.release()
      throw error
    }
    let runtime = access.runtime
    if runtime.providerID != selection.providerID {
      try await Self.reject(
        access,
        reason: "Provider connector returned a runtime for a different provider."
      )
    }
    if let modelID = selection.modelID, runtime.modelDescriptor.id != modelID {
      try await Self.reject(
        access,
        reason: "Provider connector returned a runtime for a different model."
      )
    }
    return access
  }

  private static func reject(_ access: ModelRuntimeAccess, reason: String) async throws -> Never {
    do {
      try await access.release()
    } catch {
      throw ModelRuntimeFailure(
        .cleanupFailed,
        "\(reason) Rejected runtime cleanup failed."
      )
    }
    throw ModelGenerationFailure(.sourceUnavailable, reason)
  }

  private func registration(for providerID: String, requiring kind: ModelProviderKind?) throws -> Registration {
    guard let registration = registrations[providerID] else {
      throw ModelGenerationFailure(.sourceUnavailable, "Unknown model provider: \(providerID)")
    }
    if let kind, registration.connector.descriptor.kind != kind {
      throw ModelGenerationFailure(.policyViolation, "The selected provider does not meet the required execution locality.")
    }
    return registration
  }

  private func requireCurrent(_ registration: Registration, for providerID: String) throws {
    try Task.checkCancellation()
    guard registrations[providerID]?.identity == registration.identity else {
      throw ModelGenerationFailure(.sourceUnavailable, "Model provider registration changed: \(providerID)")
    }
  }

  private static func validate(models: [ModelDescriptor], providerID: String) throws {
    var ids = Set<String>()
    for model in models {
      guard model.providerID == providerID, !model.id.isEmpty, ids.insert(model.id).inserted else {
        throw ModelGenerationFailure(
          .sourceUnavailable,
          "Provider model catalog contains an invalid or duplicate model identity."
        )
      }
      try model.validateGenerationContract()
    }
  }
}
