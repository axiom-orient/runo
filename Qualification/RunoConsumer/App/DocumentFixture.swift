import Foundation
import Runo
import RunoUIIntegration

struct ConsumerDocument: Codable, Sendable {
    let id: String
    let title: String
    let revision: String
    let content: String
    let writes: Int
    var context: AgentUIContext { .init(id: id, revision: revision, title: title, content: content) }
}

actor ConsumerDocumentStore {
    private let url: URL
    init(url: URL) { self.url = url }
    func load() throws -> ConsumerDocument {
        if FileManager.default.fileExists(atPath: url.path) { return try JSONDecoder().decode(ConsumerDocument.self, from: Data(contentsOf: url)) }
        let original = ConsumerDocument(id: "fixture-document", title: "문서 검증 자료", revision: "1",
            content: "회의는 오후 두 시에 시작합니다. 참석자는 자료를 미리 확인합니다.", writes: 0)
        try JSONEncoder().encode(original).write(to: url, options: .atomic)
        return original
    }
    func replace(id: String, expectedRevision: String, text: String) throws -> ConsumerDocument {
        let before = try load()
        guard before.id == id, before.revision == expectedRevision, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NSError(domain: "ConsumerDocument", code: 1, userInfo: [NSLocalizedDescriptionKey: "원문이 바뀌었거나 내용이 비어 있어 반영하지 않았어요."])
        }
        let next = ConsumerDocument(id: before.id, title: before.title, revision: UUID().uuidString, content: text, writes: before.writes + 1)
        try JSONEncoder().encode(next).write(to: url, options: .atomic)
        return next
    }
}

extension ConsumerDocumentStore {
    nonisolated func tool() -> AgentTool {
        AgentTool(name: "record.replace", description: "검증 문서의 검토한 내용을 반영합니다.",
            inputSchema: ToolSchema.object(properties: ["documentID": ToolSchema.string(), "expectedRevision": ToolSchema.string(), "text": ToolSchema.string()], required: ["documentID", "expectedRevision", "text"]),
            approvalPolicy: .requireApproval, metadata: ["native-agent.ui.title": .string("문서 변경 확인")]) { arguments in
                guard let f = arguments.objectValue, let id = f["documentID"]?.stringValue,
                      let revision = f["expectedRevision"]?.stringValue, let text = f["text"]?.stringValue else { throw CocoaError(.coderInvalidValue) }
                let saved = try await self.replace(id: id, expectedRevision: revision, text: text)
                return .object(["revision": .string(saved.revision), "text": .string(saved.content)])
            }
    }
}
