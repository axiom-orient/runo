import Foundation
import RunoDomain
import RunoSkills

#if canImport(WebKit)
import WebKit

@MainActor
final class WebKitNavigationBox: NSObject, WKNavigationDelegate {
    private let evaluation = WebKitScriptEvaluation()
    private var continuation: CheckedContinuation<Void, any Error>?
    private var allowedReadRootURL: URL?
    private var policyViolation: WebKitSkillRunnerError?
    private var contentProcessTerminated = false

    enum Entry: Equatable {
        case document(URL, root: URL)
        case javaScript(String)
    }

    static func entry(scriptURL: URL, readAccessURL: URL?) throws -> Entry {
        let access = try validatedAccess(scriptURL: scriptURL, readAccessURL: readAccessURL)
        switch access.script.pathExtension.lowercased() {
        case "html", "htm":
            return .document(access.script, root: access.root)
        case "js":
            return .javaScript(try SkillBoundedFileReader.scriptSource(at: access.script))
        default:
            throw WebKitSkillRunnerError.fileAccessDenied(access.script.lastPathComponent)
        }
    }

    func load(
        scriptURL: URL,
        readAccessURL: URL?,
        into webView: WKWebView
    ) async throws {
        try Task.checkCancellation()
        try checkContentProcess()
        let entry = try Self.entry(scriptURL: scriptURL, readAccessURL: readAccessURL)
        policyViolation = nil
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let navigation: WKNavigation?
            switch entry {
            case let .document(script, root):
                allowedReadRootURL = root
                navigation = webView.loadFileURL(script, allowingReadAccessTo: root)
            case .javaScript:
                // Never splice source into HTML or give a standalone script file access.
                allowedReadRootURL = nil
                navigation = webView.loadHTMLString("<!doctype html><title></title>", baseURL: nil)
            }
            if navigation == nil { finish(throwing: URLError(.cannotOpenFile)) }
        }
        try Task.checkCancellation()
        try throwIfPolicyViolated()
        if case let .javaScript(source) = entry {
            try await requirePolicy(in: webView)
            try throwIfPolicyViolated()
            try await evaluation.run({ completion in
                webView.evaluateJavaScript(source + "\n;void 0;", in: nil, in: .page, completionHandler: completion)
            }, decode: { _ in () })
            try throwIfPolicyViolated()
        }
    }

    func call<T: Sendable>(
        _ body: String, in webView: WKWebView, arguments: [String: Any] = [:],
        decode: @escaping @MainActor (Any) throws -> T
    ) async throws -> T {
        try throwIfPolicyViolated()
        return try await evaluation.run({ completion in
            webView.callAsyncJavaScript(body, arguments: arguments, in: nil, in: .page, completionHandler: completion)
        }, decode: decode)
    }

    func requirePolicy(in webView: WKWebView) async throws {
        let installed = try await call(
            "return window.\(WebKitSkillScriptContract.localPurePolicyFlag) === true;", in: webView
        ) { ($0 as? Bool) == true }
        guard installed else {
            throw WebKitSkillRunnerError.policyGuardUnavailable
        }
    }

    func cancel(in webView: WKWebView, with error: any Error) {
        finish(throwing: error)
        webView.stopLoading()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        contentProcessTerminated = true
        finish(throwing: WKError(.webContentProcessTerminated))
    }

    private func checkContentProcess() throws {
        if contentProcessTerminated { throw WKError(.webContentProcessTerminated) }
    }

    func throwIfPolicyViolated() throws {
        try checkContentProcess()
        if let policyViolation {
            throw policyViolation
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(returning: ())
    }

    func webView(
        _ webView: WKWebView,
        didFail navigation: WKNavigation!,
        withError error: any Error
    ) {
        finish(throwing: error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        finish(throwing: error)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard navigationAction.targetFrame != nil else {
            block("new-window", decisionHandler: decisionHandler)
            return
        }
        guard let url = navigationAction.request.url else {
            block("missing-url", decisionHandler: decisionHandler)
            return
        }

        if url.scheme == "about",
           url.absoluteString == "about:blank" || url.absoluteString == "about:srcdoc"
        {
            decisionHandler(.allow)
            return
        }

        if url.isFileURL,
           let root = allowedReadRootURL,
           Self.contains(url.resolvingSymlinksInPath().standardizedFileURL, in: root)
        {
            decisionHandler(.allow)
            return
        }

        block(Self.redactedDestination(url), decisionHandler: decisionHandler)
    }

    nonisolated static func validatedAccess(
        scriptURL: URL,
        readAccessURL: URL?
    ) throws -> (script: URL, root: URL) {
        guard scriptURL.isFileURL else {
            throw WebKitSkillRunnerError.fileAccessDenied(
                redactedDestination(scriptURL)
            )
        }

        let script = scriptURL.standardizedFileURL.resolvingSymlinksInPath()
        let requestedRoot = readAccessURL ?? script.deletingLastPathComponent()
        guard requestedRoot.isFileURL else {
            throw WebKitSkillRunnerError.fileAccessDenied(
                redactedDestination(requestedRoot)
            )
        }
        let root = requestedRoot.standardizedFileURL.resolvingSymlinksInPath()

        var scriptIsDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: script.path,
            isDirectory: &scriptIsDirectory
        ), scriptIsDirectory.boolValue == false else {
            throw WebKitSkillRunnerError.fileAccessDenied(script.lastPathComponent)
        }

        var rootIsDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: root.path,
            isDirectory: &rootIsDirectory
        ), rootIsDirectory.boolValue else {
            throw WebKitSkillRunnerError.fileAccessDenied(root.lastPathComponent)
        }
        guard contains(script, in: root) else {
            throw WebKitSkillRunnerError.fileAccessDenied(script.lastPathComponent)
        }
        return (script, root)
    }

    nonisolated static func contains(_ candidate: URL, in root: URL) -> Bool {
        candidate.standardizedFileURL.pathComponents.starts(
            with: root.standardizedFileURL.pathComponents
        )
    }

    nonisolated static func redactedDestination(_ url: URL) -> String {
        if url.isFileURL {
            return url.lastPathComponent.ifEmpty("file")
        }
        guard let scheme = url.scheme?.lowercased() else {
            return "unknown"
        }
        if let host = url.host, host.isEmpty == false {
            return "\(scheme)://\(host)"
        }
        return "\(scheme):"
    }

    private func block(
        _ destination: String,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let error = WebKitSkillRunnerError.navigationBlocked(destination)
        policyViolation = error
        decisionHandler(.cancel)
        finish(throwing: error)
    }

    private func finish(returning value: Void) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(returning: value)
    }

    private func finish(throwing error: any Error) {
        evaluation.cancel(error)
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(throwing: error)
    }
}

#endif
