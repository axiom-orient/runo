import RunoDomain
import Foundation

#if canImport(WebKit)
import WebKit

@MainActor
final class BrowserJavaScriptRunner {
    typealias Completion = @MainActor @Sendable (Result<Any, any Error>) -> Void

    private struct Evaluation {
        let id: UUID
        let continuation: CheckedContinuation<String, any Error>
        let timeoutTimer: Timer
    }

    private var pending: Evaluation?
    var onInterrupted: (@MainActor () -> Void)?

    func runJSON(
        source: String,
        arguments: [String: any Sendable],
        in webView: WKWebView,
        contentWorld: WKContentWorld,
        maximumResultBytes: Int,
        timeout: Duration
    ) async throws -> JSONValue {
        let wrappedSource = """
        const __runoValue = await (async () => {
        \(source)
        })();
        const __runoJSON = JSON.stringify(__runoValue);
        if (typeof __runoJSON !== "string") { throw new Error("__RUNO_INVALID_JSON_RESULT__"); }
        if (new TextEncoder().encode(__runoJSON).byteLength > __runoMaximumResultBytes) {
            throw new Error("__RUNO_RESULT_TOO_LARGE__");
        }
        return __runoJSON;
        """
        var webArguments = arguments
        webArguments["__runoMaximumResultBytes"] = maximumResultBytes
        let encoded = try await evaluate(timeout: timeout) { completion in
            webView.callAsyncJavaScript(
                wrappedSource,
                arguments: webArguments,
                in: nil,
                in: contentWorld,
                completionHandler: completion
            )
        }

        guard encoded.utf8.count <= maximumResultBytes,
              let data = encoded.data(using: .utf8) else {
            throw BrowserError.javaScriptResultTooLarge
        }
        do {
            return try JSONDecoder.runo().decode(JSONValue.self, from: data)
        } catch {
            throw BrowserError.invalidJavaScriptResult
        }
    }

    func cancel() {
        guard let id = pending?.id else { return }
        finish(.failure(CancellationError()), id: id)
    }

    func contentProcessDidTerminate() {
        // With no active JavaScript continuation, a navigation may still recover normally.
        guard let id = pending?.id else { return }
        finish(.failure(BrowserError.sessionRequiresReplacement), id: id)
    }

    func evaluate(
        timeout: Duration,
        start: @MainActor (@escaping Completion) -> Void
    ) async throws -> String {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                guard pending == nil else {
                    continuation.resume(throwing: BrowserError.operationInProgress)
                    return
                }
                let timer = Timer.scheduledTimer(
                    withTimeInterval: BrowserTiming.timeInterval(timeout),
                    repeats: false
                ) { [weak self] _ in
                    DispatchQueue.main.async {
                        self?.finish(.failure(BrowserError.operationTimedOut), id: id)
                    }
                }
                pending = Evaluation(id: id, continuation: continuation, timeoutTimer: timer)
                start { [weak self] result in
                    guard let self, self.pending?.id == id else { return }
                    switch result {
                    case let .success(value):
                        guard let encoded = value as? String else {
                            self.finish(.failure(BrowserError.invalidJavaScriptResult), id: id)
                            return
                        }
                        self.finish(.success(encoded), id: id)
                    case let .failure(error):
                        self.finish(.failure(Self.browserError(from: error)), id: id)
                    }
                }
            }
        } onCancel: { [weak self] in
            DispatchQueue.main.async {
                self?.finish(.failure(CancellationError()), id: id)
            }
        }
    }

    private static func browserError(from error: any Error) -> BrowserError {
        // The JavaScript completion may arrive before the navigation delegate.
        if (error as? WKError)?.code == .webContentProcessTerminated {
            return .sessionRequiresReplacement
        }
        let message = error.localizedDescription
        let details = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String
        let diagnostic = details ?? message
        if diagnostic.contains("__RUNO_RESULT_TOO_LARGE__") {
            return .javaScriptResultTooLarge
        }
        if diagnostic.contains("__RUNO_HTML_EXPORT_UNAVAILABLE__") {
            return .htmlExportUnavailable
        }
        if diagnostic.contains("__RUNO_STALE_PAGE__") {
            let components = diagnostic.components(separatedBy: "|")
            return .stalePage(
                expected: components.count > 1 ? components[1] : "unknown",
                actual: components.count > 2 ? components[2] : "unknown"
            )
        }
        if diagnostic.contains("__RUNO_ELEMENT_NOT_FOUND__") {
            return .elementNotFound("requested")
        }
        if diagnostic.contains("__RUNO_SENSITIVE_INPUT__") {
            return .sensitiveInputDenied
        }
        if diagnostic.contains("__RUNO_UNSUPPORTED_ELEMENT__") {
            return .unsupportedElement("The requested browser action is not supported for this element.")
        }
        return .navigationFailed(details.map { "\(message): \($0)" } ?? message)
    }

    private func finish(_ result: Result<String, any Error>, id: UUID) {
        guard let evaluation = pending, evaluation.id == id else { return }
        pending = nil
        evaluation.timeoutTimer.invalidate()
        // Only an admitted evaluation can invalidate its session. Disarm it
        // before notifying the owner, which may synchronously cancel again.
        if case let .failure(error) = result,
           error is CancellationError || (error as? BrowserError) == .operationTimedOut
                || (error as? BrowserError) == .sessionRequiresReplacement {
            onInterrupted?()
        }
        evaluation.continuation.resume(with: result)
    }

}
#endif
