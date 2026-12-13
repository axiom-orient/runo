import Foundation
import CryptoKit
import LanguageModelCore
import LanguageModelRuntime
import RunoLinoTransport

/// One explicit server route. Owns catalog and consent; never owns conversation history or fallback.
public actor LinoProviderConnector: ModelProviderConnector {
  public nonisolated let descriptor: ModelProviderDescriptor
  public nonisolated let configuration: LinoProviderConfiguration
  public enum ConsentStatus: String, Sendable { case notRequested, allowed, denied }
  private struct Consent: Codable { let origin: String; let fingerprint: String; let allowed: Bool }
  private let consentURL: URL
  private let client: AIInferenceClient
  private var consent: ConsentStatus
  private var consentEpoch: UInt64 = 0
  private var catalog: [AIInferenceModel] = []
  private var catalogExpiresAt = Date.distantPast

  public init(configuration: LinoProviderConfiguration = .kilo, consentStoreURL: URL) throws {
    try self.init(configuration: configuration, consentStoreURL: consentStoreURL, client: AIInferenceClient())
  }

  init(configuration: LinoProviderConfiguration, consentStoreURL: URL, client: AIInferenceClient) throws {
    self.configuration = configuration; consentURL = consentStoreURL; self.client = client
    descriptor = try ModelProviderDescriptor(id: "lino." + configuration.routeID,
      displayName: "무료 AI", kind: .remote)
    if FileManager.default.fileExists(atPath: consentStoreURL.path) {
      let saved = try JSONDecoder().decode(Consent.self, from: Data(contentsOf: consentStoreURL))
      consent = saved.origin == configuration.recipient && saved.fingerprint == configuration.fingerprint
        ? (saved.allowed ? .allowed : .denied) : .notRequested
    } else { consent = .notRequested }
  }

  public func consentStatus() -> ConsentStatus { consent }

  /// Call only from the host's explicit disclosure/consent action.
  public func grantConsent() throws { try saveConsent(allowed: true) }
  public func revokeConsent() throws { try saveConsent(allowed: false) }

  private func saveConsent(allowed: Bool) throws {
    let next: ConsentStatus = allowed ? .allowed : .denied
    if consent == next { return }
    guard consentEpoch < .max else { throw LinoProviderFailure("invalidConfiguration", "Consent generation exhausted.") }
    try FileManager.default.createDirectory(at: consentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try JSONEncoder().encode(Consent(origin: configuration.recipient,
      fingerprint: configuration.fingerprint, allowed: allowed))
    try data.write(to: consentURL, options: .atomic)
    consent = next; consentEpoch += 1
    catalog = []
    catalogExpiresAt = .distantPast
  }

  public func availability() async throws -> ModelProviderAvailability {
    switch consent {
    case .notRequested: return .authenticationRequired
    case .denied: return .unavailable("Server AI is disabled.")
    case .allowed:
      // Readiness must not fetch an unused remote catalog and stall an already-ready local model.
      // The selected runtime still resolves and validates the actual catalog in acquireRuntime.
      return catalogExpiresAt > Date() && catalog.isEmpty
        ? .unavailable("No eligible free AI model is available.") : .available
    }
  }

  public func models() async throws -> [ModelDescriptor] {
    let epoch = consentEpoch
    try authorize(epoch: epoch)
    if catalogExpiresAt <= Date() {
      let values: [AIInferenceModel]
      do { values = try await client.models(at: configuration.catalogURL) } catch {
        try authorize(epoch: epoch)
        throw LinoProviderFailure.wrapping(error, configuration: configuration)
      }
      try authorize(epoch: epoch)
      let eligible = values.filter {
        $0.id.hasSuffix(":free") && !$0.id.hasPrefix("nvidia/") && $0.pricing?.isFree == true
          && !$0.id.isEmpty && $0.id.utf8.count <= 256
      }.sorted { left, right in
        let li = configuration.preferredModels.firstIndex(of: left.id) ?? Int.max
        let ri = configuration.preferredModels.firstIndex(of: right.id) ?? Int.max
        return li == ri ? left.id < right.id : li < ri
      }
      try Task.checkCancellation()
      catalog = eligible
      catalogExpiresAt = Date().addingTimeInterval(300)
    }
    return catalog.map { model in
      let parameters = Set(model.supportedParameters ?? [])
      var capabilities = ModelCapabilities.textOnly
      if parameters.contains("tools") { capabilities.insert(.toolCalls) }
      if parameters.contains("structured_outputs") && parameters.contains("response_format") {
        capabilities.insert(.structuredOutput)
      }
      return ModelDescriptor(id: modelID(model.id), providerID: descriptor.id,
        displayName: model.name ?? model.id, capabilities: capabilities,
        contextWindowTokens: model.contextLength.flatMap { $0 > 0 ? $0 : nil })
    }
  }

  public func acquireRuntime(modelID selectedID: String?) async throws -> ModelRuntimeAccess {
    let epoch = consentEpoch
    try authorize(epoch: epoch)
    let descriptors = try await models()
    try authorize(epoch: epoch)
    guard
      let selected = selectedID.flatMap({ id in
        descriptors.first { $0.id.utf8.elementsEqual(id.utf8) }
      })
        ?? (selectedID == nil ? descriptors.first : nil),
      let model = catalog.first(where: { modelID($0.id).utf8.elementsEqual(selected.id.utf8) })
    else {
      throw LinoProviderFailure("sourceUnavailable", "The pinned free AI model is unavailable.")
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let client = LinoModelClient(descriptor: selected, wireModel: model.id,
      configuration: configuration, client: client,
      catalogFingerprint: SHA256.hash(data: try encoder.encode(model)).map { String(format: "%02x", $0) }.joined(),
      supportsTokenLimit: model.supportedParameters?.contains("max_tokens") == true,
      authorize: { try await self.authorize(epoch: epoch) })
    // No resident or transport lifetime belongs to this runtime. Each invocation joins its own I/O.
    return .owned(try ModelRuntime(id: ModelRuntimeID(rawValue: UUID().uuidString),
      client: client, descriptor: selected, cleanup: {}))
  }

  private func modelID(_ wireID: String) -> String { wireID + "@" + configuration.fingerprint }
  private func authorize(epoch: UInt64) throws {
    try Task.checkCancellation()
    guard consent == .allowed, epoch == consentEpoch else {
      throw LinoProviderFailure("authenticationRequired", "Allow server AI before sending this request.")
    }
  }
}
