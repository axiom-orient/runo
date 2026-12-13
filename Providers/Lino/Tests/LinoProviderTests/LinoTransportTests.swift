import Foundation
import LanguageModelCore
import RunoLinoTransport
import Testing

@testable import LinoProvider

@Suite(.serialized)
struct LinoTransportTests {
  private let model = "café:free"

  private func url(_ scenario: String) -> URL {
    URL(string: "https://transport.invalid/\(scenario)")!
  }

  private func transport(queue: OperationQueue? = nil) -> AIInferenceClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [ChunkPort.self]
    return AIInferenceClient(
      session: URLSession(configuration: configuration, delegate: nil, delegateQueue: queue))
  }

  private func waitFor(_ condition: () -> Bool) async throws {
    let timeout = ContinuousClock.now + .seconds(5)
    while !condition(), ContinuousClock.now < timeout {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(condition())
  }

  private func reply(_ scenario: String) async throws -> AIInferenceReply {
    let input = AIInferenceRequest(
      model: model, messages: [.init(role: .user, content: "test")], deadline: .seconds(2))
    return try await transport().complete(input, endpoint: url(scenario))
  }

  @Test func exactLimitAndAbsentLengthAreAcceptedForBothRoutes() async throws {
    #expect(try await transport().models(at: url("catalog")).first?.id == model)
    #expect(try await reply("exact").text == "ok")
  }

  @Test(arguments: ["header", "chunks"])
  func oversizedBodiesAreCancelledWithoutWaitingForEOF(_ scenario: String) async throws {
    await #expect(throws: MobileAIError.inferenceEventTooLarge) {
      try await reply(scenario)
    }
    // URLProtocol.stopLoading is delivered on its own queue, independent of the task delegate.
    try await waitFor { ChunkPort.state.stopped(scenario) }
  }

  @Test func rejectsAnOversizedCatalog() async {
    await #expect(throws: MobileAIError.inferenceEventTooLarge) {
      try await transport().models(at: url("large-catalog"))
    }
  }

  @Test func injectedSessionCannotFollowARedirect() async {
    await #expect(throws: AIServiceError.self) { try await reply("redirect") }
    #expect(!ChunkPort.state.started("escaped"))
  }

  @Test(arguments: [
    "wrong-model", "tool-model", "wrong-role", "null-role", "wrong-mime", "partial",
  ])
  func rejectsAnotherModelOrInvalidEnvelope(_ scenario: String) async {
    await #expect(throws: MobileAIError.malformedResponse) { try await reply(scenario) }
  }

  @Test func cancelledHTTPWaitsForTheNativeTask() async throws {
    let queue = OperationQueue()
    let client = transport(queue: queue)
    let endpoint = url("hold")
    let request = Task {
      defer { ChunkPort.state.didStop("catalog-caller") }
      return try await client.models(at: endpoint)
    }
    defer {
      queue.isSuspended = false
      request.cancel()
    }
    try await waitFor { ChunkPort.state.started("hold") }
    queue.isSuspended = true
    request.cancel()
    try await waitFor { ChunkPort.state.stopped("hold") }
    #expect(!ChunkPort.state.stopped("catalog-caller"))
    queue.isSuspended = false
    await #expect(throws: CancellationError.self) { try await request.value }
    #expect(ChunkPort.state.stopped("catalog-caller"))
  }

  @Test func directCancellationJoinsTheProducerEvenBeforeHTTP() async throws {
    let ready = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let producer = Task { for await _ in release.stream { return } }
    defer { producer.cancel() }
    let route = try LinoProviderConfiguration(
      routeID: "test", revision: 1, endpoint: url("unexpected"), catalogURL: url("catalog"),
      allowedOrigins: ["https://transport.invalid"])
    let client = LinoModelClient(
      descriptor: .init(id: model, providerID: "fixture", capabilities: .textOnly),
      wireModel: model, configuration: route, client: transport(),
      catalogFingerprint: "example", supportsTokenLimit: false,
      authorize: {
        ready.continuation.yield()
        await producer.value
      })
    let request = ModelRequest(
      sessionID: "direct", messages: [.init(role: .user, content: "hello")], tools: [])
    let finished = ChunkPort.State()
    let caller = Task {
      defer {
        ready.continuation.finish()
        finished.didStop("caller")
      }
      return try await client.generate(request: request)
    }
    for await _ in ready.stream { break }
    caller.cancel()
    try await Task.sleep(for: .milliseconds(100))
    #expect(!finished.stopped("caller"))
    release.continuation.finish()
    await #expect(throws: ModelGenerationFailure.self) { try await caller.value }
    #expect(!ChunkPort.state.started("unexpected"))
  }
}

/// A suspended response intentionally never sends EOF. Only cancellation can settle its task.
private final class ChunkPort: URLProtocol, @unchecked Sendable {
  final class State: @unchecked Sendable {
    private let lock = NSLock()
    private var starts: Set<String> = []
    private var stops: Set<String> = []

    func didStart(_ key: String) { lock.withLock { _ = starts.insert(key) } }
    func didStop(_ key: String) { lock.withLock { _ = stops.insert(key) } }
    func started(_ key: String) -> Bool { lock.withLock { starts.contains(key) } }
    func stopped(_ key: String) -> Bool { lock.withLock { stops.contains(key) } }
  }

  static let state = State()
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() { Self.state.didStop(request.url!.lastPathComponent) }

  override func startLoading() {
    let url = request.url!
    let key = url.lastPathComponent
    Self.state.didStart(key)
    if key == "hold" { return }
    if key == "redirect" {
      let to = URL(string: "https://elsewhere.invalid/escaped")!
      let redirect = HTTPURLResponse(
        url: url, statusCode: 307, httpVersion: nil, headerFields: ["Location": to.absoluteString])!
      client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: to), redirectResponse: redirect)
      return
    }

    let limit = 4 * 1024 * 1024
    let mime = key == "wrong-mime" ? "text/html" : "application/json; charset=utf-8"
    var headers = ["Content-Type": mime]
    if key == "header" { headers["Content-Length"] = String(limit + 1) }
    let response = HTTPURLResponse(
      url: url, statusCode: key == "partial" ? 206 : 200, httpVersion: nil, headerFields: headers)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if key == "header" { return }
    let body: String
    if key == "catalog" || key == "large-catalog" {
      body = #"{"data":[{"id":"café:free"}]}"#
    } else if key == "tool-model" {
      body = """
        {"model":"paid","choices":[{"finish_reason":"tool_calls","message":{"tool_calls":[
          {"id":"c","type":"function","function":{"name":"f","arguments":"{}"}}]}}]}
        """
    } else {
      let id = key == "wrong-model" ? "cafe\u{301}:free" : "café:free"
      let role = key == "null-role" ? "null" : (key == "wrong-role" ? #""user""# : #""assistant""#)
      body = """
        {"model":"\(id)","choices":[{"finish_reason":"stop","message":{"role":\(role),"content":"ok"}}]}
        """
    }
    client?.urlProtocol(self, didLoad: Data(body.utf8))
    if ["exact", "chunks", "catalog", "large-catalog"].contains(key) {
      client?.urlProtocol(self, didLoad: Data(repeating: 32, count: limit - body.utf8.count))
      if key == "chunks" || key == "large-catalog" {
        client?.urlProtocol(self, didLoad: Data([32]))
      }
      if key == "chunks" { return }
    }
    client?.urlProtocolDidFinishLoading(self)
  }
}
