import Foundation
import LanguageModelCore
import RemoteTextSupport

/// Stateless Anthropic Messages text turns. The host owns transport and authorization.
public enum ClaudeMessages {
  public static func model(
    id: String,
    send: @escaping @Sendable (Data) async throws -> (status: Int, contentType: String, body: Data)
  ) throws -> some LanguageModel {
    guard id.hasPrefix("claude-") else {
      throw ModelGenerationFailure(.invalidRequest, "A Claude model ID is required.")
    }
    return try RemoteTextModel(
      id: id, providerID: "anthropic.messages", send: send, encode: request, decode: answer)
  }

  private enum Failure: Error { case invalidResponse }

  private static func request(_ id: String, _ turn: ModelTextRequest) throws -> Data {
    var messages = turn.history.map { ["role": $0.role.rawValue, "content": $0.content] }
    messages.append(["role": "user", "content": turn.prompt])
    var body: [String: Any] = [
      "model": id, "max_tokens": 4096, "stream": false, "messages": messages,
    ]
    if !turn.instructions.isEmpty { body["system"] = turn.instructions }
    return try JSONSerialization.data(withJSONObject: body)
  }

  private static func answer(_ data: Data, _ model: String, _: ModelTextRequest) throws -> String {
    guard let message = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      message["type"] as? String == "message",
      message["role"] as? String == "assistant",
      let id = message["id"] as? String,
      !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let actual = message["model"] as? String, actual.utf8.elementsEqual(model.utf8),
      message["stop_reason"] as? String == "end_turn",
      message["error"] == nil,
      message["stop_details"] == nil || message["stop_details"] is NSNull,
      message["stop_sequence"] == nil || message["stop_sequence"] is NSNull,
      let blocks = message["content"] as? [[String: Any]]
    else { throw Failure.invalidResponse }

    var parts: [String] = []
    for block in blocks {
      guard block["error"] == nil else { throw Failure.invalidResponse }
      switch block["type"] as? String {
      case "thinking" where parts.isEmpty:
        // Opaque metadata is checked for shape only and never returned.
        guard block["thinking"] is String, block["text"] == nil,
          let signature = block["signature"] as? String, !signature.isEmpty
        else { throw Failure.invalidResponse }
      case "redacted_thinking" where parts.isEmpty:
        guard let opaque = block["data"] as? String, !opaque.isEmpty, block["text"] == nil
        else { throw Failure.invalidResponse }
      case "text":
        guard let text = block["text"] as? String, block["thinking"] == nil,
          block["signature"] == nil, block["data"] == nil, block["input"] == nil
        else { throw Failure.invalidResponse }
        parts.append(text)
      default:
        throw Failure.invalidResponse
      }
    }

    // Follow the TypeScript SDK's finalText separator without trimming the blocks.
    return parts.joined(separator: " ")
  }
}
