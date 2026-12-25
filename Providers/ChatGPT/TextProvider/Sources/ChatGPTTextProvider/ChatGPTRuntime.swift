@_spi(Service) import ChatGPTAccount
@_spi(Service) import ChatGPTText
import LanguageModelCore
import LanguageModelRuntime

/// Creates the canonical runtime for a signed-in ChatGPT subscription account.
///
/// `ChatGPTAccount` owns credentials/refresh; `ChatGPTText` owns model
/// discovery and Responses transport. This provider only admits that signed-in
/// capability into the canonical `ModelRuntime`, which remains the sole model
/// lifecycle authority exposed to the Agent layer.
public enum ChatGPTRuntime {
  public static let providerID = "chatgpt.subscription"
  public static let capabilities: ModelCapabilities = [
    .textInput, .imageInput, .textOutput, .streaming, .structuredOutput, .toolCalls,
  ]

  public static func makeRuntime(
    account: ChatGPTAccountSession,
    model selection: ChatGPTModelSelection = .recommended,
    runtimeID: ModelRuntimeID? = nil,
    policy: ModelRuntimePolicy = .default
  ) async throws -> ModelRuntime {
    try await makeRuntime(
      text: ChatGPTTextSession(account: account), model: selection,
      runtimeID: runtimeID, policy: policy)
  }

  public static func makeRuntime(
    text: ChatGPTTextSession,
    model selection: ChatGPTModelSelection = .recommended,
    runtimeID: ModelRuntimeID? = nil,
    policy: ModelRuntimePolicy = .default,
    retryAfterUnauthorized: Bool = true
  ) async throws -> ModelRuntime {
    let account = text.account
    try admitRuntimeCreation(for: try await account.status())

    // Bind the catalog lookup and every subsequent turn to this login.
    let identity = try await account.requestAuthorization().identity
    let resolved = try await resolveModel(text: text, selection: selection)
    let descriptor = try descriptor(for: resolved, direct: account.usesDirectSubscription)

    let client = try ChatGPTModelClient(
      text: text,
      model: .exact(resolved.slug),
      transport: account.transport,
      providerID: providerID,
      modelDescriptor: descriptor, retryAfterUnauthorized: retryAfterUnauthorized
    )
    try await client.bind(to: identity)

    return try ModelRuntime(
      id: runtimeID ?? ModelRuntimeID(rawValue: "chatgpt.subscription.\(resolved.slug)"),
      client: client,
      descriptor: descriptor,
      policy: policy,
      conversationScope: identity.scope
    )
  }

  static func descriptor(for model: ChatGPTModelInfo, direct: Bool = false) throws -> ModelDescriptor {
    let descriptor = ModelDescriptor(
      id: model.slug,
      providerID: providerID,
      displayName: model.displayName ?? model.slug,
      capabilities: direct ? [.textInput, .textOutput, .streaming] : capabilities,
      contextWindowTokens: model.contextWindow.flatMap(Int.init(exactly:))
    )
    try descriptor.validateGenerationContract()
    return descriptor
  }

  /// Pure account admission shared by runtime creation and optional host composition.
  public static func admitRuntimeCreation(for status: ChatGPTSubscriptionStatus) throws {
    switch status {
    case .ready, .expired:
      return
    case .signedOut, .authorizing:
      throw ModelGenerationFailure(
        .authenticationRequired,
        "ChatGPT subscription sign-in is required before creating a model runtime."
      )
    }
  }

  private static func resolveModel(
    text: ChatGPTTextSession,
    selection: ChatGPTModelSelection
  ) async throws -> ChatGPTModelInfo {
    do {
      return try await text.resolvedModel(for: selection)
    } catch let failure as ChatGPTFailure where failure.code == .modelUnavailable {
      switch selection {
      case .recommended:
        throw ModelGenerationFailure(
          .sourceUnavailable,
          "The ChatGPT subscription account has no selectable model."
        )
      case .exact:
        throw ModelGenerationFailure(
          .invalidRequest,
          "The requested ChatGPT subscription model is not available to this account."
        )
      }
    }
  }
}
