import ClaudeMessagesProvider
import Foundation
import GoogleInteractionsProvider
import LanguageModelCore
import LanguageModelRuntime

// Both responses are local fixtures. No account, endpoint or credential is involved.
let google = try GoogleInteractions.model(id: "gemini-4-hydrogen") { _ in
  let json = """
    {"model":"gemini-4-hydrogen","status":"completed","steps":[
      {"type":"model_output","content":[{"type":"text","text":"42"}]}]}
    """
  return (200, "application/json", Data(json.utf8))
}

let claude = try ClaudeMessages.model(id: "claude-sonnet-4-6") { _ in
  let json = """
    {"id":"msg_fixture","type":"message","model":"claude-sonnet-4-6",
     "role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"42"}]}
    """
  return (200, "application/json", Data(json.utf8))
}

func demonstrate(_ model: some LanguageModel) async throws {
  let id = model.descriptor.id
  let runtime = try ModelRuntime(id: .init(rawValue: id), model: model)
  let request = ModelRequest(
    sessionID: "local-example", modelID: id,
    messages: [.init(role: .user, content: "17 + 25")], tools: [])
  let turn: ModelTurn
  do {
    turn = try await runtime.generate(request)
  } catch {
    try await runtime.shutdown()
    throw error
  }
  try await runtime.shutdown()
  guard turn.content == "42", turn.toolCalls.isEmpty else {
    throw ModelGenerationFailure(.malformedEvent, "Unexpected fixture output.")
  }
  print("[Local fixture] \(id) → \(turn.content)")
}

try await demonstrate(google)
try await demonstrate(claude)
