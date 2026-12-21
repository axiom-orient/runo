#if canImport(WebKit)
import Foundation
import RunoDomain

/// Owns one Swift wait. Ending the wait does not acknowledge native script completion.
@MainActor
final class WebKitScriptEvaluation {
    typealias Completion = @MainActor @Sendable (Result<Any, any Error>) -> Void
    private var pending: (id: UUID, resume: Completion)?

    func run<T: Sendable>(
        _ submit: @MainActor (@escaping Completion) -> Void,
        decode: @escaping @MainActor (Any) throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        guard pending == nil else {
            throw AgentError.invariantViolation("A skill script evaluation is already pending.")
        }
        let id = UUID()
        return try await withCheckedThrowingContinuation { continuation in
            pending = (id, { result in
                continuation.resume(with: Result { try decode(result.get()) })
            })
            submit { [weak self] result in
                guard self?.pending?.id == id else { return }
                self?.finish(result)
            }
        }
    }

    func cancel(_ error: any Error) {
        finish(.failure(error))
    }

    private func finish(_ result: Result<Any, any Error>) {
        let current = pending
        pending = nil
        current?.resume(result)
    }
}
#endif
