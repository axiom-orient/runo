import ClaudeMessagesProvider
import Foundation
import LanguageModelCore
import LanguageModelRuntime
import Testing

struct ClaudeMessagesTests {
  private let id = "claude-sonnet-4-6"

  private func response(_ overrides: [String: Any] = [:]) throws -> Data {
    var message: [String: Any] = [
      "type": "message", "id": "msg_fixture", "role": "assistant", "model": id,
      "stop_reason": "end_turn", "stop_sequence": NSNull(), "stop_details": NSNull(),
      "content": [["type": "text", "text": "42"]],
    ]
    for (key, value) in overrides { message[key] = value }
    return try JSONSerialization.data(withJSONObject: message)
  }

  private func generate(_ data: Data, mime: String = "application/json") async throws -> ModelTurn {
    let model = try ClaudeMessages.model(id: id) { _ in (200, mime, data) }
    let runtime = try ModelRuntime(id: .init(rawValue: "fixture"), model: model)
    let request = ModelRequest(
      sessionID: "test", modelID: id, messages: [.init(role: .user, content: "17+25")], tools: [])
    return try await runtime.generate(request)
  }

  private func reject(_ data: Data, mime: String = "application/json") async throws {
    do {
      _ = try await generate(data, mime: mime)
      Issue.record("A malformed result became an answer.")
    } catch let failure as ModelGenerationFailure {
      #expect(failure.code == .malformedEvent)
      #expect(!failure.message.contains("private"))
    }
  }

  @Test func returnsOnlyVisibleTextWithoutTrimming() async throws {
    let blocks = [
      ["type": "thinking", "thinking": "private", "signature": "opaque"],
      ["type": "thinking", "thinking": "", "signature": "opaque"],
      ["type": "redacted_thinking", "data": "opaque"],
      ["type": "text", "text": "  정답\n"],
      ["type": "text", "text": "42\t"],
    ]
    let data = try response(["content": blocks])
    let turn = try await generate(data, mime: "application/json; charset=utf-8")
    #expect(turn.content == "  정답\n 42\t")
    #expect(turn.stopReason == .stop)
    #expect(turn.reasoningSummary == nil)
  }

  @Test func acceptsOnlyCompleteUTF8JSONForThisModel() async throws {
    let data = try response()
    for mime in [
      "", "text/event-stream", "application/jsonp", "text/html", "application/json; charset=utf-16",
      "application/json; charset=utf-8; charset=utf-8", "application/json\r\nprivate-header",
    ] {
      try await reject(data, mime: mime)
    }
    for body in [Data(), Data([0xFF]), Data("private".utf8), Data(data.dropLast()), data + data] {
      try await reject(body)
    }
    let invalid: [[String: Any]] = [
      ["id": ""], ["type": "error"], ["type": "message_delta"],
      ["role": "user"], ["model": "other"], ["error": ["message": "private"]],
      ["stop_details": ["type": "refusal"]], ["stop_sequence": "stop"],
      ["stop_reason": NSNull()], ["content": "42"],
    ]
    for override in invalid { try await reject(response(override)) }
  }

  @Test(arguments: [
    "max_tokens", "stop_sequence", "tool_use", "pause_turn", "refusal",
    "model_context_window_exceeded", "unknown",
  ])
  func rejectsUnfinishedText(_ reason: String) async throws {
    try await reject(response(["stop_reason": reason]))
  }

  @Test func rejectsHiddenOnlyMalformedAndMixedResults() async throws {
    let visible = ["type": "text", "text": "42"]
    let thought = ["type": "thinking", "thinking": "private", "signature": "opaque"]
    let invalid: [[[String: Any]]] = [
      [], [thought], [["type": "redacted_thinking", "data": "opaque"]],
      [["type": "text", "text": " \n\t"]], [["type": "text", "text": 42]],
      [["type": "thinking", "thinking": "private"], visible],
      [["type": "redacted_thinking", "data": ""], visible],
      [["type": "text", "text": "42", "thinking": "private"]],
      [visible, thought], [visible, ["type": "tool_use"]], [visible, ["type": "tool_result"]],
      [visible, ["type": "error"]], [visible, ["type": "unknown"]],
    ]
    for blocks in invalid { try await reject(response(["content": blocks])) }
  }
}
