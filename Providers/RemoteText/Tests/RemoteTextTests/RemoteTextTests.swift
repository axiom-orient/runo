import ClaudeMessagesProvider
import Foundation
import LanguageModelCore
import LanguageModelRuntime
import Testing

private let modelID = "claude-sonnet-4-6"
private typealias Transport =
  @Sendable (Data) async throws -> (
    status: Int, contentType: String, body: Data
  )

private func reply(_ text: String = "42") throws -> Data {
  try JSONSerialization.data(withJSONObject: [
    "model": modelID, "type": "message", "id": "msg_fixture", "role": "assistant",
    "stop_reason": "end_turn", "content": [["type": "text", "text": text]],
  ])
}

private func runtime(send: @escaping Transport) throws -> ModelRuntime {
  let model = try ClaudeMessages.model(id: modelID, send: send)
  return try ModelRuntime(id: .init(rawValue: UUID().uuidString), model: model)
}

private let user = AgentMessage(role: .user, content: "17+25")
private let request = ModelRequest(sessionID: "call", modelID: modelID, messages: [user], tools: [])

private actor Recorder {
  private(set) var bodies: [Data] = []
  func record(_ body: Data) { bodies.append(body) }
}

@Test func bindingSeparatesCredentialsAndCopiesReuseTheSameLane() async throws {
  let store = ModelExecutorStore()
  let first = try ClaudeMessages.model(id: modelID) { _ in
    (200, "application/json", try reply("one"))
  }
  let second = try ClaudeMessages.model(id: modelID) { _ in
    (200, "application/json", try reply("two"))
  }
  let a = try await store.runtime(for: first)
  let copy = try await store.runtime(for: first)
  let b = try await store.runtime(for: second)
  #expect(a === copy)
  #expect(a !== b)
  #expect(a.providerID == "anthropic.messages")
  #expect(a.capabilities == .textOnly)
  #expect(try await a.generate(request).content == "one")
  #expect(try await b.generate(request).content == "two")
  try await store.shutdown()
}

@Test func sessionPreservesOrderedTextAndOneLeadingSystemInstruction() async throws {
  let log = Recorder()
  let model = try runtime { body in
    await log.record(body)
    return (200, "Application/JSON; charset=\"UTF-8\"", try reply())
  }
  let session = ModelSession(id: "chat", runtime: .owned(model))
  let rules = "  rules\n"
  let next = "  두 번째 질문\n\u{65}\u{301}  "
  _ = try await session.respond(to: [.init(role: .system, content: rules), user])
  _ = try await session.respond(to: [.init(role: .user, content: next)])
  try await session.close()
  let bodies = await log.bodies
  try #require(bodies.count == 2)
  let body = try #require(JSONSerialization.jsonObject(with: bodies[1]) as? [String: Any])
  #expect(Set(body.keys) == ["model", "max_tokens", "stream", "system", "messages"])
  #expect(body["model"] as? String == modelID)
  #expect(body["max_tokens"] as? Int == 4096)
  #expect(body["stream"] as? Bool == false)
  #expect(body["system"] as? String == rules)
  let messages = try #require(body["messages"] as? [[String: String]])
  #expect(messages.compactMap { $0["role"] } == ["user", "assistant", "user"])
  #expect(messages.compactMap { $0["content"] } == ["17+25", "42", next])
  let last = try #require(messages.last?["content"])
  #expect(last.utf8.elementsEqual(next.utf8))
}

@Test func rejectedRequestsCannotSend() async throws {
  let send: Transport = { _ in
    Issue.record("Unexpected provider invocation.")
    return (200, "application/json", try reply())
  }
  for id in ["", "gemini-4", "claude-sonnet", "claude-4-latest", "claude-4-auto", "claude-4/next"] {
    #expect(throws: ModelGenerationFailure.self) { try ClaudeMessages.model(id: id, send: send) }
  }
  let model = try runtime(send: send)
  let cancelled = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await model.generate(request)
  }
  await #expect(throws: CancellationError.self) { try await cancelled.value }
  let assistant = AgentMessage(role: .assistant, content: "earlier")
  let inputs: [[AgentMessage]] = [
    [.init(role: .user, content: " \n\t")], [assistant, user], [user, user], [user, assistant],
    [user, .init(role: .system, content: "late"), user],
    [user, .init(role: .tool, content: "result"), user],
    [user, .init(role: .assistant, content: "text", reasoningSummary: "private"), user],
  ]
  for messages in inputs {
    await #expect(throws: ModelGenerationFailure.self) {
      try await model.generate(.init(sessionID: "bad", messages: messages, tools: []))
    }
  }
  let tool = ModelTool(name: "lookup", description: "Find", inputSchema: .object([:]))
  await #expect(throws: ModelGenerationFailure.self) {
    try await model.generate(.init(sessionID: "bad", messages: [user], tools: [tool]))
  }
  let huge = AgentMessage(role: .user, content: String(repeating: "\u{1}", count: 24_000))
  let limits = try ModelGenerationLimits(maxMessageBytes: 32_000)
  await #expect(throws: ModelGenerationFailure.self) {
    try await model.generate(.init(sessionID: "big", messages: [huge], tools: [], limits: limits))
  }
  try await model.shutdown()
}

@Test func statusPrecedesBodyAndNeverRetries() async throws {
  let cases: [(Int, ModelGenerationErrorCode)] = [
    (401, .authenticationRequired), (403, .policyViolation), (429, .sourceUnavailable),
    (204, .transportFailure), (302, .transportFailure), (503, .transportFailure),
  ]
  for (status, expected) in cases {
    let log = Recorder()
    let model = try runtime { body in
      await log.record(body)
      return (status, "text/html", Data("private".utf8))
    }
    do {
      _ = try await model.generate(request)
      Issue.record("An error response became a successful turn.")
    } catch let failure as ModelGenerationFailure {
      #expect(failure.code == expected)
      #expect(!failure.message.contains("private"))
    }
    #expect(await log.bodies.count == 1)
    try await model.shutdown()
  }
}

@Test func opaqueErrorsArePrivateAndFailedDrainIsQuarantined() async throws {
  let failed = try runtime { _ in throw ModelGenerationFailure(.invalidRequest, "private") }
  do {
    _ = try await failed.generate(request)
    Issue.record("An unexpected error returned success.")
  } catch let failure as ModelGenerationFailure {
    #expect(failure.code == .transportFailure)
    #expect(!failure.message.contains("private"))
  }
  try await failed.shutdown()
  let log = Recorder()
  let unproved = try runtime { body in
    await log.record(body)
    throw ModelExecutorDrainFailure("private")
  }
  await #expect(throws: ModelRuntimeFailure.self) { try await unproved.generate(request) }
  #expect(await unproved.status().failure?.code == .nativeDrainFailed)
  await #expect(throws: ModelRuntimeFailure.self) { try await unproved.generate(request) }
  #expect(await log.bodies.count == 1)
}

@Test func cancellationCannotCommitALateResultOrPoisonTheNextTurn() async throws {
  let log = Recorder()
  let signal = AsyncStream<Void>.makeStream()
  let model = try runtime { body in
    await log.record(body)
    if await log.bodies.count == 1 {
      signal.continuation.finish()
      try? await Task.sleep(for: .seconds(10))
    }
    return (200, "application/json", try reply())
  }
  let session = ModelSession(id: "cancel", runtime: .owned(model))
  let pending = Task {
    defer { signal.continuation.finish() }
    return try await session.respond(to: [user])
  }
  for await _ in signal.stream {}
  pending.cancel()
  await #expect(throws: CancellationError.self) { try await pending.value }
  #expect(await session.transcript.isEmpty)
  #expect(await model.status().phase == .idle)
  #expect(try await session.respond(to: [user]).content == "42")
  #expect(await log.bodies.count == 2)
  try await session.close()
}

@Test func limitsMeasureUTF8WithoutTruncation() async throws {
  let model = try runtime { _ in (200, "application/json", try reply("🌙")) }
  for bytes in [3, 4] {
    let input = ModelRequest(
      sessionID: "bytes", messages: [user], tools: [], maxOutputBytes: bytes)
    if bytes == 4 {
      #expect(try await model.generate(input).content == "🌙")
    } else {
      await #expect(throws: ModelGenerationFailure.self) { try await model.generate(input) }
    }
  }
  try await model.shutdown()
  let big = try runtime { _ in (200, "application/json", Data(repeating: 32, count: 131_073)) }
  do {
    _ = try await big.generate(request)
    Issue.record("An oversized body passed.")
  } catch let error as ModelGenerationFailure {
    #expect(error.code == .limitExceeded)
  }
  try await big.shutdown()
}
