import Foundation
import Testing
import LanguageModelCore
import LanguageModelRuntime
@testable import FolioReadingAgent

private let quotes = ["주말 수영 불가", "토요일 15시 수영은 회원만 가능"]
private let question = "토요일 15시에 수영할 수 있나?"
private let reply = #"{"answer":"회원만 가능하다.","citations":[{"number":2,"quote":"회원만 가능"}]}"#
private let model = ModelDescriptor(id: "test", providerID: "fixture", capabilities: .textOnly)

@Test func supplementaryInputCannotBecomeACitation() throws {
  let original = try ReadingPrompt(question: question, quotes: quotes, remote: true, model: model)
  let text = ModelContentPart.text("unverified attachment")
  let photo = ModelContentPart.image(.init(mimeType: "image/jpeg", data: Data([1, 2])))
  let vision = ModelDescriptor(id: "test", providerID: "fixture", capabilities: [.textInput, .textOutput, .imageInput])
  let request = try ReadingPrompt(question: question, quotes: quotes, remote: true, model: vision,
                                  attachments: [text, photo])
  let large = ModelContentPart.image(.init(mimeType: "image/jpeg", data: Data(count: 2 * 1024 * 1024)))
  let full = try ReadingPrompt(question: question, quotes: quotes, remote: true, model: vision,
                               attachments: Array(repeating: large, count: 4))
  #expect(full.request.messages[1].contentParts.count == 5)
  #expect(throws: ReadingFailure.self) {
    try ReadingPrompt(question: question, quotes: quotes, remote: true, model: vision,
                      attachments: Array(repeating: large, count: 5))
  }
  #expect(request.digest != original.digest)
  #expect(Array(request.request.messages[1].contentParts.dropFirst()) == [text, photo])
  #expect(throws: ReadingFailure.self) {
    try request.parse(.init(content: reply.replacingOccurrences(of: "회원만 가능", with: "unverified attachment")))
  }
  #expect(throws: ReadingFailure.self) {
    try ReadingPrompt(question: question, quotes: quotes, remote: true, model: model, attachments: [photo])
  }
}

@Test func isolatedPromptsAndExactReferences() throws {
  let direct = try ReadingPrompt(question: question, quotes: quotes, remote: true, model: model)
  let local = try ReadingPrompt(question: question, quotes: quotes, remote: false, model: model)
  #expect(direct.digest != local.digest)
  #expect(direct.request.messages[1].content == local.request.messages[1].content)
  #expect(direct.request.tools.isEmpty && direct.request.messages.count == 2)
  let input = try #require(JSONSerialization.jsonObject(with: Data(direct.request.messages[1].content.utf8)) as? [String: Any])
  #expect(Set(input.keys) == ["question", "passages"])
  let passages = try #require(input["passages"] as? [[String: Any]])
  #expect(passages.count == 2 && passages.allSatisfy { Set($0.keys) == ["text", "number"] })
  let value = try direct.parse(.init(content: reply))
  #expect(value.indices == [1] && value.producer == "fixture/test")
  #expect(value.citations.map(\.quote) == ["회원만 가능"])
  for mismatch in [#"{"answer":"중복","citations":[{"number":2,"quote":"회원만"},{"number":2,"quote":"가능"}]}"#,
                   reply.replacingOccurrences(of: "회원만 가능", with: "비회원도 가능"),
                   reply.replacingOccurrences(of: #""number":2"#, with: #""number":1"#),
                   reply.replacingOccurrences(of: #""quote":"회원만 가능""#, with: #""quote":"  ""#)] {
    #expect(throws: ReadingFailure.self) { try direct.parse(.init(content: mismatch)) }
  }
  #expect(throws: ReadingFailure.self) { try local.parse(.init(content: reply, stopReason: .maxTokens)) }
  for numbers in ["", "0", "-1", "3", "true", "1.9", "\"1\""] {
    let bad = reply.replacingOccurrences(of: #""number":2"#, with: #""number":"# + numbers)
    #expect(throws: ReadingFailure.self) { try direct.parse(.init(content: bad)) }
  }
  #expect(throws: ReadingFailure.self) { try local.parse(.init(content: #"{"answer":"","citations":[]}"#)) }
  #expect(throws: ReadingFailure.self) {
    try ReadingPrompt(question: question, quotes: [String(repeating: "수", count: 1500)], remote: false, model: model)
  }
}

private actor Probe {
  var checks = 0
  var releases = 0
  func check(failAt: Int) throws {
    checks += 1
    if checks == failAt { throw CancellationError() }
  }
  func release() { releases += 1 }
}

private struct Fixture: ModelProviderConnector, ModelClient {
  let descriptor: ModelProviderDescriptor
  let probe: Probe
  var failure: ModelGenerationFailure?
  let providerID = "fixture"
  var modelDescriptor: ModelDescriptor? { model }
  func availability() async throws -> ModelProviderAvailability { .available }
  func models() async throws -> [ModelDescriptor] { [model] }
  func acquireRuntime(modelID: String?) async throws -> ModelRuntimeAccess {
    .owned(try ModelRuntime(id: .init(rawValue: "test.read"), client: self, cleanup: { await probe.release() }))
  }
  func generate(request: ModelRequest) async throws -> ModelTurn {
    if let failure { throw failure }
    return .init(content: reply)
  }
  func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
    AsyncThrowingStream { continuation in
      continuation.yield(.started(descriptor: model))
      if let failure { continuation.finish(throwing: failure); return }
      continuation.yield(.completed(.init(content: reply)))
      continuation.finish()
    }
  }
}

@Test func deadlineReleasesRuntimeAndReportsActionableNotice() async throws {
  let probe = Probe()
  let fixture = Fixture(descriptor: try .init(id: "fixture", displayName: "Fixture", kind: .onDevice),
    probe: probe, failure: .init(.deadlineExceeded, "internal diagnostic"))
  do {
    _ = try await FolioReadingAgent.run(provider: fixture, question: question, quotes: quotes,
      modelID: nil, validate: { try await probe.check(failAt: 0) })
    Issue.record("Expected a timeout")
  } catch ReadingFailure.timedOut {
    #expect(ReadingFailure.timedOut.localizedDescription.contains("시간"))
  }
  #expect(await probe.releases == 1)
  #expect(await probe.checks == 1)
}

@Test func oneRunRevalidatesBothBoundariesAndAlwaysCloses() async throws {
  for remote in [true, false] {
    for failAt in [0, 1, 2] {
      let probe = Probe()
      let fixture = Fixture(descriptor: try .init(id: "fixture", displayName: "Fixture",
        kind: remote ? .remote : .onDevice), probe: probe)
      do {
        let value = try await FolioReadingAgent.run(provider: fixture, question: question, quotes: quotes,
          modelID: remote ? "test" : nil) { try await probe.check(failAt: failAt) }
        #expect(failAt == 0 && value.indices == [1])
      } catch is CancellationError { #expect(failAt > 0) }
      #expect(await probe.checks == (failAt == 1 ? 1 : 2))
      #expect(await probe.releases == 1)
      await #expect(throws: ReadingFailure.self) {
        try await FolioReadingAgent.run(provider: fixture, question: question, quotes: quotes,
          modelID: remote ? nil : "test", validate: {})
      }
    }
  }
}
