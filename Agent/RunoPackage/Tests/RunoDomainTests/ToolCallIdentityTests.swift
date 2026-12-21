import Foundation
import Testing

@testable import RunoDomain

private func call(_ id: String) -> ToolCall {
  ToolCall(id: id, name: "probe", arguments: .object([:]))
}

private func assistant(_ id: String, calls: [ToolCall]) -> AgentMessage {
  AgentMessage(id: id, role: .assistant, content: "", toolCalls: calls)
}

private func toolOutput(_ callID: String) -> AgentMessage {
  AgentMessage(id: "output-\(callID)", role: .tool, content: "result", toolCallID: callID, toolName: "probe")
}

@Test func uniqueToolCallIdentifiersAreAdmitted() throws {
  try ToolCallIdentityPolicy.validate(
    [call("first"), call("second")],
    against: [assistant("turn-1", calls: [call("previous")]), toolOutput("previous")]
  )
}

@Test func duplicateIdentifierInsideOneTurnIsRejected() {
  #expect(throws: ModelGenerationFailure.self) {
    try ToolCallIdentityPolicy.validate(
      [call("same"), call("same")],
      against: []
    )
  }
}

@Test func identifierFromAnEarlierTurnIsRejected() {
  #expect(throws: ModelGenerationFailure.self) {
    try ToolCallIdentityPolicy.validate(
      [call("reused")],
      against: [assistant("turn-1", calls: [call("reused")])]
    )
  }
}

@Test func identifierFromAnEarlierToolOutputIsRejected() {
  #expect(throws: ModelGenerationFailure.self) {
    try ToolCallIdentityPolicy.validate(
      [call("reused")],
      against: [toolOutput("reused")]
    )
  }
}

@Test func emptyIdentifierIsRejected() {
  #expect(throws: ModelGenerationFailure.self) {
    try ToolCallIdentityPolicy.validate([call("")], against: [])
  }
}
