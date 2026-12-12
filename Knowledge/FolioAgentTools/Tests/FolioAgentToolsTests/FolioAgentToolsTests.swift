import Foundation
import FolioCore
import FolioAgentTools
import RunoDomain
import Testing

@MainActor @Test func sourceSearchIsScopedAndRevocable() async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let vault = root.appendingPathComponent("vault")
  try FolioSession.createWorkspace(at: vault, name: "Test")
  for id in ["visible", "other"] {
    let note = "---\nid: \(id)\n---\n# Lantern\n\nLantern memory for \(id).\n"
    try Data(note.utf8).write(to: vault.appendingPathComponent("notes/\(id).md"))
  }
  let session = FolioSession(configuration: try .init(stateDirectory: root.appendingPathComponent("state"),
                                                      namespace: "tests.runo.memory"))
  try await session.openWorkspace(at: vault)
  let doc = try #require(session.documents.first { $0.id == "visible" })
  let binding = try AgentMemoryBinding(agentID: "guide", mode: .character, userID: "one", namespace: "village")
  let pack = try FolioAgentTools(session: session, scope: .document(doc), binding: binding)
  let readers = pack.executors()
  #expect(readers.count == 4)
  #expect(readers.allSatisfy { $0.definition.approvalPolicy == .requireApproval && $0.definition.isReadOnly })
  let reader = try #require(readers.first { $0.definition.name == "folio_search" })
  let context = ToolExecutionContext(sessionID: "s", sessionDirectoryURL: root, sandboxRootURL: root)
  let search = ToolCall(id: "read", name: "folio_search", arguments: ["query": "Lantern"])
  let result = try await reader.execute(call: search, context: context)
  #expect(!result.isError)
  let evidence = try #require(result.output["evidence"]?.arrayValue)
  #expect(evidence.contains { $0["text"]?.stringValue?.contains("for visible") == true })
  #expect(evidence.allSatisfy { $0["documentID"] == .string(doc.id) && $0["handle"] == nil })
  let widened = ToolCall(id: "other", name: "folio_search", arguments: ["query": "Lantern", "documentID": "other"])
  await #expect(throws: AgentError.self) { try await reader.execute(call: widened, context: context) }
  try await session.close()
  await #expect(throws: FolioError.self) { try await reader.execute(call: search, context: context) }
}
