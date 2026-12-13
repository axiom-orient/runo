import Foundation
import GoogleInteractionsProvider
import LanguageModelCore
import LanguageModelRuntime
import Testing

private let modelID = "gemini-4-hydrogen"
private let prompt = #"{"type":"user_input","content":[{"type":"text","text":"Next"}]}"#
private let answer =
  #"{"type":"model_output","content":[{"type":"text","text":" New"},{"type":"text","text":" answer "}]}"#
private let history = """
  {"type":"user_input","content":[{"type":"text","text":"Old"}]},
  {"type":"model_output","content":[{"type":"text","text":"Old answer"}]}
  """
private let messages: [AgentMessage] = [
  .init(role: .system, content: "Brief"),
  .init(role: .user, content: "Old"),
  .init(role: .assistant, content: "Old answer"),
  .init(role: .user, content: "Next"),
]

private func response(_ steps: String, status: String = "completed", model: String = modelID)
  -> Data
{
  Data(
    """
    {"model":"\(model)","status":"\(status)","steps":[\(steps)]}
    """.utf8)
}

private func generate(
  _ data: Data, multi: Bool = false, status: Int = 200,
  inspect: @escaping @Sendable (Data) throws -> Void = { _ in }
) async throws -> ModelTurn {
  let model = try GoogleInteractions.model(id: modelID) { body in
    try inspect(body)
    return (status, "application/json", data)
  }
  let runtime = try ModelRuntime(id: .init(rawValue: "google"), model: model)
  let request = ModelRequest(
    sessionID: "turn", modelID: modelID,
    messages: multi ? messages : [.init(role: .user, content: "Next")], tools: [])
  return try await runtime.generate(request)
}

@Test func singleTurnUsesTypedInputAndNoRemoteState() async throws {
  let turn = try await generate(response(answer)) { data in
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(body.keys) == ["model", "input", "stream", "store"])
    #expect(body["model"] as? String == modelID)
    #expect(body["stream"] as? Bool == false)
    #expect(body["store"] as? Bool == false)
    let input = try #require(body["input"] as? NSArray)
    let expected = try JSONSerialization.jsonObject(with: Data("[\(prompt)]".utf8))
    #expect(input.isEqual(expected))
  }
  #expect(turn.content == " New answer ")
  #expect(turn.toolCalls.isEmpty)
}

@Test func matchesHistoryOrPromptOrNoEchoWithoutLeakingEarlierOutput() async throws {
  let thought = #"{"type":"thought","summary":[{"type":"text","text":"hidden"}]}"#
  for echo in ["\(history),\(prompt),", "\(prompt),", ""] {
    let turn = try await generate(response("\(echo)\(thought),\(answer)"), multi: true) { data in
      let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
      #expect(body["system_instruction"] as? String == "Brief")
      let input = try #require(body["input"] as? NSArray)
      let expected = try JSONSerialization.jsonObject(with: Data("[\(history),\(prompt)]".utf8))
      #expect(input.isEqual(expected))
    }
    #expect(turn.content == " New answer ")
  }
}

@Test func rejectsPartialForeignOrMixedInteractions() async throws {
  let wrongHistory = history.replacingOccurrences(of: "Old answer", with: "Different")
  let wrongPrompt = prompt.replacingOccurrences(of: "Next", with: "Different")
  let image = #"{"type":"model_output","content":[{"type":"image","data":"x"}]}"#
  for data in [
    response(answer, status: "in_progress"), response(answer, model: "gemini-4-other"),
    response("\(wrongHistory),\(prompt),\(answer)"), response("\(wrongPrompt),\(answer)"),
    response("\(prompt),\(prompt),\(answer)"), response("\(answer),\(prompt)"),
    response("\(image),\(answer)"), response("{\"type\":\"function_call\"},\(answer)"),
    response(
      #"{"type":"model_output","content":[{"type":"text","text":"hidden","thought":true}]}"#),
    response(#"{"type":"model_output","content":[{"type":"text","text":" "}]}"#),
  ] {
    do {
      _ = try await generate(data, multi: true)
      Issue.record("Unexpected Google completion")
    } catch let error as ModelGenerationFailure {
      #expect(error.code == .malformedEvent)
    }
  }
}

@Test func rejectsWrongProviderAndPreservesAuthenticationFailure() async throws {
  #expect(throws: ModelGenerationFailure.self) {
    _ = try GoogleInteractions.model(id: "claude-4") { _ in (200, "application/json", Data()) }
  }
  do {
    _ = try await generate(response(answer), status: 401)
    Issue.record("Unexpected Google completion")
  } catch let error as ModelGenerationFailure {
    #expect(error.code == .authenticationRequired)
  }
}
