import RunoDomain
import Foundation

#if canImport(WebKit)
import WebKit

@MainActor
enum WebKitExecutor {
    static func execute(
        scriptURL: URL,
        readAccessURL: URL?,
        inputJSON: String,
        policy: WebKitSkillRunnerPolicy
    ) async throws -> String {
        try Task.checkCancellation()
        try validateHostSurface()
        let configuration = try await makeConfiguration()
        try Task.checkCancellation()
        let box = WebKitNavigationBox()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isHidden = true
        webView.navigationDelegate = box

        return try await withTimeout(
            policy.timeout,
            cancelOperation: { error in
                await box.cancel(in: webView, with: error)
            }
        ) {
            try await box.load(
                scriptURL: scriptURL,
                readAccessURL: readAccessURL,
                into: webView
            )
            let result = try await evaluateResult(in: webView, box: box, inputJSON: inputJSON)
            try await box.throwIfPolicyViolated()
            return result
        }
    }

    private static func validateHostSurface() throws {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard Bundle.main.bundlePath.hasSuffix(".app") else {
            throw AgentError.unsupportedSurface(
                "WKWebView skill execution on iOS requires an app-hosted process."
            )
        }
        #endif
    }

    static func makeConfiguration() async throws -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.websiteDataStore = .nonPersistent()
        configuration.limitsNavigationsToAppBoundDomains = true

        let contentController = WKUserContentController()
        contentController.addUserScript(
            WKUserScript(
                source: WebKitPolicyGuardJavaScript.localPureSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
        )
        contentController.add(try await WebKitNoNetworkRuleListCache.ruleList())
        configuration.userContentController = contentController
        return configuration
    }

    private static func evaluateResult(
        in webView: WKWebView,
        box: WebKitNavigationBox,
        inputJSON: String
    ) async throws -> String {
        try Task.checkCancellation()
        try await box.requirePolicy(in: webView)
        let hasEntrypoint = try await box.call(
            "return typeof window.\(WebKitSkillScriptContract.entrypoint) === 'function';", in: webView
        ) { ($0 as? Bool) == true }
        guard hasEntrypoint else { throw WebKitSkillRunnerError.missingFunction }

        return try await box.call(
            "return await window.\(WebKitSkillScriptContract.entrypoint)(inputJSON, '');",
            in: webView, arguments: ["inputJSON": inputJSON]
        ) { result in
            if let string = result as? String { return string }
            if let json = JSONValue.from(any: result) { return try json.canonicalString() }
            return String(describing: result)
        }
    }

    static func withTimeout<T: Sendable>(
        _ timeout: Duration,
        cancelOperation: @escaping @Sendable (any Error) async -> Void,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try Task.checkCancellation()
                return try await operation()
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                try Task.checkCancellation()
                throw WebKitSkillRunnerError.timeout
            }
            do {
                guard let result = try await group.next() else {
                    throw AgentError.unsupportedSurface(
                        "WebKit timeout group returned no result."
                    )
                }
                try Task.checkCancellation()
                group.cancelAll()
                return result
            } catch {
                group.cancelAll()
                await cancelOperation(error)
                throw error
            }
        }
    }
}
#endif
