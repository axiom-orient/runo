#if canImport(WebKit)
import Foundation
import Testing
import WebKit
@testable import RunoBrowser

@MainActor
@Test(.timeLimit(.minutes(1)))
func preCancelledNavigationDoesNotSubmitWork() async throws {
    let browser = BrowserSession(policy: .localOnly())
    defer { try? browser.close() }
    let view = try #require(browser.platformView as? WKWebView)
    let delegate = try #require(view.navigationDelegate as? BrowserNavigationDelegate)
    let task = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        try await delegate.loadNavigation(in: view) {
            Issue.record("Pre-cancelled navigation was submitted.")
            return nil
        }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!browser.requiresReplacement)
}

@MainActor
private final class StopRecordingView: WKWebView {
    private(set) var stops = 0
    override func stopLoading() { stops += 1 }
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func lateNavigationInterruptDoesNotStopTheNextLoad() async throws {
    let view = StopRecordingView(frame: .zero, configuration: WKWebViewConfiguration())
    let previous = BrowserNavigationWait(in: view)
    await #expect(throws: CancellationError.self) {
        try await previous.run(timeout: .seconds(10)) {
            previous.interrupt(CancellationError())
            return nil
        }
    }
    #expect(view.stops == 1)
    let next = BrowserNavigationWait(in: view)
    try await next.run(timeout: .seconds(10)) {
        previous.interrupt(BrowserError.operationTimedOut)
        previous.interrupt(CancellationError())
        next.finish(.success(()))
        return nil
    }
    #expect(view.stops == 1)
}

@MainActor
@Test(.timeLimit(.minutes(1)))
func admittedScriptInterruptionIsReportedExactlyOnce() async throws {
    let runner = BrowserJavaScriptRunner()
    var interruptions = 0
    runner.onInterrupted = { [weak runner] in
        interruptions += 1
        runner?.cancel()
    }
    let cancelled = Task { @MainActor in
        withUnsafeCurrentTask { $0?.cancel() }
        return try await runner.evaluate(timeout: .seconds(1)) { _ in
            Issue.record("Pre-cancelled script was submitted.")
        }
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(interruptions == 0)
    await #expect(throws: BrowserError.invalidJavaScriptResult) {
        try await runner.evaluate(timeout: .seconds(1)) { $0(.success(42)) }
    }
    #expect(interruptions == 0)
    await #expect(throws: CancellationError.self) {
        try await runner.evaluate(timeout: .seconds(1)) { callback in
            runner.cancel()
            callback(.failure(WKError(.webContentProcessTerminated)))
        }
    }
    #expect(interruptions == 1)
    await #expect(throws: BrowserError.operationTimedOut) {
        try await runner.evaluate(timeout: .milliseconds(30)) { _ in }
    }
    #expect(interruptions == 2)
    await #expect(throws: BrowserError.sessionRequiresReplacement) {
        try await runner.evaluate(timeout: .seconds(1)) { callback in
            runner.contentProcessDidTerminate()
            callback(.success("late"))
        }
    }
    #expect(interruptions == 3)
    await #expect(throws: BrowserError.sessionRequiresReplacement) {
        try await runner.evaluate(timeout: .seconds(1)) { callback in
            callback(.failure(WKError(.webContentProcessTerminated)))
            runner.contentProcessDidTerminate()
        }
    }
    #expect(interruptions == 4)
}
#endif
