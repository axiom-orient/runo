import Foundation
import Testing
import LanguageModelCore
import CitationTool
import RunoDomain

@Test func unmanagedInvocationNeverReadsThePassage() async throws {
  let binding = try AgentMemoryBinding(agentID: "reader", mode: .general, userID: "local", namespace: "review")
  let check = ReadCounter()
  let grant = UUID()
  func tool(_ revision: String) throws -> CitationTool {
    try CitationTool(binding: binding, grantID: grant, evidenceID: "selected", revision: revision, quote: "passage") {
      await check.check()
      return (revision, "passage")
    }
  }
  let selected = try tool("v1")
  #expect(try selected.evidenceKey != tool("v2").evidenceKey)
  let executor = try #require(selected.executors().first)
  #expect(executor.definition.approvalPolicy == .requireApproval && executor.definition.isReadOnly)
  let url = FileManager.default.temporaryDirectory
  let context = ToolExecutionContext(sessionID: "unmanaged", sessionDirectoryURL: url, sandboxRootURL: url)
  await #expect(throws: AgentError.self) {
    try await executor.execute(call: .init(id: "call", name: executor.definition.name, arguments: .object([:])), context: context)
  }
  #expect(await check.checks == 0)
}

private actor ReadCounter {
  var checks = 0
  func check() { checks += 1 }
}
