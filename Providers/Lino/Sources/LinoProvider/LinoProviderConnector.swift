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
  private struct Consent: Codable {
    let origin: String
    let fingerprint: String
    let allowed: Bool
    let epoch: UUID
  }
  private let consentURL: URL
  private let client: AIInferenceClient
  private var catalogEpoch: UUID?
  private var catalog: [AIInferenceModel] = []
  private var catalogExpiresAt = Date.distantPast

  public init(configuration: LinoProviderConfiguration = .kilo, consentStoreURL: URL) throws {
    try self.init(
      configuration: configuration, consentStoreURL: consentStoreURL, client: AIInferenceClient())
  }

  init(configuration: LinoProviderConfiguration, consentStoreURL: URL, client: AIInferenceClient)
    throws
  {
    guard consentStoreURL.isFileURL else {
      throw LinoProviderFailure("invalidConfiguration", "Consent requires a local file.")
    }
    self.configuration = configuration
    consentURL = consentStoreURL
    self.client = client
    descriptor = try ModelProviderDescriptor(
      id: "lino." + configuration.routeID,
      displayName: "무료 AI", kind: .remote)
  }

  // Separate windows may own distinct connectors. The shared file is authoritative.
  private func currentConsent() -> Consent? {
    guard let file = try? FileHandle(forReadingFrom: consentURL) else { return nil }
    defer { try? file.close() }
    let limit = 8 * 1024
    guard let data = try? file.read(upToCount: limit + 1), data.count <= limit,
      let consent = try? JSONDecoder().decode(Consent.self, from: data),
      consent.origin == configuration.recipient,
      consent.fingerprint == configuration.fingerprint
    else { return nil }
    return consent
  }

  public func consentStatus() -> ConsentStatus {
    guard let consent = currentConsent() else { return .notRequested }
    return consent.allowed ? .allowed : .denied
  }

  /// Call only from the host's explicit disclosure/consent action.
  public func grantConsent() throws { try saveConsent(allowed: true) }
  public func revokeConsent() throws { try saveConsent(allowed: false) }

  private func saveConsent(allowed: Bool) throws {
    guard currentConsent()?.allowed != allowed else { return }
    try FileManager.default.createDirectory(
      at: consentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try JSONEncoder().encode(
      Consent(
        origin: configuration.recipient,
        fingerprint: configuration.fingerprint, allowed: allowed, epoch: UUID()))
    try data.write(to: consentURL, options: .atomic)
  }

  public func availability() async throws -> ModelProviderAvailability {
    guard let consent = currentConsent() else { return .authenticationRequired }
    guard consent.allowed else { return .unavailable("Server AI is disabled.") }
    // Readiness does not fetch an unused remote catalog.
    return consent.epoch == catalogEpoch && catalogExpiresAt > Date() && catalog.isEmpty
      ? .unavailable("No eligible free AI model is available.") : .available
  }

  public func models() async throws -> [ModelDescriptor] {
    let epoch = try authorize()
    if epoch != catalogEpoch || catalogExpiresAt <= Date() {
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
      catalogEpoch = epoch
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
    let epoch = try authorize()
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
    let client = LinoModelClient(
      descriptor: selected, wireModel: model.id,
      configuration: configuration, client: client,
      catalogFingerprint: SHA256.hash(data: try encoder.encode(model)).map {
        String(format: "%02x", $0)
      }.joined(),
      supportsTokenLimit: model.supportedParameters?.contains("max_tokens") == true,
      authorize: { _ = try await self.authorize(epoch: epoch) })
    // No resident or transport lifetime belongs to this runtime. Each invocation joins its own I/O.
    return .owned(
      try ModelRuntime(
        id: ModelRuntimeID(rawValue: UUID().uuidString),
        client: client, descriptor: selected, cleanup: {}))
  }

  private func modelID(_ wireID: String) -> String { wireID + "@" + configuration.fingerprint }
  @discardableResult
  private func authorize(epoch: UUID? = nil) throws -> UUID {
    try Task.checkCancellation()
    guard let consent = currentConsent(), consent.allowed, epoch == nil || consent.epoch == epoch
    else {
      throw LinoProviderFailure(
        "authenticationRequired", "Allow server AI before sending this request.")
    }
    return consent.epoch
  }
}
