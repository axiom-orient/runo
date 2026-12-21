import Foundation
import LanguageModelCore
import RemoteTextSupport

/// Stateless Google Interactions text turns. The host owns transport and authorization.
public enum GoogleInteractions {
  public static func model(
    id: String,
    send: @escaping @Sendable (Data) async throws -> (status: Int, contentType: String, body: Data)
  ) throws -> some LanguageModel {
    guard id.hasPrefix("gemini-") else {
      throw ModelGenerationFailure(.invalidRequest, "A Gemini model ID is required.")
    }
    return try RemoteTextModel(
      id: id, providerID: "google.interactions", send: send, encode: request, decode: answer)
  }

  private typealias Object = [String: Any]
  private enum Failure: Error { case invalidTurn }

  private static func request(_ id: String, _ turn: ModelTextRequest) throws -> Data {
    func step(_ type: String, _ text: String) -> Object {
      ["type": type, "content": [["type": "text", "text": text]]]
    }
    var input = turn.history.map {
      step($0.role == .user ? "user_input" : "model_output", $0.content)
    }
    input.append(step("user_input", turn.prompt))
    var body: Object = ["model": id, "store": false, "stream": false, "input": input]
    if !turn.instructions.isEmpty { body["system_instruction"] = turn.instructions }
    return try JSONSerialization.data(withJSONObject: body)
  }

  private static func answer(_ data: Data, _ id: String, _ turn: ModelTextRequest) throws -> String
  {
    guard let result = try JSONSerialization.jsonObject(with: data) as? Object,
      let model = result["model"] as? String, model.utf8.elementsEqual(id.utf8),
      result["status"] as? String == "completed", result["error"] == nil,
      result["errors"] == nil || (result["errors"] as? [Any])?.isEmpty == true,
      result["previous_interaction_id"] == nil, result["continuation_token"] == nil,
      result["continuation_ids"] == nil, result["outputs"] == nil,
      result["output_image"] == nil, result["output_audio"] == nil, result["output_video"] == nil,
      let steps = result["steps"] as? [Object], steps.last?["type"] as? String == "model_output"
    else { throw Failure.invalidTurn }

    // Match a complete echoed transcript or only the final prompt before taking new output.
    var output = steps[...]
    if let lastUser = steps.lastIndex(where: { $0["type"] as? String == "user_input" }) {
      guard lastUser == 0 || lastUser == turn.history.count,
        try text(in: steps[lastUser]).utf8.elementsEqual(turn.prompt.utf8)
      else { throw Failure.invalidTurn }
      for (step, message) in zip(steps.prefix(lastUser), turn.history) {
        guard step["type"] as? String == (message.role == .user ? "user_input" : "model_output"),
          try text(in: step).utf8.elementsEqual(message.content.utf8)
        else { throw Failure.invalidTurn }
      }
      output = steps[(lastUser + 1)...]
    }
    var answer = ""
    for step in output {
      if step["type"] as? String == "thought", step["error"] == nil { continue }
      guard step["type"] as? String == "model_output" else { throw Failure.invalidTurn }
      answer += try text(in: step)
    }
    return answer
  }

  private static func text(in step: Object) throws -> String {
    guard step["error"] == nil, let content = step["content"] as? [Object], !content.isEmpty else {
      throw Failure.invalidTurn
    }
    return try content.map { part in
      guard part["type"] as? String == "text", part["error"] == nil, part["thought"] == nil,
        let text = part["text"] as? String
      else { throw Failure.invalidTurn }
      return text
    }.joined()
  }
}
