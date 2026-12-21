#if canImport(WebKit)
import Foundation
import WebKit

/// One instance per load. Queued cancellation and timer callbacks can only
/// address their original wait, even when the same web view is reused.
@MainActor
final class BrowserNavigationWait {
    private var view: WKWebView?
    private var timer: Timer?
    private var continuation: CheckedContinuation<Void, any Error>?
    private(set) var navigation: WKNavigation?

    init(in view: WKWebView) {
        self.view = view
    }

    func run(timeout: Duration, submit: () -> WKNavigation?) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard view != nil, continuation == nil else { throw BrowserError.operationInProgress }
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                guard let request = submit() else {
                    finish(.failure(BrowserError.navigationFailed("WebKit did not create a navigation.")))
                    return
                }
                guard self.continuation != nil else { return }
                navigation = request
                timer = Timer.scheduledTimer(
                    withTimeInterval: BrowserTiming.timeInterval(timeout), repeats: false
                ) { [weak self] _ in
                    DispatchQueue.main.async { self?.interrupt(BrowserError.operationTimedOut) }
                }
            }
        } onCancel: { [weak self] in
            DispatchQueue.main.async { self?.interrupt(CancellationError()) }
        }
    }

    func interrupt(_ error: any Error) {
        guard let view, continuation != nil else { return }
        finish(.failure(error))
        view.stopLoading()
    }

    func finish(_ result: Result<Void, any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timer?.invalidate()
        timer = nil
        navigation = nil
        view = nil
        continuation.resume(with: result)
    }
}
#endif
