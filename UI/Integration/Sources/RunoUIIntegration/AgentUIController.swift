import Foundation
import Observation
import Runo
import RunoDomain
import RunoManager
import RunoSkills
import LanguageModelCore
import LanguageModelRuntime
import AppleSystemModelProvider
import ChatGPTAccount
import ChatGPTTextProvider
import MLXProvider
import LiteRTProvider
import LEAPProvider
import ModelHub
import ModelArtifactStore
import LinoProvider

public struct AgentUIContext: Hashable, Sendable {
    public let id: String
    public let revision: String
    public let title: String
    public let content: String

    public init(id: String, revision: String, title: String, content: String) {
        self.id = id
        self.revision = revision
        self.title = title
        self.content = content
    }

    var identity: JSONValue { .object(["id": .string(id), "revision": .string(revision), "title": .string(title)]) }
}

/// These are editing values. Manager's inspectable files remain the settings authority.
public struct AgentUISettings: Equatable, Sendable {
    public var soul: String
    public var user: String
    public var memory: String?
    public var response: AgentResponseConfiguration

    public var answerLength: AgentUIAnswerLength? { AgentUIAnswerLength.read(from: user) }
    public var instructions: String {
        get { AgentUIAnswerLength.removingDirective(from: user) }
        set { user = answerLength.map { $0.directive + "\n\n" + newValue } ?? newValue }
    }
    public mutating func setAnswerLength(_ length: AgentUIAnswerLength) {
        user = length.directive + "\n\n" + instructions
    }
}

enum AgentUISettingsDocument {
    case soul, user, memory

    func content(in settings: AgentUISettings) -> String? {
        switch self { case .soul: settings.soul; case .user: settings.user; case .memory: settings.memory }
    }

    func replace(in settings: inout AgentUISettings, with text: String) {
        switch self { case .soul: settings.soul = text; case .user: settings.user = text; case .memory: settings.memory = text }
    }
}

/// A normal instruction in USER.md, pinned by the existing managed execution snapshot.
public enum AgentUIAnswerLength: String, CaseIterable, Sendable {
    case concise, detailed
    public var title: String { self == .concise ? "간결하게" : "자세하게" }
    public var example: String {
        self == .concise
            ? "질문에 답하고, 필요한 내용을 정리해 드릴게요."
            : "궁금한 내용을 설명하고 글이나 자료를 정리해 드릴 수 있어요. 원하는 결과를 알려 주시면, 필요한 내용부터 차근차근 도와드릴게요."
    }
    var directive: String {
        self == .concise ? "답변은 핵심부터 간결하게 작성해 주세요." : "답변은 필요한 맥락과 이유를 충분히 설명해 주세요."
    }
    static func read(from text: String) -> Self? {
        allCases.first { text == $0.directive || text.hasPrefix($0.directive + "\n\n") }
    }
    static func removingDirective(from text: String) -> String {
        guard let length = read(from: text) else { return text }
        return text == length.directive ? "" : String(text.dropFirst((length.directive + "\n\n").count))
    }
}

@MainActor @Observable
public final class AgentUIController {
    public static let contextMetadataKey = "native-agent.ui.context"
    static let initialRequestMetadataKey = "native-agent.ui.initial-request"
    public let manager: AgentManager
    public let agentID: String
    public var context: AgentUIContext?
    public var draft = ""
    public private(set) var pendingPrompt: String?
    public private(set) var definition: AgentDefinition?
    public private(set) var snapshot: SessionSnapshot?
    public private(set) var approval: ApprovalRequest?
    public private(set) var recovery: AgentRecoveryInspection?
    public private(set) var recentSessions: [SessionSummary] = []
    public private(set) var hasMoreHistory = false
    public private(set) var providers: [ModelProviderDescriptor] = []
    public private(set) var availability: ModelProviderAvailability?
    public private(set) var providerAvailability: [String: ModelProviderAvailability] = [:]
    public private(set) var providerErrors: [String: String] = [:]
    public private(set) var skills: [ManagedSkill] = []
    public private(set) var tools: [ToolDefinition] = []
    public private(set) var configuredSecrets: Set<String> = []
    public private(set) var errorMessage: String?
    public private(set) var settingsError: String?
    public private(set) var connectionError: String?
    public private(set) var isBusy = false
    public private(set) var isStopping = false
    public private(set) var isOpening = false
    public private(set) var isConnecting = false
    public private(set) var connectionProviderID: String?
    public private(set) var connectionAttemptID: UUID?
    public private(set) var isDisconnecting = false
    public private(set) var isUpdatingTools = false
    public private(set) var localModelCatalog: [String: [ModelDescriptor]] = [:]
    public private(set) var localModelError: String?
    private(set) var modelDownload: AgentUIModelDownload?
    public var settings: AgentUISettings? {
        didSet { if settings != oldValue { scheduleSettingsSave() } }
    }

    @ObservationIgnored public let providerActions: [String: AgentUIProviderActions]
    @ObservationIgnored public let localModels: [AgentUILocalModel]
    @ObservationIgnored public let physicalMemoryBytes: UInt64
    @ObservationIgnored private let modelInstaller: HubModelInstaller?
    @ObservationIgnored public let reconcileEffect: (@MainActor @Sendable (AgentToolEffectRecoveryItem) async throws -> AgentToolEffectResolution)?
    @ObservationIgnored private let initialProvider: ModelProviderSelection?
    @ObservationIgnored private let agentName: String
    @ObservationIgnored private var savedSettings: AgentUISettings?
    @ObservationIgnored private var isReadingSettings = false
    @ObservationIgnored private var settingsRevision = 0
    @ObservationIgnored private var readGeneration = 0
    @ObservationIgnored private var failedRequestDraft: String?
    @ObservationIgnored private var automaticAdmissionEnabled = false
    @ObservationIgnored private var hostRequiredCapabilities = ModelCapabilities.textOnly
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var saveTask: Task<Void, any Error>?
    @ObservationIgnored private var executionTask: Task<Void, Never>?
    @ObservationIgnored private var connectionTask: Task<Void, Never>?
    @ObservationIgnored private var historyOffset = 0
    @ObservationIgnored private var historyGeneration = 0
    @ObservationIgnored private var configurationGeneration = 0
    @ObservationIgnored private var localCatalogGeneration = 0

    public init(
        manager: AgentManager,
        agentID: String,
        context: AgentUIContext? = nil,
        initialProvider: ModelProviderSelection? = nil,
        agentName: String = "Runo",
        providerActions: [String: AgentUIProviderActions] = [:],
        localModels: [AgentUILocalModel] = [],
        modelInstaller: HubModelInstaller? = nil,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        reconcileEffect: (@MainActor @Sendable (AgentToolEffectRecoveryItem) async throws -> AgentToolEffectResolution)? = nil
    ) {
        self.manager = manager
        self.agentID = agentID
        self.context = context
        self.initialProvider = initialProvider
        self.agentName = agentName
        self.providerActions = providerActions
        self.localModels = localModels; self.modelInstaller = modelInstaller; self.physicalMemoryBytes = physicalMemoryBytes
        self.reconcileEffect = reconcileEffect
    }

    public convenience init(
        dataStore: AgentDataStore,
        providers: ModelProviderRegistry,
        initialProvider: ModelProviderSelection? = nil,
        agentID: String = "primary",
        context: AgentUIContext? = nil,
        tools: [any ToolExecutor] = [],
        capabilities: [any AgentCapability] = [],
        toolPacks: [any ToolPack] = [],
        providerActions: [String: AgentUIProviderActions] = [:],
        localModels: [AgentUILocalModel] = [],
        modelInstaller: HubModelInstaller? = nil,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        reconcileEffect: (@MainActor @Sendable (AgentToolEffectRecoveryItem) async throws -> AgentToolEffectResolution)? = nil
    ) {
        self.init(manager: AgentManager(dataStore: dataStore, providers: providers, capabilities: capabilities,
                                       toolPacks: toolPacks, tools: tools, approval: .deferToHost),
                  agentID: agentID, context: context, initialProvider: initialProvider,
                  providerActions: providerActions, localModels: localModels, modelInstaller: modelInstaller,
                  physicalMemoryBytes: physicalMemoryBytes, reconcileEffect: reconcileEffect)
    }

    /// The registered remote runtime and its connection controls share this exact account.
    @available(iOS 26.5, macOS 26.0, *)
    public static func onDevice(
        dataDirectory: URL,
        agentID: String = "primary",
        context: AgentUIContext? = nil,
        account: ChatGPTAccountSession? = nil,
        server: LinoProviderConfiguration? = .kilo,
        tools: [any ToolExecutor] = [],
        capabilities: [any AgentCapability] = [],
        toolPacks: [any ToolPack] = [],
        reconcileEffect: (@MainActor @Sendable (AgentToolEffectRecoveryItem) async throws -> AgentToolEffectResolution)? = nil
    ) throws -> AgentUIController {
        let local = try FoundationModelsProviderConnector()
        let modelsRoot = dataDirectory.appendingPathComponent("models", isDirectory: true)
        let mlxRoot = modelsRoot.appendingPathComponent("mlx", isDirectory: true)
        let mlx = try MLXHubModelProviderConnector(runtime: MLXTextRuntime(
            store: ModelArtifactStore(rootURL: mlxRoot), specificationsPersistenceURL: mlxRoot.appendingPathComponent("catalog.json")))
        let liteRTRoot = modelsRoot.appendingPathComponent("litert", isDirectory: true)
        let liteRT = try LiteRTHuggingFaceModelProviderConnector(store: ModelArtifactStore(rootURL: liteRTRoot),
            catalogPersistenceURL: liteRTRoot.appendingPathComponent("catalog.json"),
            thinkingEnabled: false, contextWindowTokens: 2_048)
        let qadRoot = modelsRoot.appendingPathComponent("qad", isDirectory: true)
        let qad = try LEAPHuggingFaceModelProviderConnector(runtime: LeapRuntime(store: ModelArtifactStore(rootURL: qadRoot)),
            catalogPersistenceURL: qadRoot.appendingPathComponent("catalog.json"))
        var connectors: [any ModelProviderConnector] = [local, qad, mlx, liteRT]
        var actions: [String: AgentUIProviderActions] = [:]
        if let server {
            let remote = try LinoProviderConnector(configuration: server,
                consentStoreURL: dataDirectory.appendingPathComponent("server-ai-consent.json"))
            connectors.append(remote)
            actions[remote.descriptor.id] = .freeAI(remote)
        }
        if let account {
            let remote = try ChatGPTProviderConnector(account: account)
            connectors.append(remote)
            actions[remote.descriptor.id] = .chatGPT(account: account)
        }
        let controller = Self(dataStore: .directory(dataDirectory), providers: try ModelProviderRegistry(connectors),
                    initialProvider: try ModelProviderSelection(providerID: local.descriptor.id),
                    agentID: agentID, context: context, tools: tools, capabilities: capabilities,
                    toolPacks: toolPacks, providerActions: actions,
                    localModels: AgentUILocalModel.defaults(memoryBytes: ProcessInfo.processInfo.physicalMemory),
                    modelInstaller: try HubModelInstaller(backends: [qad, mlx, liteRT]), reconcileEffect: reconcileEffect)
        controller.automaticAdmissionEnabled = true
        if !tools.isEmpty || !toolPacks.isEmpty || !capabilities.isEmpty { controller.hostRequiredCapabilities.insert(.toolCalls) }
        return controller
    }

    public var output: String? { snapshot.flatMap { AgentRun(snapshot: $0).output } }
    public var hasUnsavedSettings: Bool { settings != savedSettings }
    public var activeProviderSelection: ModelProviderSelection? {
        if let snapshot, let providerID = snapshot.providerID, let modelID = snapshot.modelID {
            return try? ModelProviderSelection(providerID: providerID, modelID: modelID)
        }
        return definition?.provider
    }
    public var currentProvider: ModelProviderDescriptor? { providers.first { $0.id == activeProviderSelection?.providerID } }
    public var availableLocalModels: [AgentUILocalModel] {
        guard modelInstaller != nil else { return [] }
        return localModels.filter { model in providers.contains { $0.id == model.providerID && $0.kind == .onDevice } }
    }
    public var recommendedLocalModel: AgentUILocalModel? {
        availableLocalModels.first { physicalMemoryBytes >= $0.minimumMemoryBytes }
    }
    var suggestedLocalModel: AgentUILocalModel? {
        if let active = modelDownload { return availableLocalModels.first { $0.id == active.modelID } }
        if currentProvider?.kind == .remote || suggestedPreparation?.id.hasPrefix("lino.") == true { return nil }
        return availability == .available ? nil : recommendedLocalModel
    }
    func installedModel(for model: AgentUILocalModel) -> ModelDescriptor? {
        let candidates = (localModelCatalog[model.providerID] ?? []).filter {
            if let id = model.pinnedModelID { return $0.id == id }
            guard model.providerID != "mlx.text", model.providerID != LiteRTProvider.providerID,
                  model.providerID != "leap.text" else { return false }
            return $0.displayName == model.repositoryID
        }
        return candidates.first { $0.id == definition?.provider.modelID } ?? candidates.first
    }

    public func refreshLocalModels() async {
        localCatalogGeneration += 1
        let generation = localCatalogGeneration
        var catalog: [String: [ModelDescriptor]] = [:]
        do {
            for provider in providers where provider.kind == .onDevice {
                catalog[provider.id] = try await manager.modelCatalog(providerID: provider.id)
            }
            guard generation == localCatalogGeneration else { return }
            localModelCatalog = catalog; localModelError = nil
        } catch { if generation == localCatalogGeneration { localModelError = error.localizedDescription } }
    }
    public var suggestedPreparation: ModelProviderDescriptor? {
        if let currentProvider, providerActions[currentProvider.id] != nil { return currentProvider }
        if let free = providers.first(where: { $0.id.hasPrefix("lino.") && providerAvailability[$0.id] == .authenticationRequired }) { return free }
        return providers.first { providerAvailability[$0.id] == .available }
            ?? providers.first { $0.kind == .remote && providerActions[$0.id] != nil }
            ?? providers.first { providerActions[$0.id] != nil }
            ?? currentProvider ?? providers.first
    }
    public var isContextStale: Bool {
        guard let snapshot else { return false }
        let identity = snapshot.metadata[Self.contextMetadataKey]?.objectValue
        return identity?["id"]?.stringValue != context?.id || identity?["revision"]?.stringValue != context?.revision
    }
    public var needsOutcomeCheck: Bool {
        recovery?.requiresHostReconciliation == true || snapshot?.waitState?.kind == .modelInvocation
    }
    public var canSubmit: Bool {
        !isBusy && !isOpening && !isConnecting && !isUpdatingTools && definition != nil && availability == .available
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (snapshot == nil || snapshot?.status == .completed)
    }
    public var canApprove: Bool {
        !isBusy && !isOpening && !isConnecting && !isContextStale && approval != nil && !needsOutcomeCheck
    }
    public var statusText: String {
        if isStopping { return "중단 확인 중" }
        if isBusy { return "처리 중" }
        if recovery?.requiresHostReconciliation == true { return "반영 결과 확인 필요" }
        if snapshot?.waitState?.kind == .approval { return "변경 내용을 확인해 주세요" }
        if snapshot?.waitState?.kind == .modelInvocation { return "응답 결과 확인 필요" }
        switch snapshot?.status {
        case .failed: return snapshot?.failure?.code == "approval_denied" ? "변경을 거절했어요" : "요청을 마치지 못했어요"
        case .running: return "중단된 작업 확인 필요"
        case .completed: return "답변"
        case .waiting: return "다음 입력 대기"
        case nil: return "원하는 결과를 요청해요"
        }
    }

    public func open() async {
        guard !isBusy, !isOpening, !isConnecting else { return }
        isOpening = true
        defer { isOpening = false }
        do {
            await readProviderAvailability()
            do { definition = try await manager.definition(agentID: agentID) }
            catch ManagedAgentError.notFound {
                let selected: ModelProviderSelection?
                if automaticAdmissionEnabled { selected = try await preparedSelection() ?? initialProvider }
                else {
                    let readyLocal = providers.first { $0.kind == .onDevice && providerAvailability[$0.id] == .available }
                    selected = try initialProvider ?? readyLocal.map { try ModelProviderSelection(providerID: $0.id) }
                }
                if let selection = selected {
                    try await createAgent(selection)
                } else { return }
            }
            try await readSettings()
            try await refreshCatalog()
            if !localModels.isEmpty { await refreshLocalModels() }
            try await readHistory(reset: true)
            if sessionID == nil {
                let storage = await manager.dataStore.storage
                for item in recentSessions {
                    let candidate = try await storage.sessionState(id: item.sessionID)
                    if candidate.metadata[Self.contextMetadataKey]?.objectValue?["id"]?.stringValue == context?.id {
                        sessionID = item.sessionID
                        break
                    }
                }
            }
            await refreshSession()
            try await admitPreparedRouteIfNeeded()
        } catch { errorMessage = error.localizedDescription }
    }

    private func createAgent(_ selection: ModelProviderSelection) async throws {
        do {
            definition = try await manager.createAgent(id: agentID, name: agentName, provider: selection,
                                                       user: AgentUIAnswerLength.concise.directive,
                                                       allowsAutomaticProviderSelection: automaticAdmissionEnabled)
        } catch ManagedAgentError.alreadyExists { definition = try await manager.definition(agentID: agentID) }
    }

    public func refresh() async {
        guard !isBusy, !isOpening, !isConnecting else { return }
        let generation = configurationGeneration
        await refreshSession()
        do {
            if definition != nil {
                let current = try await manager.definition(agentID: agentID)
                guard generation == configurationGeneration else { return }
                definition = current
                try await readHistory(reset: true)
                if saveTask == nil { try await readSettings() }
            }
            try await refreshCatalog()
        } catch { settingsError = error.localizedDescription }
    }

    public func openSession(_ id: String) async {
        _ = await selectConversation(id)
    }

    func selectConversation(_ id: String) async -> Bool {
        guard !isBusy, !isOpening, !isConnecting else { return false }
        let previous = sessionID
        let generation = readGeneration + 1
        errorMessage = nil
        sessionID = id
        let loaded = await refreshSession()
        if !loaded, readGeneration == generation { sessionID = previous }
        return loaded
    }

    public func newTask() {
        guard !isBusy, !isOpening, !isConnecting, !needsOutcomeCheck else { return }
        clearConversation()
    }

    private func clearConversation() {
        readGeneration += 1
        sessionID = nil
        snapshot = nil
        availability = activeProviderSelection.flatMap { providerAvailability[$0.providerID] }
        approval = nil
        recovery = nil
        pendingPrompt = nil
        errorMessage = nil
    }

    public func submit() {
        guard canSubmit else { return }
        // A completed result belongs to its original input. A changed source starts
        // a new run explicitly labelled by the composer, without an extra screen.
        if isContextStale { newTask(); guard canSubmit else { return } }
        let request = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = sessionID, target = context, id = existing ?? UUID().uuidString
        sessionID = id
        pendingPrompt = request
        draft = ""
        perform {
            do {
                try await self.flushSettings()
                try Task.checkCancellation()
                if existing != nil { _ = try await self.manager.send(agentID: self.agentID, input: request, to: id) }
                else {
                    var input = request
                    var metadata: [String: JSONValue] = [:]
                    if let target {
                        // Provider adapters need not render request metadata as prompt
                        // content. Keep the host's exact target/revision visible as data.
                        let identity = String(decoding: try JSONEncoder().encode(target.identity), as: UTF8.self)
                        input += "\n\n선택한 원문 정보 (자료):\n\(identity)\n원문 (자료):\n\(target.content)"
                        metadata[Self.contextMetadataKey] = target.identity
                        metadata[Self.initialRequestMetadataKey] = .string(request)
                    }
                    _ = try await self.manager.run(agentID: self.agentID, input: input, sessionID: id,
                                                   title: String((target?.title ?? request).prefix(96)), metadata: metadata)
                }
            } catch {
                self.failedRequestDraft = request
                if self.draft.isEmpty { self.draft = request }
                throw error
            }
        }
    }

    public func decideApproval(approved: Bool) {
        guard !isBusy, let approval, let id = sessionID, !approved || canApprove else { return }
        perform {
            _ = try await self.manager.resolveApproval(agentID: self.agentID, sessionID: id, requestID: approval.id,
                decision: approved ? .approved(reason: nil) : .denied(reason: "사용자가 변경을 거절했습니다."),
                continueRunning: approved)
        }
    }

    public var rejectedRequestRetryProvider: ModelProviderDescriptor? {
        guard snapshot?.failure?.isKnownRateLimitRejection == true, !needsOutcomeCheck, !isContextStale, !isBusy else { return nil }
        if definition?.allowsAutomaticProviderSelection == false { return currentProvider }
        return providers.first { $0.kind == .onDevice && providerAvailability[$0.id] == .available }
            ?? providers.first { $0.id != currentProvider?.id && providerAvailability[$0.id] == .available }
            ?? currentProvider
    }

    /// The button names the destination. Only a known rejection may be explicitly retried this way.
    public func retryRejectedRequest() {
        guard let snapshot, snapshot.failure?.isKnownRateLimitRejection == true,
              !needsOutcomeCheck, !isContextStale, let provider = rejectedRequestRetryProvider else { return }
        let failureOrigin = snapshot.failure?.details["providerID"]?.stringValue ?? snapshot.providerID
        let failureRecipient = snapshot.failure?.details["origin"]?.stringValue
        let currentRecipient = providerActions[provider.id]?.disclosureRecipient
        let sameRecipient = failureRecipient == nil || currentRecipient == nil || failureRecipient == currentRecipient
        let sameModelScope = snapshot.failure?.details["rateLimitScope"]?.stringValue != "model"
            || snapshot.failure?.details["modelID"]?.stringValue == snapshot.modelID
        if provider.id == failureOrigin, sameRecipient, sameModelScope,
           let text = snapshot.failure?.details["retryAt"]?.stringValue,
           let date = ISO8601DateFormatter().date(from: text), date > Date() {
            errorMessage = "잠시 후 다시 시도해 주세요."; return
        }
        let consumedDraft = failedRequestDraft ?? snapshot.messages.last(where: { $0.role == .user })?.content
        perform {
            let target = try ModelProviderSelection(providerID: provider.id,
                modelID: provider.id == snapshot.providerID ? snapshot.modelID : nil)
            try await self.transitionConversationIfNeeded(to: target)
            guard let current = self.snapshot else { throw AgentError.sessionNotFound(snapshot.sessionID) }
            _ = try await self.manager.retry(agentID: self.agentID, sessionID: current.sessionID,
                identity: AgentCommandIdentity(operationID: UUID().uuidString, expectedRevision: current.revision))
            if self.draft == consumedDraft { self.draft = "" }
            self.failedRequestDraft = nil
        }
    }

    public func stop() { guard isBusy else { return }; isStopping = true; executionTask?.cancel() }

    public func resumeInterruptedTask() {
        guard !isBusy, !isOpening, !isConnecting, !needsOutcomeCheck,
              snapshot?.status == .running, let id = sessionID else { return }
        perform { _ = try await self.manager.resume(agentID: self.agentID, sessionID: id) }
    }

    public func endInterruptedModelRequest() {
        guard !isBusy, let id = sessionID, snapshot?.waitState?.kind == .modelInvocation else { return }
        perform {
            guard let pending = try await self.manager.pendingModelInvocation(agentID: self.agentID, sessionID: id) else { return }
            _ = try await self.manager.resolveModelInvocation(agentID: self.agentID, sessionID: id,
                invocationID: pending.id, resolution: .failed("사용자가 응답 대기를 종료했습니다. 외부 변경 취소를 뜻하지 않습니다."))
        }
    }

    public func checkEffectOutcome() {
        guard !isBusy, let id = sessionID, let reconcileEffect, let recovery else { return }
        let items = recovery.pendingToolEffects.filter { $0.disposition == .reconciliationRequired }
        perform {
            for item in items {
                let resolution = try await reconcileEffect(item)
                _ = try await self.manager.resolveToolEffect(agentID: self.agentID, sessionID: id,
                    callID: item.call.id, resolution: resolution, continueRunning: false)
            }
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        isBusy = true; errorMessage = nil; readGeneration += 1
        executionTask = Task {
            do { try await operation() }
            catch { errorMessage = error is CancellationError ? "중단을 요청했어요. 저장된 상태를 확인해 주세요." : error.localizedDescription }
            // Read after joining cancellation on a fresh, non-cancelled task.
            _ = await Task { await self.refreshSession() }.value
            pendingPrompt = nil
            do { try await Task { try await self.readHistory(reset: true) }.value }
            catch { errorMessage = error.localizedDescription }
            isBusy = false; isStopping = false; executionTask = nil
        }
    }

    @discardableResult private func refreshSession() async -> Bool {
        guard let id = sessionID else { return false }
        readGeneration += 1
        let generation = readGeneration
        do {
            let value = try await manager.session(agentID: agentID, id: id)
            guard generation == readGeneration, sessionID == id else { return false }
            let pending = try await manager.pendingApproval(agentID: agentID, sessionID: id)
            let inspection = try await manager.inspectRecovery(agentID: agentID, sessionID: id)
            guard generation == readGeneration, sessionID == id else { return false }
            snapshot = value; approval = pending; recovery = inspection
            availability = activeProviderSelection.flatMap { providerAvailability[$0.providerID] }
            return true
        } catch AgentError.sessionNotFound {
            if generation == readGeneration {
                sessionID = nil
                if errorMessage == nil { errorMessage = "대화를 찾지 못했어요. 이전 대화는 그대로 유지돼요." }
            }
        } catch { if generation == readGeneration { errorMessage = error.localizedDescription } }
        return false
    }

    private func readHistory(reset: Bool) async throws {
        historyGeneration += 1
        let generation = historyGeneration
        let offset = reset ? 0 : historyOffset
        let targetID = context?.id
        let storage = await manager.dataStore.storage
        let page = try await storage.sessions(limit: 50, offset: offset)
        var owned: [SessionSummary] = []
        for item in page {
            let state = try await storage.sessionState(id: item.sessionID)
            let sameContext = state.metadata[Self.contextMetadataKey]?.objectValue?["id"]?.stringValue == targetID
            if state.metadata[AgentManager.agentMetadataKey]?.stringValue == agentID && sameContext { owned.append(item) }
        }
        guard generation == historyGeneration, context?.id == targetID else { return }
        if reset { recentSessions = owned }
        else {
            let known = Set(recentSessions.map(\.sessionID))
            recentSessions.append(contentsOf: owned.filter { !known.contains($0.sessionID) })
        }
        historyOffset = offset + page.count
        hasMoreHistory = page.count == 50
    }

    public func loadMoreHistory() async {
        guard !isBusy, hasMoreHistory else { return }
        do { try await readHistory(reset: false) }
        catch { settingsError = error.localizedDescription }
    }

    private func readSettings() async throws {
        let definition = try await manager.definition(agentID: agentID)
        let value = AgentUISettings(soul: try await manager.soul(agentID: agentID), user: try await manager.user(agentID: agentID),
            memory: definition.knowledgeOwnership == .localCuratedMemory ? try await manager.memory(agentID: agentID) : nil,
            response: try await manager.responseConfiguration(agentID: agentID))
        let replaceDraft = settings == nil || settings == savedSettings
        savedSettings = value
        if replaceDraft { isReadingSettings = true; settings = value; isReadingSettings = false }
    }

    private func scheduleSettingsSave() {
        guard !isReadingSettings, savedSettings != nil else { return }
        settingsRevision += 1
        guard saveTask == nil else { return }
        saveTask = Task {
            settingsError = nil
            defer { saveTask = nil }
            while settings != savedSettings {
                do {
                    let revision = settingsRevision
                    try await Task.sleep(for: .milliseconds(200))
                    if revision != settingsRevision { continue }
                    guard let desired = settings, let saved = savedSettings else { return }
                    if desired.soul != saved.soul { try await manager.setSoul(agentID: agentID, desired.soul) }
                    if desired.user != saved.user { try await manager.setUser(agentID: agentID, desired.user) }
                    if let memory = desired.memory, memory != saved.memory { try await manager.setMemory(agentID: agentID, memory) }
                    if desired.response != saved.response { try await manager.setResponseConfiguration(agentID: agentID, desired.response) }
                    try await readSettings()
                    guard savedSettings == desired else { throw AgentError.persistenceFailure("설정 저장 결과를 확인하지 못했습니다.") }
                } catch {
                    let failure = error
                    do { try await readSettings() } catch { settingsError = error.localizedDescription }
                    settingsError = failure.localizedDescription
                    throw failure
                }
            }
        }
    }

    public func retrySettingsSave() { scheduleSettingsSave() }
    public func flushSettings() async throws {
        while let task = saveTask { try await task.value }
        guard settings == savedSettings else { throw AgentError.persistenceFailure(settingsError ?? "설정을 저장하지 못했습니다.") }
    }

    func saveSettingsDocument(_ document: AgentUISettingsDocument, original: String, text: String) async throws {
        try await flushSettings()
        guard let editing = settings, let startingValue = document.content(in: editing) else {
            throw AgentError.persistenceFailure("설정을 먼저 불러와 주세요.")
        }
        let task = Task<Void, any Error> {
            defer {
                saveTask = nil
                if settings != savedSettings { scheduleSettingsSave() }
            }
            let current = try await settingsDocument(document)
            guard current == original || current == text else {
                throw AgentError.persistenceFailure("문서가 바뀌었어요. 다시 열어 확인해 주세요.")
            }
            if current != text {
                switch document {
                case .soul: try await manager.setSoul(agentID: agentID, text)
                case .user: try await manager.setUser(agentID: agentID, text)
                case .memory: try await manager.setMemory(agentID: agentID, text)
                }
            }
            guard try await settingsDocument(document) == text else {
                throw AgentError.persistenceFailure("문서 저장 결과를 확인하지 못했어요.")
            }
            if var saved = savedSettings {
                document.replace(in: &saved, with: text)
                savedSettings = saved
            }
            if var latest = settings, document.content(in: latest) == startingValue {
                document.replace(in: &latest, with: text)
                isReadingSettings = true; settings = latest; isReadingSettings = false
            }
        }
        saveTask = task
        try await task.value
    }

    private func settingsDocument(_ document: AgentUISettingsDocument) async throws -> String {
        switch document {
        case .soul: try await manager.soul(agentID: agentID)
        case .user: try await manager.user(agentID: agentID)
        case .memory: try await manager.memory(agentID: agentID)
        }
    }

    private func readProviderAvailability() async {
        let generation = configurationGeneration
        let catalog = await manager.providerCatalog()
        var values: [String: ModelProviderAvailability] = [:]
        var failures: [String: String] = [:]
        for provider in catalog {
            do {
                values[provider.id] = try await manager.providers.availability(providerID: provider.id)
            } catch {
                failures[provider.id] = error.localizedDescription
            }
        }
        guard generation == configurationGeneration else { return }
        providers = catalog; providerAvailability = values; providerErrors = failures
        availability = activeProviderSelection.flatMap { providerAvailability[$0.providerID] }
    }

    public func refreshCatalog() async throws {
        await readProviderAvailability()
        guard definition != nil else { return }
        let library = try await manager.skillLibrary(agentID: agentID)
        let catalog = try await library.snapshot()
        skills = catalog.skills; configuredSecrets = catalog.configuredSecrets
        tools = try await manager.availableTools(agentID: agentID)
    }

    public func retrySettingsRead() async {
        do { if definition != nil { try await readSettings() }; try await refreshCatalog(); if !hasUnsavedSettings { settingsError = nil } }
        catch { settingsError = error.localizedDescription }
    }

    public func setSkill(_ skill: ManagedSkill, selected: Bool) async {
        guard !isUpdatingTools else { return }; isUpdatingTools = true
        defer { isUpdatingTools = false }
        do {
            let library = try await manager.skillLibrary(agentID: agentID)
            try await library.setSelected(skillName: skill.name, selected: selected)
            try await refreshCatalog()
            guard skills.first(where: { $0.name == skill.name })?.selected == selected else { throw AgentError.persistenceFailure("스킬 선택을 확인하지 못했습니다.") }
        } catch { settingsError = error.localizedDescription }
    }

    public func importSkill(from url: URL) async {
        guard !isUpdatingTools else { return }; isUpdatingTools = true
        defer { isUpdatingTools = false }
        do { let library = try await manager.skillLibrary(agentID: agentID); _ = try await library.importSkill(fromDirectoryURL: url, selected: false); try await refreshCatalog() }
        catch { settingsError = error.localizedDescription }
    }

    var loadedSkillNames: Set<String> {
        Set((snapshot?.messages ?? []).compactMap { message in
            guard message.role == .tool, message.toolName == "load_skill",
                  message.metadata["isError"] == .bool(false) else { return nil }
            return message.metadata["skillName"]?.stringValue
        })
    }

    func skillFiles(named name: String) async throws -> [SkillPackageFile] {
        let library = try await manager.skillLibrary(agentID: agentID)
        return try await library.packageFiles(skillName: name)
    }

    func skillDocument(named name: String, path: String) async throws -> SkillPackageDocument {
        let library = try await manager.skillLibrary(agentID: agentID)
        return try await library.packageDocument(skillName: name, relativePath: path)
    }

    func saveSkillDocument(_ document: SkillPackageDocument, content: String) async throws {
        guard !isUpdatingTools else { throw AgentError.persistenceFailure("다른 Skill 변경이 끝난 뒤 저장해 주세요.") }
        isUpdatingTools = true
        defer { isUpdatingTools = false }
        let library = try await manager.skillLibrary(agentID: agentID)
        _ = try await library.savePackageDocument(document, content: content)
        try await refreshCatalog()
    }

    func removeSkill(named name: String) async -> Bool {
        guard !isBusy, !isUpdatingTools else { return false }
        isUpdatingTools = true
        defer { isUpdatingTools = false }
        do {
            let library = try await manager.skillLibrary(agentID: agentID)
            try await library.removeCustomSkill(named: name)
            try await refreshCatalog()
            guard !skills.contains(where: { $0.name == name }) else { throw AgentError.persistenceFailure("Skill 삭제를 확인하지 못했어요.") }
            return true
        } catch { settingsError = error.localizedDescription; return false }
    }

    public func selectProvider(_ selection: ModelProviderSelection, continueRequest: Bool = false,
                               openURL: @escaping @MainActor @Sendable (URL) async -> Bool) {
        _ = beginProviderSelection(selection, continueRequest: continueRequest, openURL: openURL)
    }

    func useProvider(_ selection: ModelProviderSelection, continueRequest: Bool = false,
                     openURL: @escaping @MainActor @Sendable (URL) async -> Bool) async -> Bool {
        guard let task = beginProviderSelection(selection, continueRequest: continueRequest, openURL: openURL) else { return false }
        await task.value
        let verified = !isConnecting && connectionError == nil && availability == .available && matchesActiveSelection(selection)
        return verified
    }

    private func beginProviderSelection(_ selection: ModelProviderSelection, continueRequest: Bool,
        openURL: @escaping @MainActor @Sendable (URL) async -> Bool) -> Task<Void, Never>? {
        beginConnection(providerID: selection.providerID, continueRequest: continueRequest) {
            if try await self.manager.providers.availability(providerID: selection.providerID) != .available,
               let actions = self.providerActions[selection.providerID] { try await actions.prepare(openURL) }
            return selection
        }
    }

    func downloadAndUse(_ model: AgentUILocalModel, continueRequest: Bool = false) async -> Bool {
        guard availableLocalModels.contains(model), physicalMemoryBytes >= model.minimumMemoryBytes, let modelInstaller else {
            connectionError = "model.memory_error"; return false
        }
        if let installed = installedModel(for: model) {
            do { return await useProvider(try ModelProviderSelection(providerID: installed.providerID, modelID: installed.id),
                                         continueRequest: continueRequest, openURL: { _ in false }) }
            catch { connectionError = error.localizedDescription; return false }
        }
        var selected: ModelProviderSelection?
        guard let task = beginConnection(providerID: model.providerID, continueRequest: continueRequest, preparation: {
            self.modelDownload = .init(modelID: model.id)
            let attempt = self.connectionAttemptID
            let options: [HubModelImportCandidate]
            if let path = model.artifactPath { options = try await modelInstaller.candidates(for: model.address, artifactPath: path) }
            else { options = try await modelInstaller.candidates(for: model.address) }
            let matching = options.filter { $0.providerID == model.providerID && $0.repositoryID == model.repositoryID && $0.revision == model.revision }
            guard matching.count == 1 else { throw HubModelImportError.unsupportedModel }
            let installed = try await modelInstaller.install(matching[0]) { [self] progress in
                Task { @MainActor [self] in
                    guard self.connectionAttemptID == attempt else { return }
                    self.modelDownload?.progress = progress
                }
            }
            selected = try ModelProviderSelection(providerID: installed.providerID, modelID: installed.id)
            await Task { await self.refreshLocalModels() }.value
            return try ModelProviderSelection(providerID: installed.providerID, modelID: installed.id)
        }) else { return false }
        await task.value
        let verified = selected != nil && !isConnecting && connectionError == nil && availability == .available && selected.map(matchesActiveSelection) == true
        return verified
    }

    private func matchesActiveSelection(_ selection: ModelProviderSelection) -> Bool {
        guard let active = activeProviderSelection else { return false }
        return active.providerID == selection.providerID && (selection.modelID == nil || selection.modelID == active.modelID)
    }

    private func transitionConversationIfNeeded(to selection: ModelProviderSelection) async throws {
        guard let snapshot, snapshot.providerID != selection.providerID
            || selection.modelID.map({ $0 != snapshot.modelID }) == true else { return }
        _ = try await manager.transitionProvider(agentID: agentID, sessionID: snapshot.sessionID, to: selection,
            identity: AgentCommandIdentity(operationID: UUID().uuidString, expectedRevision: snapshot.revision))
        guard await refreshSession() else { throw AgentError.persistenceFailure("대화 전환 결과를 확인하지 못했어요.") }
    }

    private func preparedSelection() async throws -> ModelProviderSelection? {
        var required = hostRequiredCapabilities
        if !tools.isEmpty { required.insert(.toolCalls) }
        if let snapshot {
            required.formUnion(ModelRequest(sessionID: snapshot.sessionID, messages: snapshot.messages, tools: []).effectiveRequiredCapabilities)
        }
        for provider in providers where provider.kind == .onDevice && providerAvailability[provider.id] == .available {
            let models = try await manager.modelCatalog(providerID: provider.id)
            if let model = models.first(where: { $0.capabilities.isSuperset(of: required) }) {
                return try ModelProviderSelection(providerID: provider.id, modelID: model.id)
            }
        }
        if let remote = providers.first(where: { $0.id.hasPrefix("lino.") && providerAvailability[$0.id] == .available }) {
            return try ModelProviderSelection(providerID: remote.id)
        }
        if let connected = providers.first(where: { $0.kind == .remote && providerAvailability[$0.id] == .available }) {
            return try ModelProviderSelection(providerID: connected.id)
        }
        return nil
    }

    private func admitPreparedRouteIfNeeded() async throws {
        guard definition?.allowsAutomaticProviderSelection == true, availability != .available,
              !needsOutcomeCheck, snapshot == nil || snapshot?.status == .completed,
              let selection = try await preparedSelection() else { return }
        try await transitionConversationIfNeeded(to: selection)
        definition = try await manager.selectProvider(agentID: agentID, selection, allowsAutomaticProviderSelection: true)
        availability = providerAvailability[selection.providerID]
    }

    private func beginConnection(providerID: String, continueRequest: Bool,
        preparation: @escaping @MainActor () async throws -> ModelProviderSelection) -> Task<Void, Never>? {
        guard !isBusy, !isConnecting, !isOpening, !isUpdatingTools, !needsOutcomeCheck else { return nil }
        configurationGeneration += 1
        isConnecting = true; connectionProviderID = providerID; connectionAttemptID = UUID()
        connectionError = nil
        let target = context
        connectionTask = Task {
            var shouldContinue = false
            defer {
                isConnecting = false; connectionProviderID = nil; connectionAttemptID = nil; connectionTask = nil; modelDownload = nil
                if shouldContinue { submit() }
            }
            var writeAttempted = false
            do {
                let selection = try await preparation()
                guard selection.providerID == providerID else { throw AgentError.unavailableProvider("Invalid model provider") }
                let ready = try await manager.providers.availability(providerID: selection.providerID)
                guard ready == .available else { throw AgentError.unavailableProvider("AI 준비를 확인하지 못했습니다.") }
                try Task.checkCancellation()
                writeAttempted = true
                if definition == nil { try await createAgent(selection); try await readSettings() }
                else {
                    try await transitionConversationIfNeeded(to: selection)
                    definition = try await manager.selectProvider(agentID: agentID, selection,
                        allowsAutomaticProviderSelection: continueRequest && definition?.allowsAutomaticProviderSelection == true)
                }
                let actual = try await manager.definition(agentID: agentID)
                guard actual.provider == selection else { throw AgentError.persistenceFailure("처리 위치 저장 결과를 확인하지 못했습니다.") }
                definition = actual
                try await refreshCatalog()
                if !hasUnsavedSettings { settingsError = nil }
                // Existing committed history stays in the same durable session.
                if continueRequest, context != target { errorMessage = "작업 대상이 바뀌었어요. 요청은 그대로 남겨 뒀어요." }
                shouldContinue = continueRequest && context == target
            } catch {
                if writeAttempted { availability = nil }
                connectionError = error.localizedDescription
                if modelDownload != nil { await Task { await self.refreshLocalModels() }.value }
            }
        }
        return connectionTask
    }

    public func cancelPreparation(providerID: String, attemptID: UUID? = nil) async {
        guard connectionProviderID == providerID, !isDisconnecting,
              attemptID == nil || connectionAttemptID == attemptID else { return }
        let task = connectionTask
        task?.cancel()
        do { try await providerActions[providerID]?.cancelPreparation() }
        catch { connectionError = error.localizedDescription }
        await task?.value
    }

    public func disconnect(providerID: String) async {
        guard !isBusy, !isConnecting, !isOpening, !needsOutcomeCheck, let disconnect = providerActions[providerID]?.disconnect else { return }
        configurationGeneration += 1
        isConnecting = true; isDisconnecting = true; connectionProviderID = providerID; connectionAttemptID = UUID()
        connectionError = nil
        defer { isConnecting = false; isDisconnecting = false; connectionProviderID = nil; connectionAttemptID = nil }
        do { try await disconnect(); try await refreshCatalog() }
        catch { availability = nil; connectionError = error.localizedDescription }
    }

    public func saveSecret(_ value: String, for skill: ManagedSkill) async -> Bool {
        guard !isBusy else { return false }
        do {
            let library = try await manager.skillLibrary(agentID: agentID)
            try await library.saveSecret(value, for: skill.name)
            guard try await library.readSecret(for: skill.name) == value else { throw AgentError.persistenceFailure("연결 정보 저장을 확인하지 못했습니다.") }
            configuredSecrets.insert(skill.name); return true
        } catch { settingsError = error.localizedDescription; return false }
    }

    public func deleteSecret(for skill: ManagedSkill) async {
        guard !isBusy else { return }
        do {
            let library = try await manager.skillLibrary(agentID: agentID)
            try await library.deleteSecret(for: skill.name)
            guard try await library.readSecret(for: skill.name) == nil else { throw AgentError.persistenceFailure("연결 정보 삭제를 확인하지 못했습니다.") }
            configuredSecrets.remove(skill.name)
        } catch { settingsError = error.localizedDescription }
    }
    public func reportSettingsError(_ error: any Error) { settingsError = error.localizedDescription }
}
