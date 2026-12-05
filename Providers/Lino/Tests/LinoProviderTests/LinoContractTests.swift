import Foundation
import Testing
import LanguageModelCore
import LanguageModelRuntime
import RunoLinoTransport
@testable import LinoProvider

@Suite(.serialized)
struct LinoContractTests {
  private func connector(_ scenario: String) throws -> LinoProviderConnector {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [InferencePort.self]
    let endpoint = URL(string: "https://fixture.example/\(scenario)")!
    let route = try LinoProviderConfiguration(routeID: "fixture", revision: 7, endpoint: endpoint,
      catalogURL: URL(string: "https://fixture.example/\(["no-token-limit", "malformed-price"].contains(scenario) ? "models-" + scenario : "models")")!, allowedOrigins: ["https://fixture.example"])
    return try LinoProviderConnector(configuration: route,
      consentStoreURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"),
      client: AIInferenceClient(session: URLSession(configuration: config)))
  }

  @Test func readyCheckDoesNotFetchAnUnusedRemoteCatalog() async throws {
    let c = try connector("unused")
    InferencePort.capture.resetCatalog()
    try await c.grantConsent()
    #expect(try await c.availability() == .available)
    #expect(InferencePort.capture.catalogRequests == 0)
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
      #expect(error.modelFailureDetails["requestID"] == .string("fixture-request"))
      #expect(error.modelFailureDetails["retryAt"] != nil)
    }
    #expect(await access.runtime.status().phase == .idle)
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
    func resetCatalog() { lock.withLock { modelRequests = 0 } }
    func catalog() { lock.withLock { modelRequests += 1 } }
    func set(_ value: Data?) { lock.withLock { self.value = value } }
  }
  static let capture = Capture()
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let scenario = request.url!.lastPathComponent
    let body: String
    let status: Int
    if scenario.hasPrefix("models") {
      Self.capture.catalog()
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
      else if scenario == "tools" { status = 200; body = #"{"id":"r1","model":"liquid/lfm-3-1.7b:free","choices":[{"finish_reason":"tool_calls","message":{"content":null,"tool_calls":[{"id":"new-call","type":"function","function":{"name":"probe","arguments":"{}"}}]}}]}"# }
      else if scenario == "complete" || scenario == "no-token-limit" { status = 200; body = #"{"id":"r1","model":"liquid/lfm-3-1.7b:free","choices":[{"finish_reason":"stop","message":{"content":"hello"}}]}"# }
      else { status = 200; body = "{\"model\":\"liquid/lfm-3-1.7b:free\",\"choices\":[{\"finish_reason\":\"\(scenario == "length" ? "length" : "content_filter")\",\"message\":{\"content\":null}}]}" }
    }
    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
      headerFields: ["Content-Type":"application/json", "Retry-After":"20", "x-request-id":"fixture-request"])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}
