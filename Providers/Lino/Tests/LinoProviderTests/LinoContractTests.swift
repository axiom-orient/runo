import Foundation
import Testing
import LanguageModelCore
import LanguageModelRuntime
import RunoLinoTransport
@testable import LinoProvider

@Suite(.serialized)
struct LinoContractTests {
  private func connector(_ scenario: String, sharing file: URL? = nil) throws
    -> LinoProviderConnector
  {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [InferencePort.self]
    let endpoint = URL(string: "https://fixture.example/\(scenario)")!
    let route = try LinoProviderConfiguration(
      routeID: "fixture", revision: 7, endpoint: endpoint,
      catalogURL: URL(string: "https://fixture.example/models-\(scenario)")!,
      allowedOrigins: ["https://fixture.example"])
    return try LinoProviderConnector(
      configuration: route,
      consentStoreURL: file
        ?? FileManager.default.temporaryDirectory.appendingPathComponent(
          UUID().uuidString + ".json"),
      client: AIInferenceClient(session: URLSession(configuration: config)))
  }

  @Test func sharedConsentCannotReactivateAnOldRuntime() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let owner = try connector("complete", sharing: file)
    try await owner.grantConsent()
    let settings = try connector("complete", sharing: file)
    InferencePort.capture.set(nil)
    InferencePort.capture.resetCatalog()
    let old = try await owner.acquireRuntime(modelID: nil)
    let request = ModelRequest(
      sessionID: "shared", messages: [.init(role: .user, content: "hello")], tools: [])

    let original = try Data(contentsOf: file)
    try await settings.grantConsent()
    #expect(try Data(contentsOf: file) == original)
    try await settings.revokeConsent()
    #expect(await owner.consentStatus() == .denied)
    #expect(try await owner.availability() != .available)
    await #expect(throws: LinoProviderFailure.self) { _ = try await owner.models() }
    await #expect(throws: LinoProviderFailure.self) { _ = try await old.runtime.generate(request) }
    #expect(InferencePort.capture.catalogRequests == 1)
    #expect(InferencePort.capture.body == nil)

    try await settings.grantConsent()
    #expect(await owner.consentStatus() == .allowed)
    #expect(try await owner.availability() == .available)
    await #expect(throws: LinoProviderFailure.self) { _ = try await old.runtime.generate(request) }
    #expect(InferencePort.capture.body == nil)
    try await old.release()
    let fresh = try await owner.acquireRuntime(modelID: nil)
    #expect(InferencePort.capture.catalogRequests == 2)
    #expect(try await fresh.runtime.generate(request).content == "hello")
    try await fresh.release()
    try await settings.revokeConsent()
    try await owner.grantConsent()
    try await settings.revokeConsent()
    #expect(await owner.consentStatus() == .denied)
  }

  @Test func missingOrUnreadableGrantRequiresExplicitConsent() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let owner = try connector("complete", sharing: file)
    InferencePort.capture.resetCatalog()
    try await owner.grantConsent()
    let oldFormat = try JSONSerialization.data(withJSONObject: [
      "origin": owner.configuration.recipient,
      "fingerprint": owner.configuration.fingerprint, "allowed": true,
    ])
    for bytes in [nil, oldFormat, Data("not a grant".utf8)] {
      if let bytes {
        try bytes.write(to: file, options: .atomic)
      } else {
        try FileManager.default.removeItem(at: file)
      }
      #expect(await owner.consentStatus() == .notRequested)
      await #expect(throws: LinoProviderFailure.self) { _ = try await owner.models() }
      let settings = try connector("complete", sharing: file)
      #expect(try await settings.availability() == .authenticationRequired)
      #expect((try? Data(contentsOf: file)) == bytes)
      try await settings.grantConsent()
      #expect(await owner.consentStatus() == .allowed)
    }
    #expect(InferencePort.capture.catalogRequests == 0)
  }

  @Test func readyCheckDoesNotFetchAnUnusedRemoteCatalog() async throws {
    let c = try connector("unused")
    InferencePort.capture.resetCatalog()
    try await c.grantConsent()
    #expect(try await c.availability() == .available)
    #expect(InferencePort.capture.catalogRequests == 0)
  }

  @Test func catalogRequiresCurrentConsentEvenWhenCached() async throws {
    let c = try connector("consent")
    InferencePort.capture.resetCatalog()
    await #expect(throws: LinoProviderFailure.self) { try await c.models() }
    #expect(InferencePort.capture.catalogRequests == 0)
    try await c.grantConsent()
    #expect(try await c.models().count == 1)
    try await c.grantConsent()
    #expect(try await c.models().count == 1)
    #expect(InferencePort.capture.catalogRequests == 1)
    let cancelled = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await c.models()
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    try await c.revokeConsent()
    await #expect(throws: LinoProviderFailure.self) { try await c.models() }
    #expect(InferencePort.capture.catalogRequests == 1)
    try await c.grantConsent()
    #expect(try await c.models().count == 1)
    #expect(InferencePort.capture.catalogRequests == 2)
  }

  private func heldRequest() async throws -> InferencePort {
    let timeout = ContinuousClock.now + .seconds(5)
    while InferencePort.capture.held == nil, ContinuousClock.now < timeout {
      try await Task.sleep(for: .milliseconds(5))
    }
    return try #require(InferencePort.capture.held)
  }

  @Test func lateAnswerIsRejectedAfterRevocationInAnotherWindow() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let owner = try connector("late-answer", sharing: file)
    let settings = try connector("late-answer", sharing: file)
    InferencePort.capture.resetCatalog()
    try await owner.grantConsent()
    let access = try await owner.acquireRuntime(modelID: nil)
    let request = ModelRequest(
      sessionID: "late", messages: [.init(role: .user, content: "hello")], tools: [])
    let result = Task { try await access.runtime.generate(request) }
    defer { result.cancel() }
    let held = try await heldRequest()
    try await settings.revokeConsent()
    try await settings.grantConsent()
    held.reply(
      status: 200,
      body:
        #"{"id":"r1","model":"liquid/lfm-3-1.7b:free","choices":[{"finish_reason":"stop","message":{"content":"hello"}}]}"#
    )
    await #expect(throws: LinoProviderFailure.self) { _ = try await result.value }
    try await access.release()
  }

  @Test func lateCatalogCannotReplaceANewConsentGeneration() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let c = try connector("late", sharing: file)
    let settings = try connector("late", sharing: file)
    InferencePort.capture.resetCatalog()
    try await c.grantConsent()
    let first = Task { try await c.models() }
    defer { first.cancel() }
    let held = try await heldRequest()
    try await settings.revokeConsent()
    try await settings.grantConsent()
    let latest = try await c.models()
    #expect(latest.count == 1)
    held.reply(status: 200, body: #"{"data":[]}"#)
    await #expect(throws: LinoProviderFailure.self) { try await first.value }
    #expect(try await c.models().map(\.id) == latest.map(\.id))
    #expect(try await c.availability() == .available)
    #expect(InferencePort.capture.catalogRequests == 2)
  }

  @Test func fullRequestAndToolResultKeepTheirRolesAndLimits() async throws {
    let connector = try connector("tools")
    #expect(try await connector.availability() == .authenticationRequired)
    try await connector.grantConsent()
    let access = try await connector.acquireRuntime(modelID: nil)
    let schema: JSONValue = .object(["type": .string("object")])
    let request = ModelRequest(sessionID: "full-contract", messages: [
      .init(role: .system, content: "SOUL MUST REMAIN SYSTEM"),
      .init(role: .user, content: "original"),
      .init(role: .assistant, content: "", toolCalls: [.init(id: "old-call", name: "probe", arguments: .object([:]))]),
      .init(role: .tool, content: "UI text", toolCallID: "old-call", toolName: "probe",
        metadata: ["output": .object(["marker": .string("structured-result")]), "isError": .bool(false)]),
      .init(role: .user, content: "continue"),
    ], tools: [.init(name: "probe", description: "Probe", inputSchema: schema)],
      metadata: ["lino.maxOutputTokens": .integer(37)], outputFormat: .jsonObject(schema: schema))
    let result = try await access.runtime.generate(request)
    #expect(result.toolCalls.first?.name == "probe")
    let body = try #require(InferencePort.capture.body)
    let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    let messages = try #require(object["messages"] as? [[String: Any]])
    #expect(messages.compactMap { $0["role"] as? String } == ["system", "user", "assistant", "tool", "user"])
    #expect(messages[0]["content"] as? String == "SOUL MUST REMAIN SYSTEM")
    #expect((messages[3]["content"] as? String)?.contains("structured-result") == true)
    #expect(messages[3]["tool_call_id"] as? String == "old-call")
    #expect(object["max_tokens"] as? Int == 37)
    #expect(object["stream"] as? Bool == false)
    #expect(result.metadata["routingRevision"] == .integer(7))
    try await access.release()
  }

  @Test func rateLimitIsARequestFailureAndStillDrains() async throws {
    let c = try connector("rate-limit"); try await c.grantConsent()
    let access = try await c.acquireRuntime(modelID: nil)
    do {
      _ = try await access.runtime.generate(ModelRequest(sessionID: "limited", messages: [.init(role: .user, content: "hello")], tools: []))
      Issue.record("429 must not complete")
    } catch let error as any ModelClientFailure {
      #expect(error.modelFailureCode == "rateLimited")
      #expect(error.modelFailureDetails["code"] == .string("rate_limit_exceeded"))
      #expect(error.modelFailureDetails["parameter"] == .string("model"))
      #expect(error.modelFailureDetails["status"] == .integer(429))
      #expect(error.modelFailureDetails["requestID"] == .string("fixture-request"))
      #expect(error.modelFailureDetails["retryAt"] != nil)
    }
    #expect(await access.runtime.status().phase == .idle)
    try await access.release()
  }

  @Test(arguments: ["raw-error", "bad-fields", "bad-refusal"])
  func remoteErrorContentCannotEnterFailureDetails(_ scenario: String) async throws {
    let c = try connector(scenario)
    try await c.grantConsent()
    let access = try await c.acquireRuntime(modelID: nil)
    let input = ModelRequest(
      sessionID: "private", messages: [.init(role: .user, content: "ok")], tools: [])
    do {
      _ = try await access.runtime.generate(input)
      Issue.record("An error document must never become a successful completion.")
    } catch let failure as LinoProviderFailure {
      let details = failure.modelFailureDetails
      #expect(details["status"] == .integer(scenario == "bad-refusal" ? 200 : 429))
      #expect(details["retryAt"] != nil)
      #expect(details["requestID"] == nil)
      #expect(details["responseID"] == nil)
      #expect(details["parameter"] == nil)
      #expect(details["code"] == (scenario == "bad-refusal" ? .string("content_filter") : nil))
      #expect(!String(reflecting: failure).contains("private"))
    }
    try await access.release()
  }

  @Test func unsupportedTokenLimitIsRejectedBeforeDispatch() async throws {
    let c = try connector("no-token-limit"); try await c.grantConsent()
    let access = try await c.acquireRuntime(modelID: nil)
    InferencePort.capture.set(nil)
    do {
      _ = try await access.runtime.generate(ModelRequest(sessionID: "unsupported-limit",
        messages: [.init(role: .user, content: "hello")], tools: [],
        metadata: ["lino.maxOutputTokens": .integer(37)]))
      Issue.record("An unsupported token limit must fail before HTTP dispatch")
    } catch let error as ModelGenerationFailure {
      #expect(error.code == .invalidRequest)
    } catch {
      Issue.record(error)
    }
    #expect(InferencePort.capture.body == nil)
    #expect(await access.runtime.status().phase == .idle)
    try await access.release()
  }

  @Test func sameCatalogHasAStableFingerprint() async throws {
    let c = try connector("complete"); try await c.grantConsent()
    var fingerprints: [JSONValue?] = []
    for _ in 0..<2 {
      let access = try await c.acquireRuntime(modelID: nil)
      let turn = try await access.runtime.generate(ModelRequest(sessionID: "catalog-identity",
        messages: [.init(role: .user, content: "hello")], tools: []))
      fingerprints.append(turn.metadata["catalogFingerprint"])
      try await access.release()
    }
    #expect(fingerprints[0] == fingerprints[1])
    #expect(fingerprints[0] == .string("2b9aa8f1885669e5a81638e0527179646db1ef540007ae35241754481acd7053"))
  }

  @Test(arguments: ["length", "refusal"])
  func incompleteOrRefusedOutputDoesNotBecomeSuccess(_ scenario: String) async throws {
    let c = try connector(scenario); try await c.grantConsent(); let access = try await c.acquireRuntime(modelID: nil)
    await #expect(throws: (any Error).self) {
      _ = try await access.runtime.generate(ModelRequest(sessionID: scenario, messages: [.init(role: .user, content: "hello")], tools: []))
    }
    #expect(await access.runtime.status().phase == .idle)
    try await access.release()
  }

  @Test func originChangeCannotReuseConsent() async throws {
    #expect(throws: LinoProviderFailure.self) {
      try LinoProviderConfiguration(routeID: "remote", revision: 2,
        endpoint: URL(string: "https://unapproved.example/chat")!,
        catalogURL: URL(string: "https://unapproved.example/models")!, allowedOrigins: ["https://fixture.example"])
    }
  }

  @Test func malformedCatalogPriceCannotAdmitAModelOrDispatchInference() async throws {
    let c = try connector("malformed-price"); try await c.grantConsent()
    InferencePort.capture.set(nil)
    #expect(try await c.models().isEmpty)
    await #expect(throws: LinoProviderFailure.self) { _ = try await c.acquireRuntime(modelID: nil) }
    #expect(InferencePort.capture.body == nil)
  }

  @Test(arguments: ["0", "0.000", "0e-9", "-0.0", "0invalid", "0.00 USD", "0.001", "1e-999999", "", "0\n"])
  func freePricesRequireACompleteZeroNumber(_ price: String) throws {
    let model = try JSONDecoder().decode(AIInferenceModel.self, from: JSONSerialization.data(withJSONObject: [
      "id": "fixture:free", "pricing": ["prompt": price, "completion": "0"]
    ]))
    #expect(model.pricing?.isFree == ["0", "0.000", "0e-9", "-0.0"].contains(price))
  }
}

private final class InferencePort: URLProtocol, @unchecked Sendable {
  final class Capture: @unchecked Sendable {
    private let lock = NSLock(); private var value: Data?
    private var modelRequests = 0
    var body: Data? { lock.withLock { value } }
    var catalogRequests: Int { lock.withLock { modelRequests } }
    private weak var delayed: InferencePort?
    var held: InferencePort? { lock.withLock { delayed } }
    func hold(_ request: InferencePort) { lock.withLock { delayed = request } }
    func resetCatalog() {
      lock.withLock {
        modelRequests = 0
        delayed = nil
      }
    }
    func catalog(_ request: InferencePort, delayFirst: Bool) -> Bool {
      lock.withLock {
        modelRequests += 1
        guard delayFirst, modelRequests == 1 else { return false }
        delayed = request
        return true
      }
    }
    func set(_ value: Data?) { lock.withLock { self.value = value } }
  }
  static let capture = Capture()
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let scenario = request.url!.lastPathComponent
    if scenario == "late-answer" {
      Self.capture.hold(self)
      return
    }
    let body: String
    let status: Int
    if scenario.hasPrefix("models") {
      if Self.capture.catalog(self, delayFirst: scenario == "models-late") { return }
      status = 200
      body = #"{"data":[{"id":"liquid/lfm-3-1.7b:free","name":"LFM3","context_length":32768,"pricing":{"prompt":"0","completion":"0"},"supported_parameters":["tools","response_format","structured_outputs"TOKEN_PARAMETER]}]}"#
        .replacingOccurrences(of: "TOKEN_PARAMETER", with: scenario == "models-no-token-limit" ? "" : ",\"max_tokens\"")
        .replacingOccurrences(of: "\"prompt\":\"0\"", with: scenario == "models-malformed-price" ? "\"prompt\":\"0invalid\"" : "\"prompt\":\"0\"")
    } else {
      var data = request.httpBody
      if data == nil, let stream = request.httpBodyStream {
        stream.open(); defer { stream.close() }; var bytes = Data(); var chunk = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable { let n = stream.read(&chunk, maxLength: chunk.count); if n <= 0 { break }; bytes.append(contentsOf: chunk.prefix(n)) }; data = bytes
      }
      Self.capture.set(data)
      if scenario == "rate-limit" { status = 429; body = #"{"error":{"code":"rate_limit_exceeded","param":"model"}}"# }
      else if scenario == "raw-error" {
        status = 429
        body = #"{"error":"private-message"}"#
      } else if scenario == "bad-fields" {
        status = 429
        body = #"{"error":{"code":"private payload","param":"private\nline","message":"private"}} "#
      } else if scenario == "bad-refusal" {
        status = 200
        body =
          #"{"id":"private text","model":"liquid/lfm-3-1.7b:free","choices":[{"finish_reason":"content_filter","message":{"refusal":"private"}}]}"#
      }
      else if scenario == "tools" { status = 200; body = #"{"id":"r1","model":"liquid/lfm-3-1.7b:free","choices":[{"finish_reason":"tool_calls","message":{"content":null,"tool_calls":[{"id":"new-call","type":"function","function":{"name":"probe","arguments":"{}"}}]}}]}"# }
      else if scenario == "complete" || scenario == "no-token-limit" { status = 200; body = #"{"id":"r1","model":"liquid/lfm-3-1.7b:free","choices":[{"finish_reason":"stop","message":{"content":"hello"}}]}"# }
      else { status = 200; body = "{\"model\":\"liquid/lfm-3-1.7b:free\",\"choices\":[{\"finish_reason\":\"\(scenario == "length" ? "length" : "content_filter")\",\"message\":{\"content\":null}}]}" }
    }
    reply(status: status, body: body)
  }

  func reply(status: Int, body: String) {
    let invalidID = ["raw-error", "bad-fields", "bad-refusal"].contains(
      request.url!.lastPathComponent)
    let requestID = invalidID ? String(repeating: "private", count: 32) : "fixture-request"
    let response = HTTPURLResponse(
      url: request.url!, statusCode: status, httpVersion: nil,
      headerFields: [
        "Content-Type": "application/json", "Retry-After": "20", "x-request-id": requestID,
      ])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
