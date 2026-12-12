#if DEBUG
import Foundation
import Runo
import LanguageModelCore
import LanguageModelRuntime
import ChatGPTTextProvider

/// Deliberately controlled model output for native interaction tests only.
/// Runs the real UI/Manager/SQLite/tool path. This cannot qualify inference.
actor ConsumerControlledClient: ModelClientWithOwnedInvocation {
    nonisolated let providerID = "qualification"
    nonisolated let modelDescriptor: ModelDescriptor? = .init(id: "controlled-ui", providerID: "qualification", capabilities: .allKnown, contextWindowTokens: 100_000)
    let document: ConsumerDocument?
    init(document: ConsumerDocument? = nil) { self.document = document }
    func generate(request: ModelRequest) async throws -> ModelTurn {
        try Task.checkCancellation()
        if request.messages.last?.role == .tool { return ModelTurn(content: "승인한 문장을 원문에 반영했어요.") }
        if let document, request.messages.last(where: { $0.role == .user })?.content.contains("반영") == true {
            return ModelTurn(content: "다음 문장을 원문에 반영할게요.", toolCalls: [.init(id: UUID().uuidString, name: "record.replace", arguments: .object([
                "documentID": .string(document.id), "expectedRevision": .string(document.revision),
                "text": .string("검토한 문장을 문서에 반영했습니다.")
            ]))])
        }
        if request.messages.last(where: { $0.role == .user })?.content.lowercased().contains("shorter") == true {
            return ModelTurn(content: "핵심만 짧게 설명해 드릴게요.")
        }
        return ModelTurn(content: "질문에 답하고 필요한 내용을 정리해 드릴게요.")
    }
    nonisolated func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> { invocation(request: request, onStarted: {}).events }
    nonisolated func invocation(request: ModelRequest, onStarted: @escaping @Sendable () -> Void) -> ModelClientInvocation {
        let pair = AsyncThrowingStream<ModelEvent, any Error>.makeStream()
        let task = Task {
            do {
                try Task.checkCancellation(); onStarted(); pair.continuation.yield(.started(descriptor: modelDescriptor))
                let turn = try await generate(request: request)
                pair.continuation.yield(.completed(turn)); pair.continuation.finish()
            } catch { pair.continuation.finish(throwing: error) }
        }
        return .init(events: pair.stream, cancel: { task.cancel() }, waitForCompletion: { await task.value })
    }
}
#endif
