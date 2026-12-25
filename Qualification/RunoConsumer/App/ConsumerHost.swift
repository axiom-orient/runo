#if DEBUG
import Foundation
import Observation
import Runo
import RunoManager
import RunoUIIntegration
import LanguageModelCore
import LanguageModelRuntime
import ChatGPTAccount
import ChatGPTTextProvider

/// Host configuration and qualification evidence only. Every visible screen is SDK UI.
@MainActor @Observable
final class ConsumerHost {
    let controller: AgentUIController
    let controlled: Bool
    let account: ChatGPTAccountSession
    private let reportURL: URL
    private let fixtureStore: ConsumerDocumentStore?
    private var reportGeneration = 0
    private var verificationStarted = false
    private var verificationAttempt: (url: URL, code: String, provider: String)?
    private var selectionEvidence: [String: Bool] = [:]
    private(set) var fixtureWrites: Int?
    private(set) var verificationSameSession: Bool?
    private(set) var verificationEvent: String?
    private(set) var error: String?

    private init(controller: AgentUIController, account: ChatGPTAccountSession, reportURL: URL,
                 controlled: Bool, fixtureStore: ConsumerDocumentStore?, fixtureWrites: Int?) {
        self.controller = controller; self.account = account; self.reportURL = reportURL
        self.controlled = controlled; self.fixtureStore = fixtureStore; self.fixtureWrites = fixtureWrites
    }

    static func selectedAccount() throws -> ChatGPTAccountSession {
        let args = ProcessInfo.processInfo.arguments
        let selected = args.firstIndex(of: "--test-run").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        let run = selected ?? RunoStorage.active
        guard !run.isEmpty, run.count < 100, run.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        return try RunoStorage.account(run)
    }

    /// Local unless the caller explicitly requests a subscription catalog. No interactive sign-in.
    static func checkAccountStatus() async throws -> String {
        let args = ProcessInfo.processInfo.arguments
        let account = try selectedAccount()
        let stage: String
        do {
            let state = try await account.status()
            switch state {
            case .ready, .expired:
                if args.contains("--verify-existing-catalog") {
                    let provider = try ChatGPTProviderConnector(account: account)
                    let models = try await provider.models()
                    stage = models.contains { $0.id.hasPrefix("gpt-") } ? "catalogReady" : "noGPT"
                } else if case .ready = state { stage = "ready" }
                else { stage = "expired" }
            case .signedOut: stage = "signedOut"
            case .authorizing: stage = "authorizing"
            }
        } catch let error as ChatGPTFailure {
            stage = error.code.rawValue
        } catch { stage = "catalogUnavailable" }
        try Data(stage.utf8).write(to: URL.documentsDirectory.appendingPathComponent("stage.txt"), options: .atomic)
        return stage
    }

    static func make() async throws -> ConsumerHost {
        let args = ProcessInfo.processInfo.arguments
        let explicitRun = args.firstIndex(of: "--test-run").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }
        let existingRun = RunoStorage.active
        let cleanup = args.contains("--selection-cleanup")
        if cleanup {
            guard let owned = explicitRun, owned.hasPrefix("selection-preserve-"), owned.count < 100,
                  owned.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }) else { throw CocoaError(.fileWriteInvalidFileName) }
            let ownedRoot = RunoStorage.directory(owned)
            if FileManager.default.fileExists(atPath: ownedRoot.path) { try FileManager.default.removeItem(at: ownedRoot) }
        }
        let existingChatGPT = args.contains("--existing-chatgpt-verification")
        let providerProbe = existingChatGPT || args.contains("--apple-chat-verification")
        let run = cleanup ? existingRun : (explicitRun ?? (providerProbe ? "probe-" + UUID().uuidString : existingRun))
        let useExistingAccount = args.contains("--use-existing-account") || (existingChatGPT && explicitRun == nil)
        let accountRun = useExistingAccount ? existingRun : run
        guard run.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }), run.count < 100 else { throw CocoaError(.fileWriteInvalidFileName) }
        let base = RunoStorage.directory(run)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let account = try RunoStorage.account(accountRun)
        let controller: AgentUIController
        var controlled = false
        var fixtureStore: ConsumerDocumentStore?
        var fixtureWrites: Int?
        #if DEBUG
        if args.contains("--controlled-ui") || args.contains("--unavailable-ui") {
            controlled = true
            var document: ConsumerDocument?
            var tools: [any ToolExecutor] = []
            if args.contains("--document-ui") {
                let store = ConsumerDocumentStore(url: base.appendingPathComponent("fixture-document.json"))
                document = try await store.load(); fixtureStore = store; fixtureWrites = document?.writes
                tools = [store.tool()]
            }
            let unavailable = args.contains("--unavailable-ui")
            let client = ConsumerControlledClient(document: document)
            let local = ClosureModelProviderConnector(
                descriptor: try ModelProviderDescriptor(id: "qualification", displayName: "검증용 AI", kind: .onDevice),
                availability: { unavailable ? .unavailable("검증용 준비 불가 상태") : .available },
                models: { [client.modelDescriptor!, ModelDescriptor(id: "qualification-alternate", providerID: "qualification", displayName: "다른 검증 모델", capabilities: .allKnown, contextWindowTokens: 100_000)] }, acquireRuntime: { _ in
                    .owned(try ModelRuntime(id: ModelRuntimeID(rawValue: UUID().uuidString), client: client, descriptor: client.modelDescriptor, cleanup: {}))
                })
            let remote = try ChatGPTProviderConnector(account: account)
            controller = AgentUIController(dataStore: .directory(base.appendingPathComponent("agent")),
                providers: try ModelProviderRegistry([local, remote]), initialProvider: try ModelProviderSelection(providerID: local.descriptor.id),
                context: document?.context, tools: tools, providerActions: [remote.descriptor.id: .chatGPT(account: account)])
        } else {
            controller = try .onDevice(dataDirectory: base.appendingPathComponent("agent"), account: account)
        }
        #else
        controller = try .onDevice(dataDirectory: base.appendingPathComponent("agent"), account: account)
        #endif
        #if DEBUG
        if controlled, args.contains("--skill-editor-ui") {
            await controller.open()
            let source = base.appendingPathComponent("skill-input")
            try FileManager.default.createDirectory(at: source.appendingPathComponent("references"), withIntermediateDirectories: true)
            try Data("---\nname: qualification-skill\ndescription: Skill file editing qualification\n---\nRead references/rules.md when needed.\n".utf8)
                .write(to: source.appendingPathComponent("SKILL.md"))
            try Data("Keep the supplied facts.".utf8).write(to: source.appendingPathComponent("references/rules.md"))
            await controller.importSkill(from: source)
        }
        #endif
        let host = ConsumerHost(controller: controller, account: account, reportURL: base.appendingPathComponent("report.json"),
                                controlled: controlled, fixtureStore: fixtureStore, fixtureWrites: fixtureWrites)
        if args.contains("--resume-existing-account") {
            guard !controlled, !providerProbe, !cleanup, !useExistingAccount, explicitRun == run,
                  case .ready = try await account.status() else { throw ChatGPTFailure(.signInRequired) }
            if existingRun != run {
                guard case .signedOut = try await RunoStorage.account(existingRun).status() else {
                    throw ChatGPTFailure(.invalidConfiguration)
                }
            }
            await controller.open()
            let provider = ChatGPTRuntime.providerID
            guard !controller.isBusy, !controller.isConnecting, !controller.needsOutcomeCheck,
                  try await controller.manager.providerAvailability(providerID: provider) == .available
            else { throw ChatGPTFailure(.modelUnavailable) }
            if controller.definition?.provider.providerID != provider {
                guard controller.snapshot == nil else { throw ChatGPTFailure(.invalidConfiguration) }
                _ = try await controller.manager.selectProvider(agentID: controller.agentID, .init(providerID: provider))
                await controller.open()
            }
            guard controller.definition?.provider.providerID == provider else {
                throw ChatGPTFailure(.modelUnavailable)
            }
            UserDefaults.standard.set(run, forKey: RunoStorage.preference)
        } else if !controlled, !providerProbe, args.contains("--chat-verification") {
            UserDefaults.standard.set(run, forKey: RunoStorage.preference)
        }
        await host.recordState(event: "created")
        return host
    }

    func refreshEvidence() async {
        do {
            if let fixtureStore { let value = try await fixtureStore.load(); fixtureWrites = value.writes; controller.context = value.context }
            await recordState(event: "conversation-readback")
        } catch { self.error = error.localizedDescription; controller.reportSettingsError(error) }
    }

    /// Optional test driver uses the same public controller as the visible SDK chat.
    /// It does not implement a chat, model, history store or authentication fallback.
    func runRequestedVerification() async {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--selection-one-shot") {
            await verifySelectionOnce()
            return
        }
        let existingChatGPT = arguments.contains("--existing-chatgpt-verification")
        let apple = arguments.contains("--apple-chat-verification")
        guard !verificationStarted, arguments.contains("--chat-verification") || existingChatGPT || apple else { return }
        verificationStarted = true
        guard !controlled else { await finishVerification("verification-controlled"); return }
        guard await waitWhile({ controller.isOpening }) else { await finishVerification("verification-open-timeout"); return }
        if controller.definition == nil { await controller.open() }
        guard !controller.needsOutcomeCheck, !controller.isBusy, !controller.isConnecting else {
            await finishVerification("verification-session-occupied"); return
        }
        let requested = existingChatGPT ? "chatgpt.subscription" : (apple ? "apple.foundation-models" : nil)
        do {
            if let requested {
                // Existing-account observation must never start an interactive authorization.
                if existingChatGPT { _ = try await controller.manager.modelCatalog(providerID: requested) }
                guard try await controller.manager.providerAvailability(providerID: requested) == .available else {
                    await finishVerification("verification-provider-unavailable"); return
                }
                _ = try await controller.manager.selectProvider(agentID: controller.agentID, .init(providerID: requested))
                await controller.open()
            }
            controller.newTask()
            guard controller.snapshot == nil, let provider = controller.currentProvider?.id,
                  requested == nil || requested == provider, controller.availability == .available else {
                await finishVerification("verification-provider-unavailable"); return
            }
            let folder = reportURL.deletingLastPathComponent()
            let id = UUID(uuidString: String(folder.lastPathComponent.suffix(36))) ?? UUID()
            let suffix = String(id.uuidString.prefix(8))
            let code = "RUNO-" + suffix
            let marker = folder.appendingPathComponent("chat-verification-" + (requested ?? "selected") + ".json")
            let started = ["event": "started", "code": code, "provider": provider]
            do { try JSONEncoder().encode(started).write(to: marker, options: .withoutOverwriting) }
            catch let error as CocoaError where error.code == .fileWriteFileExists {
                await finishVerification("verification-already-attempted"); return
            }
            verificationAttempt = (marker, code, provider)
            let first = ChatObservation(prompt: "확인 코드 " + code + "만 그대로 답해 주세요.", answer: code)
            guard let original = try await observe(first, previous: nil, provider: provider) else { return }
            if existingChatGPT { await finishVerification("verification-existing-chatgpt-completed", snapshot: original); return }
            let second = ChatObservation(prompt: "직전 확인 코드에서 RUNO-를 뺀 나머지만 답해 주세요.", answer: suffix)
            guard let final = try await observe(second, previous: original, provider: provider) else { return }
            verificationSameSession = true
            await finishVerification("verification-two-turn-chat", snapshot: final)
        } catch {
            self.error = error.localizedDescription
            await finishVerification("verification-failed")
        }
    }

    private func observe(_ task: ChatObservation, previous: SessionSnapshot?, provider: String) async throws -> SessionSnapshot? {
        guard controller.snapshot == previous, controller.currentProvider?.id == provider else {
            await finishVerification("verification-session-changed"); return nil
        }
        controller.draft = task.prompt
        guard controller.canSubmit else { await finishVerification("verification-submit-blocked"); return nil }
        controller.submit()
        guard await awaitIdle() else { await finishVerification("verification-response-timeout"); return nil }
        guard !controller.needsOutcomeCheck, controller.errorMessage == nil, controller.connectionError == nil,
              let displayed = controller.snapshot else { await finishVerification("verification-no-completed-turn"); return nil }
        let root = reportURL.deletingLastPathComponent().appendingPathComponent("agent")
        let stored = try await AgentDataStore.directory(root).storage.session(id: displayed.sessionID)
        guard controller.snapshot == displayed, controller.currentProvider?.id == provider else {
            await finishVerification("verification-session-changed"); return nil
        }
        switch task.evaluate(displayed: displayed, stored: stored, previous: previous, provider: provider) {
        case .matched: return stored
        case .differentAnswer: await finishVerification("verification-answer-mismatch", snapshot: stored)
        case .unconfirmed: await finishVerification("verification-turn-unconfirmed")
        }
        return nil
    }

    private func finishVerification(_ event: String, snapshot: SessionSnapshot? = nil) async {
        var result = event
        if let attempt = verificationAttempt {
            let receipt = ["event": event, "code": attempt.code,
                           "requestedProvider": attempt.provider, "provider": snapshot?.providerID ?? "", "model": snapshot?.modelID ?? "",
                           "session": snapshot?.sessionID ?? "", "revision": snapshot.map { String($0.revision) } ?? "",
                           "reply": snapshot?.messages.last(where: { $0.role == .assistant })?.id ?? ""]
            do { try JSONEncoder().encode(receipt).write(to: attempt.url, options: .atomic) }
            catch { self.error = error.localizedDescription; result = "verification-evidence-write-failed" }
            verificationAttempt = nil
        }
        verificationEvent = result
        await recordState(event: result)
    }
    private func verifySelectionOnce() async {
        guard !verificationStarted else { return }
        verificationStarted = true
        do {
            let marker = reportURL.deletingLastPathComponent().appendingPathComponent("request-attempted")
            guard !FileManager.default.fileExists(atPath: marker.path) else {
                await controller.open()
                while controller.isOpening { try await Task.sleep(for: .milliseconds(30)) }
                selectionEvidence["relaunchChoicePreserved"] = controller.currentProvider?.id == "lino.kilo"
                selectionEvidence["relaunchTranscriptPreserved"] = controller.snapshot?.messages.filter { $0.role == .user }.count == 1
                selectionEvidence["relaunchUnavailableSendBlocked"] = !controller.canSubmit
                await recordState(event: "one-shot-relaunch-observed"); return
            }
            while controller.isOpening { try await Task.sleep(for: .milliseconds(30)) }
            if controller.definition == nil { await controller.open() }
            let alternative = ClosureModelProviderConnector(
                descriptor: try ModelProviderDescriptor(id: "qualification.ready-no-inference", displayName: "Selection guard only", kind: .onDevice),
                availability: { .available }, models: { [.init(id: "guard", providerID: "qualification.ready-no-inference")] },
                acquireRuntime: { _ in throw CocoaError(.featureUnsupported) })
            try await controller.manager.providers.register(alternative)
            let chosen = try ModelProviderSelection(providerID: "lino.kilo")
            guard let actions = controller.providerActions[chosen.providerID] else { throw CocoaError(.featureUnsupported) }
            try await actions.prepare { _ in false }
            _ = try await controller.manager.selectProvider(agentID: controller.agentID, chosen, allowsAutomaticProviderSelection: true)
            try await actions.disconnect?()
            controller.draft = "Reply with exactly: selection preserved"
            await controller.open()
            selectionEvidence["unavailableChoicePreserved"] = controller.definition?.provider == chosen
            selectionEvidence["readyAlternativeDidNotReplaceChoice"] = controller.currentProvider?.id == chosen.providerID
            selectionEvidence["draftPreserved"] = controller.draft == "Reply with exactly: selection preserved"
            selectionEvidence["unavailableSendBlocked"] = !controller.canSubmit
            guard selectionEvidence.values.allSatisfy({ $0 }) else { throw CocoaError(.featureUnsupported) }
            controller.selectProvider(chosen, openURL: { _ in false })
            while controller.isConnecting { try await Task.sleep(for: .milliseconds(30)) }
            guard controller.canSubmit else { throw CocoaError(.featureUnsupported) }
            try Data("one request only".utf8).write(to: marker, options: .atomic)
            controller.submit()
            guard await awaitIdle(), controller.snapshot?.status == .completed else {
                await recordState(event: "one-shot-response-failed"); return
            }
            let saved = controller.snapshot
            await controller.open()
            selectionEvidence["completedConversationRestored"] = controller.snapshot == saved
            try await actions.disconnect?()
            await controller.open()
            selectionEvidence["revokedCompletedChoicePreserved"] = controller.currentProvider?.id == chosen.providerID
            selectionEvidence["completedTranscriptPreserved"] = controller.snapshot == saved
            selectionEvidence["oneUserMessage"] = controller.snapshot?.messages.filter { $0.role == .user }.count == 1
            await recordState(event: selectionEvidence.values.allSatisfy({ $0 }) ? "one-shot-selection-passed" : "one-shot-selection-failed")
        } catch {
            self.error = error.localizedDescription
            await recordState(event: "one-shot-selection-failed")
        }
    }

    private func awaitIdle() async -> Bool {
        await waitWhile { controller.isBusy }
    }

    private func waitWhile(_ pending: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(120))
        while pending(), ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(30)) } catch { return false }
        }
        return !Task.isCancelled && !pending()
    }

    func recordState(event: String) async {
        reportGeneration += 1
        let generation = reportGeneration
        let messages = controller.snapshot?.messages ?? []
        var value: [String: Any] = [
            "schema": "runo.consumer-chat-evidence/2", "event": event,
            "capturedAt": ISO8601DateFormatter().string(from: Date()), "pid": ProcessInfo.processInfo.processIdentifier,
            "selectionEvidence": selectionEvidence, "controlledModel": controlled, "isBusy": controller.isBusy, "isConnecting": controller.isConnecting,
            "agentID": controller.agentID, "hasHostContext": controller.context != nil,
            "providerID": controller.definition?.provider.providerID ?? "none",
            "sessionID": controller.snapshot?.sessionID ?? "none", "sessionProviderID": controller.snapshot?.providerID ?? "none",
            "modelID": controller.snapshot?.modelID ?? "none",
            "bundleVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
            "providerReadiness": controller.providerAvailability.mapValues { String(describing: $0) },
            "providerReadinessErrors": controller.providerErrors,
            "providerAvailable": controller.availability == .available, "sessionStatus": controller.snapshot?.status.rawValue ?? "none",
            "userMessageCount": messages.filter { $0.role == .user }.count,
            "assistantMessageCount": messages.filter { $0.role == .assistant && !$0.content.isEmpty }.count,
            "approvalPending": controller.approval != nil, "requiresOutcomeCheck": controller.needsOutcomeCheck,
            "connectionError": controller.connectionError ?? "", "executionError": controller.errorMessage ?? "",
            "output": controller.output ?? "", "error": controller.errorMessage ?? controller.connectionError ?? error ?? ""
        ]
        if let last = messages.last(where: { $0.role == .assistant }) {
            let names: Set<String> = ["routeID", "routingRevision", "routingFingerprint", "origin", "requestedModel", "actualModel", "catalogFingerprint", "wireContract", "wireUpstreamRevision"]
            let safe = last.metadata.filter { names.contains($0.key) }
            if !safe.isEmpty, let data = try? JSONEncoder().encode(safe),
               let fields = try? JSONSerialization.jsonObject(with: data) { value["modelProvenance"] = fields }
        }
        if let transitions = controller.snapshot?.metadata[AgentCommandIdentity.providerTransitionMetadataKey],
           let data = try? JSONEncoder().encode(transitions),
           let fields = try? JSONSerialization.jsonObject(with: data) { value["providerTransitions"] = fields }
        if let fixtureWrites { value["fixtureDocumentWrites"] = fixtureWrites }
        if let verificationSameSession { value["verificationSameSession"] = verificationSameSession }
        if let verificationEvent { value["verificationEvent"] = verificationEvent }
        do {
            switch try await account.status() {
            case .ready: value["accountStatus"] = "ready"
            case .signedOut: value["accountStatus"] = "signedOut"
            case .expired: value["accountStatus"] = "expired"
            case .authorizing: value["accountStatus"] = "authorizing"
            }
        } catch { value["accountStatus"] = "failed"; value["accountError"] = error.localizedDescription }
        guard generation == reportGeneration else { return }
        do { try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]).write(to: reportURL, options: .atomic) }
        catch { self.error = error.localizedDescription; controller.reportSettingsError(error) }
    }
}

#endif
