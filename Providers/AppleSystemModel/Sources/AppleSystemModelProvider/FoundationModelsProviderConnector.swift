#if canImport(FoundationModels)
  import FoundationModels
  import LanguageModelCore
  import LanguageModelRuntime

  @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
  @available(tvOS, unavailable)
  @available(watchOS, unavailable)
  public struct FoundationModelsProviderConnector: ModelProviderConnector {
    public let descriptor: ModelProviderDescriptor
    private let model: SystemLanguageModel
    private let policy: ModelRuntimePolicy
    private let toolCallingMode: @Sendable (ModelRequest) -> FoundationModelsToolCallingMode

    public init(
      model: SystemLanguageModel = .default,
      policy: ModelRuntimePolicy = .default
    ) throws {
      try self.init(model: model, policy: policy, toolCallingMode: { _ in .automatic })
    }

    public init(
      model: SystemLanguageModel = .default,
      policy: ModelRuntimePolicy = .default,
      toolCallingMode: @escaping @Sendable (ModelRequest) -> FoundationModelsToolCallingMode
    ) throws {
      self.model = model
      self.policy = policy
      self.toolCallingMode = toolCallingMode
      self.descriptor = try ModelProviderDescriptor(
        id: FoundationModelsClient.defaultProviderID,
        displayName: "Apple Foundation Models",
        kind: .onDevice
      )
    }

    public func availability() async throws -> ModelProviderAvailability {
      if let reason = FoundationModelsClient.availability(of: model).unavailableReason {
        return .unavailable(reason)
      }
      return .available
    }

    public func models() async throws -> [ModelDescriptor] {
      [FoundationModelsClient.systemDescriptor(providerID: descriptor.id)]
    }

    public func acquireRuntime(modelID: String?) async throws -> ModelRuntimeAccess {
      if let modelID, modelID != FoundationModelsClient.systemModelID {
        throw ModelGenerationFailure(
          .invalidRequest, "Unknown Apple Foundation Models model: \(modelID)")
      }
      return .owned(
        try AppleSystemModelProvider.makeRuntime(
          model: model, policy: policy, toolCallingMode: toolCallingMode))

    }
  }

#endif
