import Foundation
import Testing
@testable import RunoDomain
@testable import RunoSkills
@testable import RunoSkillsWeb

#if canImport(WebKit)
import WebKit
#endif

@Suite("RunoSkillsWeb", .serialized)
struct RunoSkillsWebTests {
    @Test
    func policyRejectsEveryEffectfulCapabilityFromLocalRunJS() {
        let requirements = SkillCapabilityRequirements(
            requiresNetwork: true,
            allowedDomains: ["example.com"],
            requiresPersistentStorage: true,
            requiresCameraOrMicrophone: true,
            requiresExternalNavigation: true,
            bridgeIntents: ["bridge.mutate"],
            hostIntents: ["host.mutate"]
        )
        let unsupported = WebKitSkillRunnerPolicy.localPure.unsupportedCapabilities(
            for: requirements,
            exposesSecret: true
        )

        #expect(Set(unsupported) == Set([
            "secret",
            "network",
            "persistent-storage",
            "camera-or-microphone",
            "external-navigation",
            "bridge-intents(bridge.mutate)",
            "host-intents(host.mutate)",
        ]))
    }

    @Test
    func policyBoundsResourceConfiguration() {
        let policy = WebKitSkillRunnerPolicy(
            timeout: .seconds(9_999),
            maxInputBytes: .max,
            maxOutputBytes: .max
        )
        #expect(policy.timeout == WebKitSkillRunnerPolicy.maximumTimeout)
        #expect(policy.maxInputBytes == WebKitSkillRunnerPolicy.maximumInputBytes)
        #expect(policy.maxOutputBytes == WebKitSkillRunnerPolicy.maximumOutputBytes)

        let minimum = WebKitSkillRunnerPolicy(
            timeout: .seconds(-1),
            maxInputBytes: 0,
            maxOutputBytes: -1
        )
        #expect(minimum.timeout == .milliseconds(1))
        #expect(minimum.maxInputBytes == 1)
        #expect(minimum.maxOutputBytes == 1)
    }

    @Test
    func unsupportedRunnerFailsExplicitlyInsteadOfReturningFallbackSuccess() async {
        let runner = UnsupportedSkillScriptRunner()
        await #expect(throws: AgentError.self) {
            try await runner.run(
                skill: sampleSkill(),
                scriptURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("index.html"),
                readAccessURL: nil,
                inputJSON: "{}",
                secret: nil,
                context: noopContext()
            )
        }
    }

    @Test
    @MainActor
    func defaultRunnerUsesWebKitOrExplicitUnsupportedSurface() async throws {
        let runner = DefaultSkillScriptRunner.make()
        #if canImport(WebKit)
        #expect(String(describing: type(of: runner)).contains("WebKitSkillRunner"))
        #else
        await #expect(throws: AgentError.self) {
            try await runner.run(
                skill: sampleSkill(),
                scriptURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("index.html"),
                readAccessURL: nil,
                inputJSON: "{}",
                secret: nil,
                context: noopContext()
            )
        }
        #endif
    }

    #if canImport(WebKit)
    private actor CancellableSuspendedOperation {
        private var continuation: CheckedContinuation<Void, any Error>?
        private var cancellationError: (any Error)?

        func run() async throws {
            if let cancellationError {
                self.cancellationError = nil
                throw cancellationError
            }
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
            }
        }

        func cancel(with error: any Error) {
            guard let continuation else {
                cancellationError = error
                return
            }
            continuation.resume(throwing: error)
            self.continuation = nil
        }
    }

    private actor CancellationRecorder {
        private var count = 0

        func record() { count += 1 }

        func recordedCount() -> Int { count }
    }

    @Test
    @MainActor
    func cancelledBeforeAdmissionDoesNotStartScript() async {
        let recorder = CancellationRecorder()
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await WebKitExecutor.withTimeout(
                .seconds(30),
                cancelOperation: { _ in },
                operation: { await recorder.record() }
            )
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await recorder.recordedCount() == 0)
    }

    @Test
    @MainActor
    func timeoutPropagatesTaskCancellation() async throws {
        let operation = CancellableSuspendedOperation()
        let task = Task {
            try await WebKitExecutor.withTimeout(
                .seconds(30),
                cancelOperation: { error in await operation.cancel(with: error) },
                operation: { try await operation.run() }
            )
        }
        await Task.yield()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test
    @MainActor
    func successfulTimeoutOperationDoesNotInvokeCancellationHook() async throws {
        let recorder = CancellationRecorder()
        let result = try await WebKitExecutor.withTimeout(
            .seconds(30),
            cancelOperation: { _ in await recorder.record() },
            operation: { "completed" }
        )

        #expect(result == "completed")
        #expect(await recorder.recordedCount() == 0)
    }

    @Test
    func readRootRejectsSymlinkEscapeBeforeWebKitLoads() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let outside = fixture.base.appendingPathComponent("outside.html")
        try Data("<html></html>".utf8).write(to: outside)
        let link = fixture.root.appendingPathComponent("linked.html")
        try FileManager.default.createSymbolicLink(
            at: link,
            withDestinationURL: outside
        )

        #expect(throws: WebKitSkillRunnerError.self) {
            try WebKitNavigationBox.validatedAccess(
                scriptURL: link,
                readAccessURL: fixture.root
            )
        }
    }

    @Test
    func navigationErrorsRedactPathAndQueryDetails() throws {
        let remote = try #require(URL(string: "https://example.com/private?token=secret"))
        #expect(WebKitNavigationBox.redactedDestination(remote) == "https://example.com")
        let local = FileManager.default.temporaryDirectory
            .appendingPathComponent("private/user/secret/index.html")
        #expect(WebKitNavigationBox.redactedDestination(local) == "index.html")
    }

    @Test
    @MainActor
    func rejectsOversizedInputBeforeCreatingWebView() async throws {
        let runner = WebKitSkillRunner(
            policy: WebKitSkillRunnerPolicy(maxInputBytes: 4)
        )
        await #expect(throws: WebKitSkillRunnerError.self) {
            try await runner.run(
                skill: sampleSkill(),
                scriptURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("does/not/need/to/exist.html"),
                readAccessURL: nil,
                inputJSON: "12345",
                secret: nil,
                context: noopContext()
            )
        }
    }

    @Test @MainActor
    func directExecutionEnforcesTheSameRestrictionsAsDiscovery() async throws {
        let runner = WebKitSkillRunner()
        let other: SkillExecutionTarget = SkillExecutionTarget.currentLocal == .mobileApp ? .desktopHost : .mobileApp
        for skill in [sampleSkill(selected: false), sampleSkill(requiresSecret: true),
                      sampleSkill(executionSupport: .unavailableOnMobile),
                      sampleSkill(capabilityRequirements: .init(executionTarget: other))] {
            #expect(await runner.supportsManagedScriptExecution(for: skill) == false)
            do {
                _ = try await runner.run(skill: skill, scriptURL: URL(fileURLWithPath: "/unused"),
                    readAccessURL: nil, inputJSON: "{}", secret: nil, context: noopContext())
                Issue.record("Blocked skill reached the executor")
            } catch WebKitSkillRunnerError.policyViolation { }
        }
    }

    @Test @MainActor
    func entryResolvesOnlyBoundedLocalScriptOrDocument() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let source = "window.runoRun = () => ({result: '</script>'})"
        let js = fixture.root.appendingPathComponent("action.JS")
        try Data(source.utf8).write(to: js)
        #expect(try WebKitNavigationBox.entry(scriptURL: js, readAccessURL: fixture.root) == .javaScript(source))
        let html = try writeHTML(source, in: fixture.root)
        #expect(try WebKitNavigationBox.entry(scriptURL: html, readAccessURL: fixture.root) ==
                .document(html.resolvingSymlinksInPath(), root: fixture.root.resolvingSymlinksInPath()))
        try Data([0xff]).write(to: js)
        #expect(throws: AgentError.self) { try WebKitNavigationBox.entry(scriptURL: js, readAccessURL: fixture.root) }
        let other = fixture.root.appendingPathComponent("data.txt")
        try Data(source.utf8).write(to: other)
        #expect(throws: WebKitSkillRunnerError.self) {
            try WebKitNavigationBox.entry(scriptURL: other, readAccessURL: fixture.root)
        }
    }

    @Test
    @MainActor
    func configurationUsesNonPersistentWebsiteDataAndBoundNavigation() async throws {
        let configuration = try await WebKitExecutor.makeConfiguration()
        #expect(configuration.websiteDataStore.isPersistent == false)
        #expect(configuration.limitsNavigationsToAppBoundDomains)
    }

    #if !os(iOS)
    @Test
    @MainActor
    func contentProcessTerminationIsStickyAndCannotRestartNavigation() async throws {
        let box = WebKitNavigationBox()
        let view = WKWebView(frame: .zero, configuration: try await WebKitExecutor.makeConfiguration())
        box.webViewWebContentProcessDidTerminate(view)
        box.webViewWebContentProcessDidTerminate(view)
        #expect(throws: WKError(.webContentProcessTerminated)) { try box.throwIfPolicyViolated() }
        await #expect(throws: WKError(.webContentProcessTerminated)) {
            try await box.load(scriptURL: URL(fileURLWithPath: "/unused"), readAccessURL: nil, into: view)
        }
    }

    @Test @MainActor
    func runsStandaloneJavaScriptWithoutParsingSourceAsHTML() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let js = fixture.root.appendingPathComponent("compute.js")
        let source = "window.runoRun = async data => ({result: JSON.parse(data).name + '</script>'});"
        try Data(source.utf8).write(to: js)
        let response = try await WebKitSkillRunner().run(
            skill: sampleSkill(), scriptURL: js, readAccessURL: fixture.root,
            inputJSON: #"{"name":"확인"}"#, secret: nil, context: noopContext())
        #expect(response.result == "확인</script>")
    }

    @Test
    @MainActor
    func scriptCancellationIgnoresLateAndDuplicateCallbacks() async throws {
        let evaluation = WebKitScriptEvaluation()
        var late: WebKitScriptEvaluation.Completion?
        do {
            _ = try await evaluation.run({ completion in
                late = completion
                evaluation.cancel(CancellationError())
                evaluation.cancel(WebKitSkillRunnerError.timeout)
            }, decode: { _ in false })
            Issue.record("Expected cancellation.")
        } catch is CancellationError {}
        let previous = try #require(late)
        let value = try await evaluation.run({ completion in
            previous(.success("late"))
            completion(.success("current"))
            completion(.success("duplicate"))
        }, decode: { $0 as? String })
        #expect(value == "current")
    }

    @Test
    @MainActor
    func timeoutReleasesUnansweredScriptWait() async throws {
        let evaluation = WebKitScriptEvaluation()
        let submitted = ScriptSubmission()
        await #expect(throws: WebKitSkillRunnerError.timeout) {
            try await WebKitExecutor.withTimeout(
                .milliseconds(100),
                cancelOperation: { error in await evaluation.cancel(error) }
            ) {
                try await evaluation.run({ _ in submitted.started = true }, decode: { _ in () })
            }
        }
        #expect(submitted.started)
    }

    @MainActor
    private final class ScriptSubmission: NSObject, WKScriptMessageHandler {
        var started = false
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            started = true
        }
    }

    @Test
    @MainActor
    func unresolvedSkillPromiseTimesOut() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let script = try writeHTML(
            """
            window.runoRun = () => new Promise(resolve => {
              window.keepAlive = resolve;
              window.webkit.messageHandlers.entered.postMessage(true);
            });
            """, in: fixture.root
        )
        let submitted = ScriptSubmission()
        let config = try await WebKitExecutor.makeConfiguration()
        config.userContentController.add(submitted, name: "entered")
        let view = WKWebView(frame: .zero, configuration: config)
        let box = WebKitNavigationBox()
        view.navigationDelegate = box
        try await box.load(scriptURL: script, readAccessURL: fixture.root, into: view)
        try await box.requirePolicy(in: view)
        await #expect(throws: WebKitSkillRunnerError.timeout) {
            try await WebKitExecutor.withTimeout(
                .seconds(3), cancelOperation: { error in await box.cancel(in: view, with: error) }
            ) {
                try await box.call("return await window.runoRun()", in: view) { _ in () }
            }
        }
        #expect(submitted.started)
    }

    @Test
    @MainActor
    func runsLocalPureHTMLWithInjectedJSON() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let scriptURL = try writeHTML(
            """
            window.runoRun = async function(data) {
              const input = JSON.parse(data);
              return JSON.stringify({ result: input.value + ":ok" });
            };
            """,
            in: fixture.root
        )
        let response = try await WebKitSkillRunner().run(
            skill: sampleSkill(),
            scriptURL: scriptURL,
            readAccessURL: fixture.root,
            inputJSON: #"{"value":"hello"}"#,
            secret: nil,
            context: noopContext()
        )
        #expect(response.result == "hello:ok")
    }

    @Test
    @MainActor
    func networkAPIsAreBlockedInsideThePage() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let scriptURL = try writeHTML(
            """
            window.runoRun = async function() {
              let blocked = false;
              try { await fetch('https://example.com/private'); }
              catch (_) { blocked = true; }
              return JSON.stringify({ result: blocked ? 'blocked' : 'unblocked' });
            };
            """,
            in: fixture.root
        )
        let response = try await WebKitSkillRunner().run(
            skill: sampleSkill(),
            scriptURL: scriptURL,
            readAccessURL: fixture.root,
            inputJSON: "{}",
            secret: nil,
            context: noopContext()
        )
        #expect(response.result == "blocked")
    }

    @Test
    @MainActor
    func rejectsSecretBeforeScriptExecution() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let scriptURL = try writeHTML(
            """
            window.runoRun = async function() {
              return JSON.stringify({ result: 'must-not-run' });
            };
            """,
            in: fixture.root
        )
        await #expect(throws: WebKitSkillRunnerError.self) {
            try await WebKitSkillRunner().run(
                skill: sampleSkill(),
                scriptURL: scriptURL,
                readAccessURL: fixture.root,
                inputJSON: "{}",
                secret: "secret",
                context: noopContext()
            )
        }
    }

    @Test
    @MainActor
    func rejectsInvalidJSONResponseWithoutEchoingPayload() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.base) }
        let scriptURL = try writeHTML(
            """
            window.runoRun = async function() {
              return 'not-json-private-payload';
            };
            """,
            in: fixture.root
        )
        await #expect(throws: WebKitSkillRunnerError.invalidJSON) {
            try await WebKitSkillRunner().run(
                skill: sampleSkill(),
                scriptURL: scriptURL,
                readAccessURL: fixture.root,
                inputJSON: "{}",
                secret: nil,
                context: noopContext()
            )
        }
    }
    #endif
    #endif

    private func sampleSkill(
        capabilityRequirements: SkillCapabilityRequirements = .init(),
        selected: Bool = true,
        requiresSecret: Bool = false,
        executionSupport: SkillExecutionSupport = .available
    ) -> ManagedSkill {
        ManagedSkill(
            name: "sample-skill",
            description: "sample",
            instructions: "Use run_js.",
            builtIn: true,
            selected: selected,
            requiresSecret: requiresSecret,
            requiresSecretDescription: "",
            homepage: "",
            capabilityRequirements: capabilityRequirements,
            group: "built-in",
            relativePath: "built-in/sample-skill",
            excerpt: "Use run_js.",
            source: ManagedSkillSource(
                kind: .bundled,
                location: "built-in/sample-skill"
            ),
            executionSupport: executionSupport
        )
    }

    private func noopContext() -> ToolExecutionContext {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Runo-WebKit-context", isDirectory: true)
        return ToolExecutionContext(
            sessionID: "web-kit-test",
            sessionDirectoryURL: root.appendingPathComponent("session", isDirectory: true),
            sandboxRootURL: root.appendingPathComponent("sandbox", isDirectory: true)
        )
    }

    private func makeFixture() throws -> (base: URL, root: URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("Runo-WebKit-\(UUID().uuidString)", isDirectory: true)
        let root = base.appendingPathComponent("skill", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return (base, root)
    }

    private func writeHTML(_ script: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent("index.html")
        let html = "<!doctype html><html><body><script>\(script)</script></body></html>"
        try Data(html.utf8).write(to: url, options: .atomic)
        return url
    }
}
