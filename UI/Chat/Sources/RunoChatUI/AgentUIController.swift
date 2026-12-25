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
    public var context: AgentUIContext? {
        didSet {
            guard context != oldValue else { return }
            contextGeneration &+= 1
            firstTextSkill = nil
            if isPreparingReviewedResume || isRestoringInterruptedModelWait { executionTask?.cancel() }
            if interruptedModelWait != nil, let sessionID {
                conversationReadback = .session(sessionID)
            }
            if definition != nil, snapshot == nil {
                if case .session(_, let stagedGeneration?) = conversationReadback, stagedGeneration != contextGeneration {
                    // A candidate from a prior scope was never presented as a loaded conversation.
                    // Invalidate its in-flight result, without unbinding a request we already sent.
                    readGeneration += 1
                    sessionID = nil
                }
                if sessionID == nil {
                    conversationReadback = .history(contextGeneration: contextGeneration, offset: 0)
                }
            }
        }
    }
    @ObservationIgnored private var contextGeneration: UInt64 = 0
    @ObservationIgnored private var isPreparingReviewedResume = false
    private struct FirstTextSkill {
        let name: String
        let destination: ModelProviderSelection
    }
    private var firstTextSkill: FirstTextSkill?
    var firstTextSkillName: String? { firstTextSkill?.name }
    public var draft = ""
    public private(set) var pendingPrompt: String?
    public private(set) var definition: AgentDefinition?
    public private(set) var snapshot: SessionSnapshot?
    public private(set) var approval: ApprovalRequest?
    public private(set) var recovery: AgentRecoveryInspection?
    /// A display identity only. The saved model request stays in Runo's owner.
    struct InterruptedModelWait: Equatable {
        let sessionID: String
        let invocationID: String
        let revision: Int64
        let contextGeneration: UInt64
    }
    private(set) var interruptedModelWait: InterruptedModelWait?
    private(set) var isRestoringInterruptedModelWait = false
    private var interruptedMutationRecorded = false
    enum ConversationReadback: Equatable {
        case history(contextGeneration: UInt64, offset: Int?)
        case session(String, restoredIn: UInt64? = nil)

        var sessionID: String? {
            if case .session(let id, _) = self { return id }
            return nil
        }
    }
    private(set) var conversationReadback: ConversationReadback?
    var showsInterruptedMutationNotice: Bool {
        interruptedMutationRecorded && conversationReadback == nil && !isBusy && !isOpening && !isContextStale
    }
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
    private(set) var authenticationAttemptID: UUID?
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
    private struct HandoffReleaseClaim {
        let id: UUID
        let providerID: String
        let task: Task<Void, any Error>
    }
    @ObservationIgnored private var handoffRelease: HandoffReleaseClaim?
    @ObservationIgnored private var executionProviderID: String?
    private var releaseTask: Task<Void, Never>?
    private var residentReleaseFailures: [String: String] = [:]
    public var releaseError: String? {
        guard !residentReleaseFailures.isEmpty else { return nil }
        return residentReleaseFailures.sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)" }.joined(separator: "\n")
    }
    public var isReleasingLocalModels: Bool { releaseTask != nil }
    private var admitsModelWork: Bool { releaseTask == nil && residentReleaseFailures.isEmpty }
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
        self.knowledgeOwnership = knowledgeOwnership ?? (manager.requiresPrivateKnowledge ? manager.defaultKnowledgeOwnership : nil)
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
        skillScriptRunner: (any SkillScriptRunner)? = nil,
        skillIntentRouter: SkillIntentRouterService? = nil,
        providerActions: [String: AgentUIProviderActions] = [:],
        localModels: [AgentUILocalModel] = [],
        modelInstaller: HubModelInstaller? = nil,
        residentReleases: [String: @Sendable () async throws -> Void] = [:],
        allowsAutomaticProviderSelection: Bool = false,
        physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
        reconcileEffect: (@MainActor @Sendable (AgentToolEffectRecoveryItem) async throws -> AgentToolEffectResolution)? = nil
    ) {
        self.init(manager: AgentManager(dataStore: dataStore, providers: providers, capabilities: capabilities,
                                       toolPacks: toolPacks, tools: tools, skillScriptRunner: skillScriptRunner,
                                       skillIntentService: skillIntentRouter, approval: .deferToHost,
                                       configuration: AgentConfiguration(maxMessageBinaryBytes: ComposerItem.maxBytes)),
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
    /// The model that owns the active conversation. UI must read this instead of
    /// re-deriving a selection from the agent definition.
    public var activeModelID: String? { activeProviderSelection?.modelID }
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
        conversationReadback != nil || recovery?.requiresHostReconciliation == true
            || interruptedModelWait != nil || snapshot?.waitState?.kind == .modelInvocation
    }
    public var isConversationReadOnly: Bool { recovery?.readOnlyReason != nil }
    public var canSubmit: Bool {
        !isConversationReadOnly && admitsModelWork && !isBusy && !isOpening && !isConnecting && !isUpdatingTools && definition != nil && availability == .available
            && sessionID == snapshot?.sessionID && activeProviderSelection != nil && !needsOutcomeCheck
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (snapshot == nil || snapshot?.status == .completed)
    }
    var canChooseFirstTextSkill: Bool {
        snapshot == nil && sessionID == nil && context == nil && definition != nil
            && !isConversationReadOnly && admitsModelWork && !needsOutcomeCheck
            && !isBusy && !isOpening && !isConnecting && !isUpdatingTools && availability == .available
    }

    var firstTextSkillOptions: [String] {
        guard tools.contains(where: { $0.name == "load_skill" }) else { return [] }
        return skills.filter { $0.selected && $0.source.kind != .remote }.map(\.name).sorted()
    }

    func chooseFirstTextSkill(_ name: String?) {
        guard canChooseFirstTextSkill, let destination = activeProviderSelection else { return }
        if let name {
            guard firstTextSkillOptions.contains(name) else { return }
            firstTextSkill = FirstTextSkill(name: name, destination: destination)
        } else {
            firstTextSkill = nil
        }
    }

    public var canApprove: Bool {
        admitsModelWork && !isBusy && !isOpening && !isConnecting && !isContextStale && approval != nil && !needsOutcomeCheck
    }
    public var statusText: String {
        if isStopping { return "중단 확인 중" }
        if isRestoringInterruptedModelWait { return "저장된 응답 대기 복원 중" }
        if isBusy { return "처리 중" }
        if conversationReadback != nil { return "저장 상태 확인 필요" }
        if isConversationReadOnly { return "읽기 전용" }
        if recovery?.requiresHostReconciliation == true { return "반영 결과 확인 필요" }
        if snapshot?.waitState?.kind == .approval { return "변경 내용을 확인해 주세요" }
        if interruptedModelWait != nil || snapshot?.waitState?.kind == .modelInvocation { return "응답 결과 확인 필요" }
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
            if let id = sessionID {
                guard try await readHistory() != nil, sessionID == id else { return }
                if await refreshSession(selecting: id) { selectionNeedsReadback = false }
            } else {
                await restoreInitialConversation()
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
                                                       knowledgeOwnership: knowledgeOwnership,
                                                       response: initialResponse,
                                                       allowsAutomaticProviderSelection: allowsAutomaticProviderSelection)
        } catch ManagedAgentError.alreadyExists { definition = try await readDefinition() }
    }

    public func refresh() async {
        guard !isBusy, !isOpening, !isConnecting else { return }
        if case .history = conversationReadback { return }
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
                try await readHistory()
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
        switch conversationReadback {
        case .history: return false
        case .session(let original, _) where original != id: return false
        default: break
        }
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
        interruptedModelWait = nil
        interruptedMutationRecorded = false
        conversationReadback = nil
        pendingPrompt = nil
        failedRequestDraft = nil
        firstTextSkill = nil
        errorMessage = nil
    }

    public func submit() {
        _ = submit(attachments: [])
    }

    @discardableResult
    public func submit(attachments: [ModelContentPart]) -> Bool {
        guard canSubmit else { return false }
        #if os(iOS) || os(macOS)
        guard attachments.count <= ComposerItem.maxCount else {
            errorMessage = ComposerItem.Failure.tooMany.localizedDescription
            return false
        }
        var remaining = ComposerItem.maxBytes
        for part in attachments {
            if case .text(let text) = part, text.utf8.count > 128 * 1024 + ComposerItem.prefix.utf8.count {
                errorMessage = ComposerItem.Failure.tooLarge.localizedDescription
                return false
            }
            remaining -= ComposerItem.size(of: part)
            guard remaining >= 0 else {
                errorMessage = ComposerItem.Failure.tooLarge.localizedDescription
                return false
            }
        }
        #endif
        if !attachments.isEmpty, firstTextSkill != nil {
            errorMessage = "선택한 스킬과 첨부 파일은 함께 보낼 수 없습니다. 스킬을 해제하거나 첨부를 제거해 주세요."
            return false
        }
        // A completed result belongs to its original input. A changed source starts
        // a new run explicitly labelled by the composer, without an extra screen.
        if isContextStale {
            let displayed = activeProviderSelection
            newTask()
            guard let displayed, let next = activeProviderSelection,
                  next.providerID == displayed.providerID,
                  next.modelID == nil || next.modelID == displayed.modelID else {
                errorMessage = "model.changed_destination"
                return false
            }
            guard canSubmit else { return false }
        }
        guard let destination = activeProviderSelection else { return false }
        let request = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = snapshot, target = context, skill = firstTextSkill
        if let skill, existing != nil || target != nil || skill.destination != destination {
            errorMessage = "composer.first_skill_destination_changed"
            return false
        }
        let id = existing?.sessionID ?? UUID().uuidString
        sessionID = id
        pendingPrompt = request
        draft = ""
        perform(providerID: destination.providerID) {
            do {
                let choice: ManagedAgentSkillChoice?
                if let skill {
                    choice = try await self.manager.skillForNextRun(agentID: self.agentID, named: skill.name)
                } else {
                    choice = nil
                }
                try await self.flushSettings()
                try await self.prepareResidents(for: destination.providerID)
                try Task.checkCancellation()
                guard self.context == target else {
                    throw AgentError.invariantViolation("작업 대상이 바뀌었어요. 요청은 그대로 남겨 뒀어요.")
                }
                if let existing {
                    if attachments.isEmpty {
                        _ = try await self.manager.send(agentID: self.agentID, input: request, to: id,
                                                        expectedRevision: existing.revision)
                    } else {
                        _ = try await self.manager.send(agentID: self.agentID, contentParts: [.text(request)] + attachments,
                                                        to: id, expectedRevision: existing.revision)
                    }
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
                    let title = String((target?.title ?? request).prefix(96))
                    if !attachments.isEmpty {
                        _ = try await self.manager.run(agentID: self.agentID, contentParts: [.text(input)] + attachments,
                                                       expectedProvider: destination, sessionID: id, title: title, metadata: metadata)
                    } else if let choice {
                        _ = try await self.manager.run(agentID: self.agentID, input: input, using: choice,
                                                       expectedProvider: destination, sessionID: id, title: title, metadata: metadata)
                    } else {
                        _ = try await self.manager.run(agentID: self.agentID, input: input,
                                                       expectedProvider: destination, sessionID: id, title: title, metadata: metadata)
                    }
                }
            } catch {
                self.failedRequestDraft = request
                if self.draft.isEmpty { self.draft = request }
                if skill != nil, let reason = error as? ManagedAgentError,
                   reason == .selectedSkillUnavailable || reason == .skillSnapshotChanged {
                    throw AgentError.invalidConfiguration("composer.first_skill_invalid")
                }
                throw error
            }
        }
        return true
    }

    public func decideApproval(approved: Bool) {
        guard let approval else { return }
        decideApproval(approval, approved: approved)
    }

    func decideApproval(_ reviewed: ApprovalRequest, approved: Bool) {
        let id = reviewed.sessionID
        guard !isBusy, !isOpening, !isConnecting, sessionID == id, snapshot?.sessionID == id,
              approval == reviewed, !approved || canApprove else { return }
        let target = context
        perform(providerID: approved ? activeProviderSelection?.providerID : nil) {
            if approved {
                try await self.prepareResidents(for: self.activeProviderSelection?.providerID)
                guard self.context == target, !self.isContextStale, self.sessionID == id, self.approval == reviewed else {
                    throw AgentError.invariantViolation("작업 대상이 바뀌었어요. 요청은 그대로 남겨 뒀어요.")
                }
            }
            _ = try await self.manager.resolveApproval(agentID: self.agentID, sessionID: id, requestID: reviewed.id,
                decision: approved ? .approved(reason: nil) : .denied(reason: "사용자가 변경을 거절했습니다."),
                continueRunning: approved)
        }
    }

    var requiresOriginalModelForRetry: Bool {
        snapshot.map { AgentRun(snapshot: $0).requiresOriginalModelForRetry } ?? false
    }

    public var rejectedRequestRetryProvider: ModelProviderDescriptor? {
        guard !isConversationReadOnly, admitsModelWork, !isOpening, !isConnecting, snapshot?.failure?.isKnownRateLimitRejection == true, !needsOutcomeCheck, !isContextStale, !isBusy else { return nil }
        if requiresOriginalModelForRetry {
            guard let currentProvider, providerAvailability[currentProvider.id] == .available else { return nil }
            return currentProvider
        }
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
        for (id, unload) in residentReleases where id != target {
            let claimID = UUID()
            // The release owns its acknowledgment even when the requesting turn is canceled.
            let task = Task { @MainActor in
                defer {
                    if handoffRelease?.id == claimID { handoffRelease = nil }
                }
                try await releaseResident(id, using: unload)
            }
            handoffRelease = HandoffReleaseClaim(id: claimID, providerID: id, task: task)
            try await task.value
            try Task.checkCancellation()
            guard admitsModelWork else { throw CancellationError() }
        }
    }

    /// Join active local work before asking the host owners to unload.
    /// Notifications join an active handoff; only deliberate retry repeats a failed owner.
    public func releaseLocalModels(retryingFailure: Bool = false) async {
        if let releaseTask { await releaseTask.value; return }
        let releases = residentReleases.filter { id, _ in
            retryingFailure == (residentReleaseFailures[id] != nil)
        }
        guard !releases.isEmpty else { return }
        let run = executionTask
        let connection = connectionTask
        let localRun = executionProviderID.map { residentReleases[$0] != nil } ?? false
        let localConnection = connectionProviderID.map { residentReleases[$0] != nil } ?? false
        // Capture only an active operation. An old success for a provider says nothing about a later resident.
        let handoff = handoffRelease
        if localRun { stop() }
        if localConnection { connection?.cancel() }
        let task = Task { @MainActor in
            defer { releaseTask = nil }
            if localRun || handoff != nil { await run?.value }
            if localConnection || handoff != nil { await connection?.value }
            for (id, unload) in releases {
                do {
                    if let handoff, handoff.providerID == id { try await handoff.task.value }
                    else { try await releaseResident(id, using: unload) }
                } catch {
                    // The owner request retains its failure before this join returns.
                }
            }
        }
        releaseTask = task
        await task.value
    }

    private func releaseResident(_ id: String, using unload: @Sendable () async throws -> Void) async throws {
        var failure: (any Error)?
        do { try await unload() }
        catch { failure = error }
        let message = failure?.localizedDescription
        if residentReleaseFailures[id] != message { residentReleaseFailures[id] = message }
        if let failure { throw failure }
    }

    public func stop() { guard isBusy else { return }; isStopping = true; executionTask?.cancel() }

    var canResumeInterruptedTask: Bool {
        guard let snapshot, snapshot.status == .running, sessionID == snapshot.sessionID else { return false }
        return admitsModelWork && !isConversationReadOnly && !isContextStale
            && !isBusy && !isOpening && !isConnecting && !needsOutcomeCheck
    }

    public func resumeInterruptedTask() {
        guard canResumeInterruptedTask, let snapshot else { return }
        let generation = contextGeneration
        let id = snapshot.sessionID, revision = snapshot.revision
        let validateTarget: @MainActor @Sendable () throws -> Void = {
            try self.requireResumeTarget(generation: generation, sessionID: id, revision: revision)
        }
        perform(providerID: snapshot.providerID) {
            try validateTarget()
            self.isPreparingReviewedResume = true
            defer { self.isPreparingReviewedResume = false }
            do {
                _ = try await self.manager.resume(
                    agentID: self.agentID, sessionID: id, expectedRevision: revision,
                    prepareProvider: { @MainActor providerID in
                        try validateTarget()
                        try await self.prepareResidents(for: providerID)
                        try validateTarget()
                    },
                    confirmTarget: { @MainActor in
                        try validateTarget()
                        try Task.checkCancellation()
                        self.isPreparingReviewedResume = false
                    }
                )
            } catch is CancellationError where self.isPreparingReviewedResume && self.contextGeneration != generation {
                throw AgentError.invariantViolation("recovery.resume_context_changed")
            }
        }
    }

    private func requireResumeTarget(generation: UInt64, sessionID: String, revision: Int64) throws {
        // Returning to an earlier attachment does not revive a pending click.
        guard contextGeneration == generation, let snapshot, snapshot.sessionID == sessionID,
              self.sessionID == sessionID, snapshot.revision == revision, snapshot.status == .running,
              snapshot.waitState == nil, !isConversationReadOnly, !isContextStale, !needsOutcomeCheck else {
            throw AgentError.invariantViolation("recovery.resume_context_changed")
        }
    }

    // The current attachment must not change after review. It need not be the old
    // attachment: restoring only the original receipt cannot replay that input.
    private func isCurrentInterruptedModelWait(_ reviewed: InterruptedModelWait) -> Bool {
        interruptedModelWait == reviewed && sessionID == reviewed.sessionID
            && snapshot?.sessionID == reviewed.sessionID && snapshot?.revision == reviewed.revision
            && snapshot?.status == .running && snapshot?.waitState == nil
            && contextGeneration == reviewed.contextGeneration
            && conversationReadback == nil && !isConversationReadOnly
    }

    func canRestoreInterruptedModelWait(_ reviewed: InterruptedModelWait) -> Bool {
        !isBusy && !isOpening && !isConnecting && isCurrentInterruptedModelWait(reviewed)
    }

    func restoreInterruptedModelWait(_ reviewed: InterruptedModelWait) {
        guard canRestoreInterruptedModelWait(reviewed) else { return }
        perform(restoringModelWait: true) {
            try Task.checkCancellation()
            guard self.isCurrentInterruptedModelWait(reviewed) else {
                throw AgentError.invariantViolation("recovery.model_wait_changed")
            }
            _ = try await self.manager.prepareModelInvocationRecovery(
                agentID: self.agentID, sessionID: reviewed.sessionID,
                invocationID: reviewed.invocationID, expectedRevision: reviewed.revision
            )
        }
    }

    public func endInterruptedModelRequest() {
        guard let snapshot, let wait = snapshot.waitState else { return }
        endInterruptedModelRequest(sessionID: snapshot.sessionID, invocationID: wait.identifier)
    }

    func endInterruptedModelRequest(sessionID id: String, invocationID: String) {
        guard !isConversationReadOnly, !isBusy, sessionID == id, let snapshot, snapshot.sessionID == id,
              let wait = snapshot.waitState, wait.kind == .modelInvocation, wait.identifier == invocationID else { return }
        // Resolve the displayed wait. The owner rejects it if another client has replaced it.
        perform {
            _ = try await self.manager.resolveModelInvocation(agentID: self.agentID, sessionID: id,
                invocationID: invocationID, resolution: .failed("사용자가 응답 대기를 종료했습니다. 외부 변경 취소를 뜻하지 않습니다."))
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

    func retryConversationReadback() async {
        guard let pending = conversationReadback, !isBusy, !isOpening, !isConnecting else { return }
        isOpening = true
        defer { isOpening = false }
        errorMessage = nil
        switch pending {
        case .session(let id, _) where id == sessionID:
            await refreshSession()
        case .history:
            await restoreInitialConversation()
        case .session:
            break
        }
    }

    private func restoreInitialConversation() async {
        guard sessionID == nil else { return }
        let generation = contextGeneration
        let offset = switch conversationReadback {
        case .history(let previous, let position) where previous == generation: position ?? 0
        default: 0
        }
        conversationReadback = .history(contextGeneration: generation, offset: offset)
        let scope = historyScope
        do {
            guard let page = try await readHistory(offset: offset), contextGeneration == generation else { return }
            var originalID = page.firstOwned?.sessionID
            var confirmedEmpty = offset == 0 && page.nextOffset == nil
            if originalID == nil, offset == 0, page.nextOffset != nil {
                let storage = await manager.dataStore.storage
                let proof = try await storage.latestSessionInScope(scope)
                guard !Task.isCancelled, contextGeneration == generation, sessionID == nil else { return }
                switch proof {
                case .found(let id): originalID = id
                case .confirmedEmpty:
                    confirmedEmpty = true
                    hasMoreHistory = false
                    historyOffset = 0
                case .unconfirmed: break
                }
            }

            if let id = originalID {
                // Only the owned history can supply the exact original ID.
                sessionID = id
                conversationReadback = .session(id, restoredIn: generation)
                if await refreshSession(), contextGeneration == generation {
                    selectionNeedsReadback = false
                    if recentSessions.isEmpty, let snapshot { recentSessions = [SessionSummary(snapshot: snapshot)] }
                }
            } else if confirmedEmpty {
                conversationReadback = nil
                selectionNeedsReadback = false
            } else if let next = page.nextOffset {
                conversationReadback = .history(contextGeneration: generation, offset: next)
            } else {
                // Live offset pages can skip a record that moved between reads.
                // They can find a candidate, but cannot establish absence.
                conversationReadback = .history(contextGeneration: generation, offset: nil)
            }
        } catch {
            if contextGeneration == generation { errorMessage = error.localizedDescription }
        }
    }

    private func perform(providerID: String? = nil, restoringModelWait: Bool = false,
                         _ operation: @escaping @MainActor () async throws -> Void) {
        guard conversationReadback == nil, !isBusy, !isOpening, !isConnecting else { return }
        let targetSession = sessionID
        isBusy = true; errorMessage = nil; readGeneration += 1
        isRestoringInterruptedModelWait = restoringModelWait
        executionProviderID = providerID
        executionTask = Task {
            defer { isRestoringInterruptedModelWait = false }
            do { try await operation() }
            catch { errorMessage = error is CancellationError ? "중단을 요청했어요. 저장된 상태를 확인해 주세요." : error.localizedDescription }
            // A cancelled/returned operation is not evidence that its stored state is unchanged.
            let confirmed = await Task { await self.refreshSession() }.value
            if !confirmed, let targetSession, sessionID == targetSession {
                conversationReadback = .session(targetSession)
            }
            pendingPrompt = nil
            do { _ = try await Task { try await self.readHistory() }.value }
            catch { errorMessage = error.localizedDescription }
            isBusy = false; isStopping = false; executionTask = nil; executionProviderID = nil
        }
    }

    @discardableResult private func refreshSession(selecting candidate: String? = nil) async -> Bool {
        let original = sessionID
        guard let id = candidate ?? original else { return false }
        readGeneration += 1
        let generation = readGeneration, scope = contextGeneration
        do {
            let inspection = try await manager.inspectRecovery(agentID: agentID, sessionID: id)
            guard generation == readGeneration, sessionID == original, contextGeneration == scope else { return false }
            let value = inspection.snapshot
            guard value.sessionID == id else { throw AgentError.invariantViolation("Unexpected conversation identity.") }
            var modelWait: InterruptedModelWait?
            var modelReadbackRequired = false
            if value.status == .running, value.waitState == nil, inspection.readOnlyReason == nil,
               !inspection.requiresHostReconciliation {
                do {
                    if let pending = try await manager.discoverInterruptedModelInvocation(
                        agentID: agentID, sessionID: id, expectedRevision: value.revision
                    ) {
                        guard pending.sessionID == id, pending.snapshotRevision == value.revision else {
                            throw AgentError.invariantViolation("recovery.model_wait_changed")
                        }
                        modelWait = .init(sessionID: id, invocationID: pending.id,
                                          revision: value.revision, contextGeneration: scope)
                    }
                } catch {
                    // Busy owner, missing receipt, and stale readback are not proof of absence.
                    modelReadbackRequired = true
                }
            }
            let mutationRecorded = if inspection.readOnlyReason == nil {
                await Self.confirmsInterruptedMutation(in: value) { callID in
                    try await self.manager.toolEffect(agentID: self.agentID, sessionID: id, callID: callID)
                }
            } else { false }
            guard !Task.isCancelled, generation == readGeneration, sessionID == original,
                  contextGeneration == scope else { return false }
            if id != original { failedRequestDraft = nil }
            sessionID = id
            snapshot = value
            firstTextSkill = nil
            approval = inspection.readOnlyReason == nil && value.waitState?.kind == .approval
                ? value.waitState?.approvalRequest : nil
            recovery = inspection
            interruptedModelWait = modelWait
            interruptedMutationRecorded = mutationRecorded
            if modelReadbackRequired {
                conversationReadback = .session(id)
            } else if conversationReadback?.sessionID == id {
                conversationReadback = nil
            }
            return true
        } catch AgentError.sessionNotFound {
            if generation == readGeneration {
                if conversationReadback?.sessionID == id {
                    // Owner-confirmed absence is not a transport/read failure and
                    // does not attest to the external outcome of the old request.
                    clearConversation()
                    errorMessage = "recovery.original_record_missing"
                } else {
                    if candidate == nil && snapshot == nil { sessionID = nil }
                    if errorMessage == nil { errorMessage = "대화를 찾지 못했어요. 이전 대화는 그대로 유지돼요." }
                }
            }
        } catch { if generation == readGeneration { errorMessage = error.localizedDescription } }
        return false
    }

    /// Evidence for the interrupted request, not a judgment about other tools or rollback.
    static func confirmsInterruptedMutation(
        in snapshot: SessionSnapshot, readEffect: (String) async throws -> EffectRecord?
    ) async -> Bool {
        guard snapshot.status == .failed, snapshot.failure?.code == "cancelled",
              let boundary = snapshot.messages.lastIndex(where: { message in
                  message.role == .user || (message.role == .assistant && message.toolCalls.isEmpty
                      && !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              }), snapshot.messages[boundary].role == .user else { return false }

        var calls: [String: ToolCall] = [:]
        var candidates: [(ToolCall, AgentMessage)] = []
        for message in snapshot.messages.suffix(from: snapshot.messages.index(after: boundary)) {
            if message.role == .assistant {
                for call in message.toolCalls {
                    guard calls.updateValue(call, forKey: call.id) == nil else { return false }
                }
            } else if message.role == .tool {
                guard let id = message.toolCallID, let call = calls.removeValue(forKey: id),
                      message.toolName == call.name else { return false }
                // The runtime sets isError from its typed ToolResult. This only excludes
                // failed results; it cannot attest to an effect without its owner receipt.
                if message.metadata["isError"] == .bool(false) {
                    candidates.append((call, message))
                }
            }
        }

        for (call, message) in candidates.reversed() {
            guard !Task.isCancelled else { return false }
            // Only mutating calls create toolCall receipts in the effect ledger.
            guard let receipt = try? await readEffect(call.id), receipt.status == .completed,
                  receipt.sessionID == snapshot.sessionID, receipt.scope == .toolCall,
                  receipt.key == call.id, receipt.effectType == call.name,
                  (try? receipt.input.decode(ToolCall.self)) == call,
                  let stored = receipt.result?.objectValue?["message"],
                  (try? stored.decode(AgentMessage.self)) == message else { continue }
            return true
        }
        return false
    }

    private var historyScope: SessionMetadataScope {
        .init(ownerKey: AgentManager.agentMetadataKey, ownerID: agentID,
              attachmentKey: Self.contextMetadataKey, attachmentID: context?.id)
    }

    @discardableResult private func readHistory(
        offset: Int = 0
    ) async throws -> (firstOwned: SessionSummary?, nextOffset: Int?)? {
        historyGeneration += 1
        let generation = historyGeneration
        let targetGeneration = contextGeneration
        let scope = historyScope
        let storage = await manager.dataStore.storage
        let page = try await storage.sessions(limit: 50, offset: offset)
        var owned: [SessionSummary] = []
        for item in page {
            let state = try await storage.sessionState(id: item.sessionID)
            if scope.matches(state.metadata) { owned.append(item) }
        }
        guard !Task.isCancelled, generation == historyGeneration, contextGeneration == targetGeneration else { return nil }
        if offset == 0 { recentSessions = owned }
        else {
            let known = Set(recentSessions.map(\.sessionID))
            recentSessions.append(contentsOf: owned.filter { !known.contains($0.sessionID) })
        }
        historyOffset = offset + page.count
        hasMoreHistory = page.count == 50
        return (owned.first, hasMoreHistory ? historyOffset : nil)
    }

    public func loadMoreHistory() async {
        guard !isBusy, !isOpening, conversationReadback == nil, hasMoreHistory else { return }
        do { try await readHistory(offset: historyOffset) }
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

    func skillActivity(for answerID: String) -> AgentUIAnswerSkillActivity? {
        guard !isBusy, !isOpening, !isConnecting, !isConversationReadOnly, !needsOutcomeCheck,
              !isContextStale, let snapshot, let sessionID else { return nil }
        return AgentUIAnswerSkillActivity.project(snapshot: snapshot, sessionID: sessionID, answerID: answerID)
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
        beginConnection(providerID: selection.providerID, continueRequest: continueRequest, knownTarget: selection) {
            if try await self.manager.providerAvailability(providerID: selection.providerID) != .available,
               let actions = self.providerActions[selection.providerID] {
                self.authenticationAttemptID = self.connectionAttemptID
                defer { self.authenticationAttemptID = nil }
                try await actions.prepare(openURL)
            }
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

    private func beginConnection(providerID: String, continueRequest: Bool, knownTarget: ModelProviderSelection? = nil,
        preparation: @escaping @MainActor () async throws -> ModelProviderSelection) -> Task<Void, Never>? {
        guard !isConversationReadOnly, admitsModelWork, !isBusy, !isConnecting, !isOpening,
              !isUpdatingTools, !needsOutcomeCheck else { return nil }
        if requiresOriginalModelForRetry {
            guard let knownTarget, knownTarget == activeProviderSelection else {
                connectionError = "Retry this request with the original model. Start a new conversation to choose another model."
                return nil
            }
        }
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
                    // A user's explicit model choice must not silently revoke the
                    // agent's previously granted automatic-admission policy.
                    let preservesAutomaticAdmission =
                        definition?.allowsAutomaticProviderSelection ?? automaticAdmissionEnabled
                    definition = try await manager.selectProvider(
                        agentID: agentID, selection,
                        allowsAutomaticProviderSelection: preservesAutomaticAdmission)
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
                shouldContinue = continueRequest && firstTextSkill == nil && !requiresOriginalModelForRetry
                    && context == target && requestedSession == sessionID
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
