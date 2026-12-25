import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import LanguageModelCore
@testable @_spi(Service) import ChatGPTAccount
@testable @_spi(Service) import ChatGPTText

// These fixtures qualify the real ModelClient/Account composition, not a live service.
@Test(arguments: [true, false])
func failedAccountDrainFailsModelProducerReceipt(expired: Bool) async throws {
  let account = ChatGPTAccountSession(profile: .codexSubscription,
    store: ReadOnlyCredentials(expired: expired), transport: UnprovedTransport())
  let client = try ChatGPTModelClient(account: account)
  let invocation = client.invocation(request: request(), onStarted: {})
  await #expect(throws: ModelExecutorDrainFailure.self) {
    for try await _ in invocation.events {}
  }
  await #expect(throws: ModelExecutorDrainFailure.self) { try await invocation.waitForCompletion() }
  await #expect(throws: ChatGPTTransportDrainFailure.self) { try await account.status() }
}

@Test func unsupportedHostDoesNotSilentlyCreateAnAccount() throws {
  #if !canImport(Security)
  #expect(throws: ChatGPTFailure(.invalidConfiguration)) {
    try ChatGPTAccountSession(credentialNamespace: "qualification.test")
  }
  #endif
}

@Test func settledAuthenticationFailureDoesNotBecomeFailedProducerDrain() async throws {
  let account = ChatGPTAccountSession(profile: .codexSubscription,
    store: ReadOnlyCredentials(expired: true), transport: UnprovedTransport(failsReceipt: false, status: 401))
  let client = try ChatGPTModelClient(account: account)
  let invocation = client.invocation(request: request(), onStarted: {})
  await #expect(throws: (any Error).self) { for try await _ in invocation.events {} }
  try await invocation.waitForCompletion()
}

private func request() -> ModelRequest {
  ModelRequest(sessionID: "account-completion", messages: [.init(role: .user, content: "Hello")], tools: [])
}
private struct ReadOnlyCredentials: ChatGPTCredentialStoring {
  let expired: Bool
  func load() throws -> ChatGPTTokenSet? {
    ChatGPTTokenSet(accessToken: "test-access", refreshToken: "test-refresh", idToken: "id",
      expiresAt: Date(timeIntervalSince1970: expired ? 1 : 4_000_000_000),
      account: ChatGPTAccount(accountID: "test-account", plan: nil, email: nil))
  }
  func save(_ value: ChatGPTTokenSet) throws { Issue.record("Unexpected credential save") }
  func delete() throws {} // no storage: this fixture only checks producer error separation
}
private struct UnprovedTransport: ChatGPTTransport {
  var failsReceipt = true
  var status = 200
  func stream(_ request: URLRequest, maxResponseBytes: Int) async throws
    -> AsyncThrowingStream<ChatGPTTransportElement, any Error> {
    try await invocation(request, maxResponseBytes: maxResponseBytes).events
  }
  func invocation(_ request: URLRequest, maxResponseBytes: Int) async throws -> ChatGPTTransportInvocation {
    let stream = AsyncThrowingStream<ChatGPTTransportElement, any Error> { continuation in
      continuation.yield(.response(statusCode: status, headers: [:]))
      continuation.yield(.body(Data("{}".utf8)))
      continuation.finish()
    }
    return ChatGPTTransportInvocation(events: stream, cancel: {}, waitForCompletion: {
      if failsReceipt { throw Unproved() }
    })
  }
  private struct Unproved: Error {}
}

private final class FixtureCredentials: ChatGPTCredentialStoring, @unchecked Sendable {
  private let lock = NSLock()
  private var current: ChatGPTTokenSet?
  func load() throws -> ChatGPTTokenSet? { lock.withLock { current } }
  func save(_ value: ChatGPTTokenSet) throws { lock.withLock { current = value } }
  func delete() throws { lock.withLock { current = nil } }
}

private actor ResponseFixture: ChatGPTTransport {
  let frames: [String]
  let postStatus: Int
  let onDrain: @Sendable () async throws -> Void
  private(set) var posts = 0

  init(_ frames: [String], postStatus: Int = 200, onDrain: @escaping @Sendable () async throws -> Void = {}) {
    self.frames = frames
    self.postStatus = postStatus
    self.onDrain = onDrain
  }

  func stream(_ request: URLRequest, maxResponseBytes: Int) async throws
    -> AsyncThrowingStream<ChatGPTTransportElement, any Error>
  {
    try await invocation(request, maxResponseBytes: maxResponseBytes).events
  }

  func invocation(_ request: URLRequest, maxResponseBytes: Int) async throws
    -> ChatGPTTransportInvocation
  {
    let post = request.httpMethod == "POST"
    if post { posts += 1 }
    let payload =
      post
      ? frames.map { "data: \($0)\n\n" }.joined()
      : #"{"models":[{"slug":"chosen","visibility":"list"}]}"#
    let events = AsyncThrowingStream<ChatGPTTransportElement, any Error> { sink in
      sink.yield(.response(statusCode: post ? postStatus : 200, headers: [:]))
      sink.yield(.body(Data(payload.utf8)))
      sink.finish()
    }
    return ChatGPTTransportInvocation(
      events: events, cancel: {},
      waitForCompletion: { [onDrain] in
        if post { try await onDrain() }
      })
  }
}

struct SubscriptionResponseTests {
  private let delta = #"{"type":"response.output_text.delta","delta":"ok"}"#
  private let done = #"{"type":"response.completed","response":{"id":"r","output":[]}}"#
  private let call =
    #"{"type":"function_call","id":"f","call_id":"call","name":"lookup","arguments":"{}"}"#
  private let message =
    #"{"type":"message","id":"m","content":[{"type":"output_text","text":"ok"}]}"#

  private func turn(model: String? = nil) -> ModelRequest {
    let tool = ModelTool(
      name: "lookup", description: "Read a value.", inputSchema: ["type": "object"])
    return ModelRequest(
      sessionID: "single", modelID: model, messages: [.init(role: .user, content: "Hello")],
      tools: [tool])
  }

  private func account(_ fixture: ResponseFixture) -> ChatGPTAccountSession {
    ChatGPTAccountSession(
      profile: .codexSubscription, store: ReadOnlyCredentials(expired: false), transport: fixture)
  }

  private func client(_ fixture: ResponseFixture) throws -> ChatGPTModelClient {
    try ChatGPTModelClient(account: account(fixture), model: .exact("chosen"), transport: fixture)
  }

  @Test func singleSubmissionDoesNotReplayOrRefreshOnUnauthorized() async throws {
    let fixture = ResponseFixture([], postStatus: 401)
    let text = ChatGPTTextSession(account: account(fixture))
    let client = try ChatGPTModelClient(text: text, model: .exact("chosen"), transport: fixture,
      retryAfterUnauthorized: false)
    await #expect(throws: ModelGenerationFailure.self) { try await client.generate(request: turn()) }
    #expect(await fixture.posts == 1)
  }

  @Test func conflictingRequestCannotDispatch() async throws {
    let fixture = ResponseFixture([delta, done])
    let exact = try client(fixture)
    let recommended = try ChatGPTModelClient(account: account(fixture), transport: fixture)
    for model in [exact, recommended] {
      await #expect(throws: ModelGenerationFailure.self) {
        try await model.generate(request: turn(model: "other"))
      }
    }
    #expect(await fixture.posts == 0)
  }

  @Test func clientCopiesCannotCrossAccounts() async throws {
    let fixture = ResponseFixture([delta, done])
    let credentials = FixtureCredentials()
    func change(_ id: String, token: String) throws {
      try credentials.save(
        ChatGPTTokenSet(
          accessToken: token, refreshToken: "fixture", idToken: "fixture",
          expiresAt: Date(timeIntervalSince1970: 4_000_000_000),
          account: ChatGPTAccount(accountID: id, plan: nil, email: nil)))
    }
    try change("first", token: "original")
    let account = ChatGPTAccountSession(
      profile: .codexSubscription, store: credentials, transport: fixture)
    let initial = try ChatGPTModelClient(account: account, transport: fixture)
    let copy = initial
    _ = try await initial.generate(request: turn())
    try change("first", token: "rotated")
    _ = try await copy.generate(request: turn())
    try change("second", token: "other")
    do {
      _ = try await copy.generate(request: turn())
      Issue.record("A client already used for another account was silently rebound.")
    } catch let error as ModelGenerationFailure {
      #expect(error.code == .authenticationRequired)
    }
    #expect(await fixture.posts == 2)
    let replacement = try ChatGPTModelClient(account: account, transport: fixture)
    _ = try await replacement.generate(request: turn())
    #expect(await fixture.posts == 3)
  }

  @Test func cancelledCallerCannotStartInference() async throws {
    let fixture = ResponseFixture([delta, done])
    let client = try client(fixture)
    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      await #expect(throws: CancellationError.self) { try await client.generate(request: turn()) }
      let operation = client.invocation(
        request: turn(),
        onStarted: {
          Issue.record("An already cancelled caller started inference.")
        })
      try await operation.waitForCompletion()
    }
    try await task.value
    #expect(await fixture.posts == 0)
  }

  @Test func invalidTerminalsNeverPublishCompletion() async throws {
    let itemDone = #"{"type":"response.output_item.done","item":\#(message)}"#
    let toolDone = #"{"type":"response.output_item.done","item":\#(call)}"#
    for frames in [
      [done],
      [#"{"type":"response.output_text.delta","delta":"  "}"#, done],
      [delta, #"{"type":"response.completed","response":{"id":"r","status":"failed"}}"#],
      [delta, #"{"type":"response.completed","response":{"id":"r","error":{"code":"broken"}}}"#],
      [delta, #"{"type":"response.completed","response":{"id":"r","model":"other"}}"#],
      [#"{"type":"response.created","response":{"id":"other"}}"#, delta, done],
      [#"{"type":"response.output_text.delta","response_id":"other","delta":"other"}"#, done],
      [delta, done, done],
      [delta, #"{"type":"response.completed","response":{"id":"r","output":[\#(call)]}}"#],
      [
        itemDone.replacingOccurrences(of: #""id":"m""#, with: #""id":"m","status":"failed""#), done,
      ],
      [
        itemDone.replacingOccurrences(of: #""id":"m""#, with: #""id":"m","status":"incomplete""#),
        done,
      ],
      [itemDone, #"{"type":"response.completed","response":{"id":"r","output":[\#(call)]}}"#],
      [toolDone, #"{"type":"response.completed","response":{"id":"r","output":[\#(message)]}}"#],
      [#"{"type":"response.completed","response":{"id":"r","output":[\#(call),\#(call)]}}"#],
    ] {
      let fixture = ResponseFixture(frames)
      let invocation = try client(fixture).invocation(request: turn(), onStarted: {})
      var completed = false
      do {
        for try await event in invocation.events {
          if case .completed = event { completed = true }
        }
        Issue.record("Expected failure for \(frames)")
      } catch is ModelGenerationFailure {}
      try await invocation.waitForCompletion()
      #expect(!completed)
      #expect(await fixture.posts == 1)
    }
  }

  @Test func filteredAndIncompleteTurnsCannotProposeTools() async throws {
    let tool = #"{"type":"response.output_item.done","item":\#(call)}"#
    let incomplete =
      #"{"type":"response.incomplete","response":{"id":"r","incomplete_details":{"reason":"max_output_tokens"}}}"#
    let refusal = #"{"type":"response.refusal.done","refusal":"refused"}"#
    let limited = try await client(ResponseFixture([tool, incomplete])).generate(request: turn())
    #expect(limited.toolCalls.isEmpty && limited.stopReason == .maxTokens)
    let filtered = try await client(ResponseFixture([tool, refusal, done])).generate(
      request: turn())
    #expect(filtered.toolCalls.isEmpty && filtered.stopReason == .contentFilter)
    let finished = try await client(ResponseFixture([tool, done])).generate(request: turn())
    #expect(finished.toolCalls.count == 1 && finished.stopReason == .toolUse)
    let partial = message.replacingOccurrences(
      of: #""id":"m""#, with: #""id":"m","status":"incomplete""#)
    let partialDone = #"{"type":"response.output_item.done","item":\#(partial)}"#
    let truncated = try await client(ResponseFixture([partialDone, incomplete])).generate(
      request: turn())
    #expect(truncated.content == "ok" && truncated.stopReason == .maxTokens)
    let interrupted = #"{"id":"f","type":"function_call","status":"incomplete","arguments":"{"}"#
    let partialTool = incomplete.replacingOccurrences(
      of: #""id":"r""#, with: #""id":"r","output":[\#(interrupted)]"#)
    let noCall = try await client(ResponseFixture([partialTool])).generate(request: turn())
    #expect(noCall.toolCalls.isEmpty && noCall.stopReason == .maxTokens)
  }

  @Test func matchingTerminalReconcilesOnceWithSparseEvents() async throws {
    let fixture = ResponseFixture([
      #"{"type":"response.created","response":{"id":"r","model":"chosen"}}"#,
      #"{"type":"response.output_item.done","item":\#(message)}"#,
      #"{"type":"response.output_item.done","item":\#(call)}"#,
      #"{"type":"response.completed","response":{"id":"r","status":"completed","error":null,"output":[\#(message),\#(call)]}}"#,
      "[DONE]",
    ])
    let result = try await client(fixture).generate(request: turn(model: "chosen"))
    #expect(result.content == "ok" && result.toolCalls.count == 1 && result.stopReason == .toolUse)
    let sparse = ResponseFixture([delta, done])
    let sparseTurn = try await client(sparse).generate(request: turn())
    #expect(sparseTurn.content == "ok")
  }

  @Test func logoutDuringDrainPreventsStaleCompletion() async throws {
    let session = account(ResponseFixture([]))
    let fixture = ResponseFixture([delta, done]) { try await session.signOut() }
    let client = try ChatGPTModelClient(account: session, transport: fixture)
    let invocation = client.invocation(request: turn(), onStarted: {})
    do {
      for try await event in invocation.events {
        if case .completed = event { Issue.record("Stale completion") }
      }
      Issue.record("Expected the revoked lease to fail")
    } catch let error as ModelGenerationFailure {
      #expect(error.code == .authenticationRequired)
    }
    try await invocation.waitForCompletion()
  }
}

#if canImport(Security) && canImport(Network) && canImport(CryptoKit)
@Test func directCatalogKeepsOnlyVisibleModelsInAccountOrder() throws {
  let data = Data(#"{"models":[{"slug":"b","visibility":"list"},{"slug":"c","visibility":"hide"},{"slug":"a","visibility":"list"}]}"#.utf8)
  #expect(try ChatGPTModelClient.visibleModels(data).map(\.slug) == ["b", "a"])
  #expect(throws: (any Error).self) { try ChatGPTModelClient.visibleModels(Data("{}".utf8)) }
}
#endif

@Test func subscriptionUsesOnlyTheLeadingSystemMessageAsInstructions() throws {
  let request = ModelRequest(sessionID: "single", messages: [
    .init(role: .system, content: "cite exactly"), .init(role: .user, content: "selected passage")
  ], tools: [])
  let data = try ChatGPTModelClient.body(model: "chosen", request: request)
  let wire = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(wire["instructions"] as? String == "cite exactly")
  let input = try #require(wire["input"] as? [[String: Any]])
  #expect(input.count == 1)
  #expect((input.first?["role"] as? String) == "user")
  #expect(input.first?["content"] as? String == "selected passage")
  #expect(wire["store"] as? Bool == false)
}
