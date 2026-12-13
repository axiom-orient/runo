import Foundation
import LanguageModelCore
import Testing

@Suite("Exact text projection")
struct ModelTextProjectionTests {
  @Test func whitespaceAndHistoryOrderAreUnchanged() throws {
    let request = ModelRequest(
      sessionID: "text",
      messages: [
        .init(role: .system, content: " rules\n"), .init(role: .user, content: "one"),
        .init(role: .assistant, content: "two"), .init(role: .user, content: "  three\n"),
      ], tools: [])
    let value = try ModelTextRequest(request, descriptor: descriptor)
    #expect(value.instructions == " rules\n")
    #expect(value.history.map(\.content) == ["one", "two"])
    #expect(value.prompt == "  three\n")
  }
  @Test func midTranscriptInstructionsAndReasoningCannotBeSilentlyDropped() throws {
    let inputs: [[AgentMessage]] = [
      [
        .init(role: .user, content: "one"), .init(role: .system, content: "late"),
        .init(role: .user, content: "two"),
      ],
      [
        .init(role: .assistant, content: "answer", reasoningSummary: "reason"),
        .init(role: .user, content: "next"),
      ],
    ]
    for messages in inputs {
      #expect(throws: ModelGenerationFailure.self) {
        _ = try ModelTextRequest(
          ModelRequest(sessionID: "text", messages: messages, tools: []), descriptor: descriptor)
      }
    }
  }
  @Test func appendedCombiningMarkUsesBytePrefixNotCharacterCount() throws {
    var accumulator = ModelTextSnapshotAccumulator(request: request())
    #expect(try accumulator.receive("e") == ["e"])
    #expect(try accumulator.receive("e\u{301}") == ["\u{301}"])
    #expect(try accumulator.finish().utf8.elementsEqual("e\u{301}".utf8))
  }
  @Test func canonicallyEquivalentRewriteIsNotAnExactExtension() throws {
    var accumulator = ModelTextSnapshotAccumulator(request: request())
    _ = try accumulator.receive("e\u{301}")
    #expect(throws: ModelGenerationFailure.self) { _ = try accumulator.receive("\u{e9}") }
  }
  @Test func decodedProjectionsMustMatchTheBytesChargedToTheRequest() throws {
    let original = "e\u{301}"
    let replacement = "\u{e9}"
    let message = AgentMessage(role: .user, content: original)
    let turn = ModelTurn(content: original)
    var input = try #require(JSONValue.encode(message).objectValue)
    var output = try #require(JSONValue.encode(turn).objectValue)
    input["content"] = .string(replacement)
    output["content"] = .string(replacement)
    #expect(throws: DecodingError.self) { try JSONValue.object(input).decode(AgentMessage.self) }
    #expect(throws: DecodingError.self) { try JSONValue.object(output).decode(ModelTurn.self) }
    let decoded = try JSONValue.encode(turn).decode(ModelTurn.self)
    #expect(decoded.content.utf8.elementsEqual(original.utf8))
  }
  @Test func noSnapshotIsNotAnEmptySuccessfulResponse() throws {
    let accumulator = ModelTextSnapshotAccumulator(request: request())
    #expect(throws: ModelGenerationFailure.self) { _ = try accumulator.finish() }
  }
  @Test func cumulativeByteLimitIsEnforcedBeforeBuffering() throws {
    var accumulator = ModelTextSnapshotAccumulator(request: request(maximum: 4))
    _ = try accumulator.receive("abc")
    #expect(throws: ModelGenerationFailure.self) { _ = try accumulator.receive("abcde") }
    #expect(try accumulator.finish() == "abc")
  }
  @Test func snapshotDeltasRespectBothFrameAndDeltaLimits() throws {
    let limits = try ModelGenerationLimits(maxDeltaBytes: 16, maxFrameBytes: 4)
    let request = ModelRequest(
      sessionID: "frame", messages: [.init(role: .user, content: "hi")], tools: [],
      limits: limits)
    var accumulator = ModelTextSnapshotAccumulator(request: request)
    var collector = try ModelStreamCollector(request: request)
    try collector.receive(.started(descriptor: descriptor))
    let source = "12345한🍎e\u{301}"
    let deltas = try accumulator.receive(source)
    #expect(deltas.allSatisfy { $0.utf8.count <= limits.maxFrameBytes })
    for delta in deltas { try collector.receive(.textDelta(delta)) }
    try collector.receive(.completed(.init(content: accumulator.finish())))
    #expect(try collector.finish().content.utf8.elementsEqual(source.utf8))
  }
  @Test func frameTooSmallForScalarDoesNotAdvanceSnapshot() throws {
    let limits = try ModelGenerationLimits(maxDeltaBytes: 16, maxFrameBytes: 3)
    let request = ModelRequest(
      sessionID: "frame", messages: [.init(role: .user, content: "hi")], tools: [],
      limits: limits)
    var accumulator = ModelTextSnapshotAccumulator(request: request)
    #expect(try accumulator.receive("한") == ["한"])
    #expect(throws: ModelGenerationFailure.self) { try accumulator.receive("한🍎") }
    #expect(try accumulator.finish() == "한")
  }
  private var descriptor: ModelDescriptor {
    .init(id: "model", providerID: "test", capabilities: .textOnly)
  }
  private func request(maximum: Int = 100) -> ModelRequest {
    .init(
      sessionID: "text", messages: [.init(role: .user, content: "hi")], tools: [],
      maxOutputBytes: maximum)
  }
}
