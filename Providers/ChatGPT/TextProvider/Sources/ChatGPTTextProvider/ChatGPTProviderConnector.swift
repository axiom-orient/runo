import ChatGPTAccount
import ChatGPTText
import LanguageModelCore
import LanguageModelRuntime

/// Provider-registry adapter for one host-owned ChatGPT account session.
/// Authentication presentation remains a host responsibility.
public struct ChatGPTProviderConnector: ModelProviderConnector {
  public let descriptor: ModelProviderDescriptor
  private let text: ChatGPTTextSession
  private var account: ChatGPTAccountSession { text.account }
  private let policy: ModelRuntimePolicy
  private let retryAfterUnauthorized: Bool

  public init(
    account: ChatGPTAccountSession,
    policy: ModelRuntimePolicy = .default,
    retryAfterUnauthorized: Bool = true
  ) throws {
    self.text = ChatGPTTextSession(account: account)
    self.policy = policy
    self.retryAfterUnauthorized = retryAfterUnauthorized
    self.descriptor = try ModelProviderDescriptor(
      id: ChatGPTRuntime.providerID,
      displayName: "ChatGPT",
      kind: .remote
    )
  }

  public func availability() async throws -> ModelProviderAvailability {
    switch try await account.status() {
    case .ready, .expired:
      return .available
    case .signedOut, .authorizing:
      return .authenticationRequired
    }
  }

  public func models() async throws -> [ModelDescriptor] {
    try await text.models().map { try ChatGPTRuntime.descriptor(for: $0, direct: account.usesDirectSubscription) }
  }

  /// Reuse the cached catalog and its account binding. Never offer hidden models for interactive selection.
  public func selectableModels() async throws -> [ModelDescriptor] {
    let visible = try await text.models().filter { $0.visibility == "list" }
    let first = try await text.resolvedModel(for: .recommended)
    let ordered = [first] + visible.filter { $0.slug != first.slug }
    return try ordered.map { try ChatGPTRuntime.descriptor(for: $0, direct: account.usesDirectSubscription) }
  }

  public func acquireRuntime(modelID: String?) async throws -> ModelRuntimeAccess {
    let selection: ChatGPTModelSelection = modelID.map(ChatGPTModelSelection.exact) ?? .recommended
    return .owned(try await ChatGPTRuntime.makeRuntime(
      text: text,
      model: selection,
      policy: policy, retryAfterUnauthorized: retryAfterUnauthorized
    ))
  }
}
