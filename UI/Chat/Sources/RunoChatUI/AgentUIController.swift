import Foundation
import Observation
import Runo
import RunoDomain
import RunoManager
import RunoSkills
import LanguageModelCore
import LanguageModelRuntime
import ModelHub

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
    private let catalog = AgentUIModelCatalog()
    private var selectionNeedsReadback = false
    public var providers: [ModelProviderDescriptor] { catalog.providers }
    public var providerAvailability: [String: ModelProviderAvailability] { catalog.states }
    public var providerErrors: [String: String] { catalog.errors }
    public var availability: ModelProviderAvailability? {
        guard !selectionNeedsReadback, let selection = activeProviderSelection else { return nil }
        return catalog.availability(for: selection, presets: localModels)
    }
    public private(set) var skills: [ManagedSkill] = []
    public private(set) var tools: [ToolDefinition] = []
    public private(set) var configuredSecrets: Set<String> = []
    public private(set) var errorMessage: String?
    private var panelError: String?
    public private(set) var settingsError: String? {
        get { profile.saveError ?? panelError }
        set { panelError = newValue }
    }
    public private(set) var connectionError: String?
    public private(set) var isBusy = false
    public private(set) var isStopping = false
    public private(set) var isOpening = false
    public private(set) var isConnecting = false
    public private(set) var connectionProviderID: String?
    public private(set) var connectionAttemptID: UUID?
    public private(set) var isDisconnecting = false
    public private(set) var isUpdatingTools = false
    public var localModelCatalog: [String: [ModelDescriptor]] { catalog.localModels }
    public var localModelError: String? { catalog.localError }
    private(set) var modelDownload: AgentUIModelDownload?
    private let profile: AgentUISettingsDraft
    public var settings: AgentUISettings? {
        get { profile.value }
        set { profile.edit(newValue) }
    }

    public var providerPresentation: [String: AgentUIProviderPresentation] = [:]
    @ObservationIgnored public let providerActions: [String: AgentUIProviderActions]
    @ObservationIgnored public let localModels: [AgentUILocalModel]
    @ObservationIgnored public let physicalMemoryBytes: UInt64
    @ObservationIgnored private let modelInstaller: HubModelInstaller?
    @ObservationIgnored private let residentReleases: [String: @Sendable () async throws -> Void]
    @ObservationIgnored private var preparingResidents = false
    @ObservationIgnored private var executionProviderID: String?
    private var releaseTask: Task<Void, Never>?
    public private(set) var releaseError: String?
    public var isReleasingLocalModels: Bool { releaseTask != nil }
    private var admitsModelWork: Bool { releaseTask == nil && releaseError == nil }
    @ObservationIgnored public let reconcileEffect: (@MainActor @Sendable (AgentToolEffectRecoveryItem) async throws -> AgentToolEffectResolution)?
    @ObservationIgnored private let knowledgeOwnership: AgentKnowledgeOwnership?
    @ObservationIgnored private let initialProvider: ModelProviderSelection?
    @ObservationIgnored private let initialResponse: AgentResponseConfiguration
    @ObservationIgnored private let agentName: String
    @ObservationIgnored private var readGeneration = 0
    @ObservationIgnored private var failedRequestDraft: String?
    @ObservationIgnored private let automaticAdmissionEnabled: Bool
    @ObservationIgnored private var hostRequiredCapabilities = ModelCapabilities.textOnly
    @ObservationIgnored private var sessionID: String?
    @ObservationIgnored private var executionTask: Task<Void, Never>?
    @ObservationIgnored private var connectionTask: Task<Void, Never>?
    @ObservationIgnored private var historyOffset = 0
    @ObservationIgnored private var historyGeneration = 0
    @ObservationIgnored private var configurationGeneration = 0
    @ObservationIgnored private var toolCatalogGeneration = 0

    public init(
        manager: AgentManager,
        agentID: String,
        context: AgentUIContext? = nil,
        initialProvider: ModelProviderSelection? = nil,
        knowledgeOwnership: AgentKnowledgeOwnership? = nil,
        initialResponse: AgentResponseConfiguration = .standard,
        agentName: String = "Runo",
        providerActions: [String: AgentUIProviderActions] = [:],
        localModels: [AgentUILocalModel] = [],
        modelInstaller: HubModelInstaller? = nil,
        residentReleases: [String: @Sendable () async throws -> Void] = [:],
        allowsAutomaticProviderSelection: Bool = false,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        reconcileEffect: (@MainActor @Sendable (AgentToolEffectRecoveryItem) async throws -> AgentToolEffectResolution)? = nil
    ) {
        self.manager = manager
        self.profile = AgentUISettingsDraft(manager: manager, agentID: agentID)
        self.agentID = agentID
        self.context = context
        self.initialProvider = initialProvider
        self.initialResponse = initialResponse
        self.knowledgeOwnership = knowledgeOwnership ?? (manager.requiresPrivateKnowledge ? .externalKnowledgeBase : nil)
        self.agentName = agentName
        self.providerActions = providerActions
        self.localModels = localModels; self.modelInstaller = modelInstaller; self.physicalMemoryBytes = physicalMemoryBytes
        self.residentReleases = residentReleases
        self.automaticAdmissionEnabled = allowsAutomaticProviderSelection
        self.reconcileEffect = reconcileEffect
        if manager.requiresPrivateKnowledge { hostRequiredCapabilities.insert(.toolCalls) }
    }

    public convenience init(
        dataStore: AgentDataStore,
        providers: ModelProviderRegistry,
        initialProvider: ModelProviderSelection? = nil,
        knowledgeOwnership: AgentKnowledgeOwnership? = nil,
        initialResponse: AgentResponseConfiguration = .standard,
        agentID: String = "primary",
        context: AgentUIContext? = nil,
        tools: [any ToolExecutor] = [],
        capabilities: [any AgentCapability] = [],
        toolPacks: [any ToolPack] = [],
        providerActions: [String: AgentUIProviderActions] = [:],
        localModels: [AgentUILocalModel] = [],
        modelInstaller: HubModelInstaller? = nil,
        residentReleases: [String: @Sendable () async throws -> Void] = [:],
        allowsAutomaticProviderSelection: Bool = false,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        reconcileEffect: (@MainActor @Sendable (AgentToolEffectRecoveryItem) async throws -> AgentToolEffectResolution)? = nil
    ) {
        self.init(manager: AgentManager(dataStore: dataStore, providers: providers, capabilities: capabilities,
                                       toolPacks: toolPacks, tools: tools, approval: .deferToHost),
                  agentID: agentID, context: context, initialProvider: initialProvider, knowledgeOwnership: knowledgeOwnership,
                  initialResponse: initialResponse,
                  providerActions: providerActions, localModels: localModels, modelInstaller: modelInstaller,
                  residentReleases: residentReleases, allowsAutomaticProviderSelection: allowsAutomaticProviderSelection,
                  physicalMemoryBytes: physicalMemoryBytes, reconcileEffect: reconcileEffect)
        if !tools.isEmpty || !toolPacks.isEmpty || !capabilities.isEmpty { hostRequiredCapabilities.insert(.toolCalls) }
    }

    public var output: String? { snapshot.flatMap { AgentRun(snapshot: $0).output } }
    public var hasUnsavedSettings: Bool { profile.hasChanges }
    public var activeProviderSelection: ModelProviderSelection? {
        if let snapshot {
            guard let providerID = snapshot.providerID, let modelID = snapshot.modelID else { return nil }
            return try? ModelProviderSelection(providerID: providerID, modelID: modelID)
        }
        return definition?.provider
    }
    public var currentProvider: ModelProviderDescriptor? { providers.first { $0.id == activeProviderSelection?.providerID } }
    public var availableLocalModels: [AgentUILocalModel] {
        guard modelInstaller != nil else { return [] }
        return localModels.filter { model in
            (!manager.requiresPrivateKnowledge || model.supportsTools) &&
                providers.contains { $0.id == model.providerID && $0.kind == .onDevice }
        }
    }
    public var recommendedLocalModel: AgentUILocalModel? {
        let needsTools = hostRequiredCapabilities.contains(.toolCalls) || !tools.isEmpty
        return availableLocalModels.first {
            physicalMemoryBytes >= $0.minimumMemoryBytes && (!needsTools || $0.supportsTools)
        }
    }
    var suggestedLocalModel: AgentUILocalModel? {
        if let active = modelDownload { return availableLocalModels.first { $0.id == active.modelID } }
        if currentProvider?.kind == .remote { return nil }
        if let suggestedPreparation, providerActions[suggestedPreparation.id]?.disclosureRecipient != nil { return nil }
        return availability == .available ? nil : recommendedLocalModel
    }
    func installedModel(for model: AgentUILocalModel) -> ModelDescriptor? {
        catalog.installedModel(for: model, selected: activeProviderSelection)
    }

    public func refreshLocalModels() async {
        await catalog.readLocalModels(using: manager)
    }

    public var suggestedPreparation: ModelProviderDescriptor? {
        if let currentProvider, providerActions[currentProvider.id] != nil { return currentProvider }
        if let free = providers.first(where: { providerActions[$0.id]?.disclosureRecipient != nil && providerAvailability[$0.id] == .authenticationRequired }) { return free }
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
        admitsModelWork && !isBusy && !isOpening && !isConnecting && !isUpdatingTools && definition != nil && availability == .available
            && sessionID == snapshot?.sessionID && activeProviderSelection != nil && !needsOutcomeCheck
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (snapshot == nil || snapshot?.status == .completed)
    }
    public var canApprove: Bool {
        admitsModelWork && !isBusy && !isOpening && !isConnecting && !isContextStale && approval != nil && !needsOutcomeCheck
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
            await catalog.readProviders(using: manager)
            if !localModels.isEmpty { await refreshLocalModels() }
            try Task.checkCancellation()
            do { definition = try await readDefinition() }
            catch ManagedAgentError.notFound {
                let selected: ModelProviderSelection?
                if automaticAdmissionEnabled { selected = try await preparedSelection() ?? initialProvider }
                else {
                    let readyLocal = providers.first { $0.kind == .onDevice && providerAvailability[$0.id] == .available }
                    selected = try initialProvider ?? readyLocal.map { try ModelProviderSelection(providerID: $0.id) }
                }
                if let selection = selected {
                    try await createAgent(selection, allowsAutomaticProviderSelection: automaticAdmissionEnabled)
                } else { return }
            }
            // A missing live skill or a damaged settings document must not hide receipts.
            let openingContext = context
            try await readHistory(reset: true)
            guard context == openingContext else { return }
            if let id = sessionID ?? recentSessions.first?.sessionID {
                if await refreshSession(selecting: id) { selectionNeedsReadback = false }
            } else {
                selectionNeedsReadback = false
            }
            do {
                try await readSettings()
                try await readToolCatalog()
                if !hasUnsavedSettings { settingsError = nil }
            } catch { settingsError = error.localizedDescription }
        } catch { errorMessage = error.localizedDescription }
    }

    private func readDefinition() async throws -> AgentDefinition {
        let stored = try await manager.definition(agentID: agentID)
        if let knowledgeOwnership, stored.knowledgeOwnership != knowledgeOwnership {
            throw AgentError.invariantViolation("The stored agent uses a different knowledge owner.")
        }
        return stored
    }

    private func createAgent(_ selection: ModelProviderSelection, allowsAutomaticProviderSelection: Bool = false) async throws {
        do {
            definition = try await manager.createAgent(id: agentID, name: agentName, provider: selection,
                                                       user: AgentUIAnswerLength.concise.directive,
                                                       knowledgeOwnership: knowledgeOwnership ?? .localCuratedMemory,
                                                       response: initialResponse,
                                                       allowsAutomaticProviderSelection: allowsAutomaticProviderSelection)
        } catch ManagedAgentError.alreadyExists { definition = try await readDefinition() }
    }

    public func refresh() async {
        guard !isBusy, !isOpening, !isConnecting else { return }
        configurationGeneration += 1
        let generation = configurationGeneration
        if sessionID != nil {
            guard await refreshSession() else { return }
        }
        do {
            if definition != nil {
                let current = try await readDefinition()
                guard generation == configurationGeneration else { return }
                definition = current
                selectionNeedsReadback = false
                try await readHistory(reset: true)
                try await readSettings()
            }
            guard generation == configurationGeneration else { return }
            try await refreshCatalog()
            if generation == configurationGeneration, !localModels.isEmpty { await refreshLocalModels() }
        } catch { settingsError = error.localizedDescription }
    }

    public func openSession(_ id: String) async {
        _ = await selectConversation(id)
    }

    func selectConversation(_ id: String) async -> Bool {
        guard !isBusy, !isOpening, !isConnecting else { return false }
        isOpening = true
        defer { isOpening = false }
        errorMessage = nil
        return await refreshSession(selecting: id)
    }

    public func newTask() {
        guard !isBusy, !isOpening, !isConnecting, !needsOutcomeCheck else { return }
        clearConversation()
    }

    private func clearConversation() {
        readGeneration += 1
        sessionID = nil
        snapshot = nil
        approval = nil
        recovery = nil
        pendingPrompt = nil
        failedRequestDraft = nil
        errorMessage = nil
    }

    public func submit() {
        guard canSubmit else { return }
        // A completed result belongs to its original input. A changed source starts
        // a new run explicitly labelled by the composer, without an extra screen.
        if isContextStale {
            let displayed = activeProviderSelection
            newTask()
            guard let displayed, let next = activeProviderSelection,
                  next.providerID == displayed.providerID,
                  next.modelID == nil || next.modelID == displayed.modelID else {
                errorMessage = "model.changed_destination"
                return
            }
            guard canSubmit else { return }
        }
        guard let destination = activeProviderSelection else { return }
        let request = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = snapshot, target = context, id = existing?.sessionID ?? UUID().uuidString
        sessionID = id
        pendingPrompt = request
        draft = ""
        perform(providerID: destination.providerID) {
            do {
                try await self.flushSettings()
                try await self.prepareResidents(for: destination.providerID)
                try Task.checkCancellation()
                guard self.context == target else {
                    throw AgentError.invariantViolation("작업 대상이 바뀌었어요. 요청은 그대로 남겨 뒀어요.")
                }
                if let existing {
                    _ = try await self.manager.send(agentID: self.agentID, input: request, to: id,
                                                    expectedRevision: existing.revision)
                } else {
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
                    _ = try await self.manager.run(agentID: self.agentID, input: input,
                                                   expectedProvider: destination, sessionID: id,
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
        guard !isBusy, !isOpening, !isConnecting, let approval, let id = sessionID, !approved || canApprove else { return }
        let target = context
        perform(providerID: approved ? activeProviderSelection?.providerID : nil) {
            if approved {
                try await self.prepareResidents(for: self.activeProviderSelection?.providerID)
                guard self.context == target, !self.isContextStale, self.approval == approval else {
                    throw AgentError.invariantViolation("작업 대상이 바뀌었어요. 요청은 그대로 남겨 뒀어요.")
                }
            }
            _ = try await self.manager.resolveApproval(agentID: self.agentID, sessionID: id, requestID: approval.id,
                decision: approved ? .approved(reason: nil) : .denied(reason: "사용자가 변경을 거절했습니다."),
                continueRunning: approved)
        }
    }

    public var rejectedRequestRetryProvider: ModelProviderDescriptor? {
        guard admitsModelWork, !isOpening, !isConnecting, snapshot?.failure?.isKnownRateLimitRejection == true, !needsOutcomeCheck, !isContextStale, !isBusy else { return nil }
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
        perform(providerID: provider.id) {
            let target = try ModelProviderSelection(providerID: provider.id,
                modelID: provider.id == snapshot.providerID ? snapshot.modelID : nil)
            try await self.prepareResidents(for: target.providerID)
            try await self.transitionConversationIfNeeded(to: target)
            guard let current = self.snapshot else { throw AgentError.sessionNotFound(snapshot.sessionID) }
            _ = try await self.manager.retry(agentID: self.agentID, sessionID: current.sessionID,
                identity: AgentCommandIdentity(operationID: UUID().uuidString, expectedRevision: current.revision))
            if self.draft == consumedDraft { self.draft = "" }
            self.failedRequestDraft = nil
        }
    }

    // Only host-owned residents are registered here. A borrowed runtime has no release hook.
    private func prepareResidents(for target: String?) async throws {
        try Task.checkCancellation()
        guard admitsModelWork else { throw AgentError.unavailableProvider(releaseError ?? "중단 확인 중") }
        if let target, residentReleases[target] != nil {
            let state = ProcessInfo.processInfo.thermalState
            guard state != .serious && state != .critical else {
                throw AgentError.unavailableProvider("model.thermal_limit")
            }
        }
        preparingResidents = true
        defer { preparingResidents = false }
        for (id, release) in residentReleases where id != target {
            do { try await release() }
            catch { releaseError = error.localizedDescription; throw error }
            try Task.checkCancellation()
            guard admitsModelWork else { throw CancellationError() }
        }
    }

    /// Stop local generation, join the operation and then ask each owner to unload.
    /// Concurrent pressure notifications share the same task. The host can retry a failed release.
    public func releaseLocalModels() async {
        guard !residentReleases.isEmpty else { return }
        if let releaseTask { await releaseTask.value; return }
        let run = executionTask
        let connection = connectionTask
        let localRun = executionProviderID.map { residentReleases[$0] != nil } ?? false
        let localConnection = connectionProviderID.map { residentReleases[$0] != nil } ?? false
        let joiningHandoff = preparingResidents
        if localRun { stop() }
        if localConnection { connection?.cancel() }
        let task = Task { @MainActor in
            if localRun || joiningHandoff { await run?.value }
            if localConnection || joiningHandoff { await connection?.value }
            var failures: [String] = []
            for (id, release) in residentReleases {
                do { try await release() }
                catch { failures.append("\(id): \(error.localizedDescription)") }
            }
            releaseError = failures.isEmpty ? nil : failures.joined(separator: "\n")
            releaseTask = nil
        }
        releaseTask = task
        await task.value
    }

    public func stop() { guard isBusy else { return }; isStopping = true; executionTask?.cancel() }

    public func resumeInterruptedTask() {
        guard !isBusy, !isOpening, !isConnecting, !needsOutcomeCheck,
              snapshot?.status == .running, let id = sessionID else { return }
        perform(providerID: activeProviderSelection?.providerID) {
            try await self.prepareResidents(for: self.activeProviderSelection?.providerID)
            _ = try await self.manager.resume(agentID: self.agentID, sessionID: id)
        }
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

    private func perform(providerID: String? = nil, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !isBusy, !isOpening, !isConnecting else { return }
        isBusy = true; errorMessage = nil; readGeneration += 1
        executionProviderID = providerID
        executionTask = Task {
            do { try await operation() }
            catch { errorMessage = error is CancellationError ? "중단을 요청했어요. 저장된 상태를 확인해 주세요." : error.localizedDescription }
            // Read after joining cancellation on a fresh, non-cancelled task.
            _ = await Task { await self.refreshSession() }.value
            pendingPrompt = nil
            do { try await Task { try await self.readHistory(reset: true) }.value }
            catch { errorMessage = error.localizedDescription }
            isBusy = false; isStopping = false; executionTask = nil; executionProviderID = nil
        }
    }

    @discardableResult private func refreshSession(selecting candidate: String? = nil) async -> Bool {
        let original = sessionID
        guard let id = candidate ?? original else { return false }
        readGeneration += 1
        let generation = readGeneration
        do {
            let inspection = try await manager.inspectRecovery(agentID: agentID, sessionID: id)
            guard generation == readGeneration, sessionID == original else { return false }
            let value = inspection.snapshot
            guard value.sessionID == id else { throw AgentError.invariantViolation("Unexpected conversation identity.") }
            if id != original { failedRequestDraft = nil }
            sessionID = id
            snapshot = value
            approval = value.waitState?.kind == .approval ? value.waitState?.approvalRequest : nil
            recovery = inspection
            return true
        } catch AgentError.sessionNotFound {
            if generation == readGeneration {
                if candidate == nil && snapshot == nil { sessionID = nil }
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
        let current = try await readDefinition()
        try await profile.read(ownership: current.knowledgeOwnership)
    }

    public func retrySettingsSave() { profile.scheduleSave() }
    public func flushSettings() async throws { try await profile.flush() }

    public func discardSettingsDraft() async {
        do {
            let current = try await readDefinition()
            try await profile.read(ownership: current.knowledgeOwnership, discardingDraft: true)
            if !profile.hasChanges { settingsError = nil }
        } catch { settingsError = error.localizedDescription }
    }

    func saveSettingsDocument(_ document: AgentUISettingsDocument, original: String, text: String) async throws {
        try await profile.saveDocument(document, original: original, text: text)
    }

    public func refreshCatalog() async throws {
        await catalog.readProviders(using: manager)
        try await readToolCatalog()
    }

    private func readToolCatalog() async throws {
        guard definition != nil else { return }
        toolCatalogGeneration += 1
        let reading = toolCatalogGeneration
        let library = try await manager.skillLibrary(agentID: agentID)
        let selection = try await library.snapshot()
        let definitions = try await manager.availableTools(agentID: agentID)
        try Task.checkCancellation()
        guard reading == toolCatalogGeneration else { return }
        skills = selection.skills
        configuredSecrets = selection.configuredSecrets
        tools = definitions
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
            try await readToolCatalog()
            guard skills.first(where: { $0.name == skill.name })?.selected == selected else { throw AgentError.persistenceFailure("스킬 선택을 확인하지 못했습니다.") }
        } catch { settingsError = error.localizedDescription }
    }

    public func importSkill(from url: URL) async {
        guard !isUpdatingTools else { return }; isUpdatingTools = true
        defer { isUpdatingTools = false }
        do { let library = try await manager.skillLibrary(agentID: agentID); _ = try await library.importSkill(fromDirectoryURL: url, selected: false); try await readToolCatalog() }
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
        try await readToolCatalog()
    }

    func removeSkill(named name: String) async -> Bool {
        guard !isBusy, !isUpdatingTools else { return false }
        isUpdatingTools = true
        defer { isUpdatingTools = false }
        do {
            let library = try await manager.skillLibrary(agentID: agentID)
            try await library.removeCustomSkill(named: name)
            try await readToolCatalog()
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
            if try await self.manager.providerAvailability(providerID: selection.providerID) != .available,
               let actions = self.providerActions[selection.providerID] { try await actions.prepare(openURL) }
            return selection
        }
    }

    func downloadAndUse(_ model: AgentUILocalModel, continueRequest: Bool = false) async -> Bool {
        guard !model.requiresPinnedIdentity || model.pinnedModelID != nil else {
            connectionError = HubModelImportError.invalidCandidate.localizedDescription
            return false
        }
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
            let options = try await modelInstaller.candidates(for: model.address, providerID: model.providerID,
                                                              artifactPath: model.artifactPath)
            let matching = options.filter { $0.providerID == model.providerID && $0.repositoryID == model.repositoryID && $0.revision == model.revision }
            guard matching.count == 1 else { throw HubModelImportError.unsupportedModel }
            let installed = try await modelInstaller.install(matching[0]) { [self] progress in
                Task { @MainActor [self] in
                    guard self.connectionAttemptID == attempt else { return }
                    self.modelDownload?.progress = progress
                }
            }
            guard installed.providerID == model.providerID,
                  model.pinnedModelID.map({ $0 == installed.id }) ?? !model.requiresPinnedIdentity else {
                throw HubModelImportError.invalidCandidate
            }
            let selection = try ModelProviderSelection(providerID: installed.providerID, modelID: installed.id)
            selected = selection
            await Task { await self.refreshLocalModels() }.value
            return selection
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
            let models: [ModelDescriptor]
            if localModels.isEmpty { models = try await manager.modelCatalog(providerID: provider.id) }
            else if let local = localModelCatalog[provider.id] { models = local }
            else { continue }
            if let model = models.first(where: { $0.capabilities.isSuperset(of: required) }) {
                return try ModelProviderSelection(providerID: provider.id, modelID: model.id)
            }
        }
        guard localModelError == nil,
              !providers.contains(where: { $0.kind == .onDevice && providerErrors[$0.id] != nil }) else { return nil }
        if let remote = providers.first(where: { providerActions[$0.id]?.disclosureRecipient != nil && providerAvailability[$0.id] == .available }) {
            return try ModelProviderSelection(providerID: remote.id)
        }
        if let connected = providers.first(where: { $0.kind == .remote && providerAvailability[$0.id] == .available }) {
            return try ModelProviderSelection(providerID: connected.id)
        }
        return nil
    }

    private func beginConnection(providerID: String, continueRequest: Bool,
        preparation: @escaping @MainActor () async throws -> ModelProviderSelection) -> Task<Void, Never>? {
        guard admitsModelWork, !isBusy, !isConnecting, !isOpening, !isUpdatingTools, !needsOutcomeCheck else { return nil }
        configurationGeneration += 1
        catalog.invalidateReads()
        isConnecting = true; connectionProviderID = providerID; connectionAttemptID = UUID()
        connectionError = nil
        let target = context
        let requestedDraft = draft
        let requestedSession = sessionID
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
                let ready = try await manager.providerAvailability(providerID: selection.providerID)
                guard ready == .available else { throw AgentError.unavailableProvider("AI 준비를 확인하지 못했습니다.") }
                if let modelID = selection.modelID, localModels.contains(where: { $0.providerID == providerID }),
                   localModelCatalog[providerID]?.contains(where: { $0.id == modelID }) != true {
                    await refreshLocalModels()
                    try Task.checkCancellation()
                    guard localModelCatalog[providerID]?.contains(where: { $0.id == modelID }) == true else {
                        throw AgentError.unavailableProvider(localModelError ?? "model.missing_selection")
                    }
                }
                try await prepareResidents(for: selection.providerID)
                try Task.checkCancellation()
                writeAttempted = true
                let creating = definition == nil
                if creating { try await createAgent(selection) }
                else {
                    try await transitionConversationIfNeeded(to: selection)
                    definition = try await manager.selectProvider(agentID: agentID, selection)
                }
                let actual = try await readDefinition()
                guard actual.provider == selection else { throw AgentError.persistenceFailure("처리 위치 저장 결과를 확인하지 못했습니다.") }
                definition = actual
                await catalog.readProviders(using: manager)
                if creating {
                    try await readSettings()
                    try await readToolCatalog()
                }
                try Task.checkCancellation()
                selectionNeedsReadback = false
                // Existing committed history stays in the same durable session.
                if continueRequest, context != target { errorMessage = "작업 대상이 바뀌었어요. 요청은 그대로 남겨 뒀어요." }
                shouldContinue = continueRequest && context == target && requestedSession == sessionID
                    && requestedDraft == draft && matchesActiveSelection(selection) && !Task.isCancelled
            } catch {
                if writeAttempted { selectionNeedsReadback = true }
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
        catalog.invalidate(providerID: providerID)
        do { try await disconnect(); await catalog.readProviders(using: manager) }
        catch { catalog.invalidate(providerID: providerID); connectionError = error.localizedDescription }
    }

    public func saveSecret(_ value: String, for skill: ManagedSkill) async -> Bool {
        guard !isBusy else { return false }
        do {
            let library = try await manager.skillLibrary(agentID: agentID)
            try await library.saveSecret(value, for: skill.name)
            guard try await library.readSecret(for: skill.name) == value else { throw AgentError.persistenceFailure("연결 정보 저장을 확인하지 못했습니다.") }
            toolCatalogGeneration += 1
            configuredSecrets.insert(skill.name); return true
        } catch { settingsError = error.localizedDescription; return false }
    }

    public func deleteSecret(for skill: ManagedSkill) async {
        guard !isBusy else { return }
        do {
            let library = try await manager.skillLibrary(agentID: agentID)
            try await library.deleteSecret(for: skill.name)
            guard try await library.readSecret(for: skill.name) == nil else { throw AgentError.persistenceFailure("연결 정보 삭제를 확인하지 못했습니다.") }
            toolCatalogGeneration += 1
            configuredSecrets.remove(skill.name)
        } catch { settingsError = error.localizedDescription }
    }
    public func reportSettingsError(_ error: any Error) { settingsError = error.localizedDescription }
}
