@_exported import RunoChatUI
import Foundation
import Runo
import RunoDomain
import RunoManager
import RunoSkills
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

extension AgentUIController {
    /// The registered remote runtime and its connection controls share this exact account.
    public static func onDevice(
        dataDirectory: URL,
        agentID: String = "primary",
        context: AgentUIContext? = nil,
        knowledgeOwnership: AgentKnowledgeOwnership? = nil,
        initialResponse: AgentResponseConfiguration = .standard,
        account: ChatGPTAccountSession? = nil,
        server: LinoProviderConfiguration? = .kilo,
        preferChatGPT: Bool = false,
        configureReading: ((AgentUIController, [any ModelProviderConnector]) -> Void)? = nil,
        tools: [any ToolExecutor] = [],
        capabilities: [any AgentCapability] = [],
        toolPacks: [any ToolPack] = [],
        skillScriptRunner: (any SkillScriptRunner)? = nil,
        skillIntentRouter: SkillIntentRouterService? = nil,
        reconcileEffect: (@MainActor @Sendable (AgentToolEffectRecoveryItem) async throws -> AgentToolEffectResolution)? = nil
    ) throws -> AgentUIController {
        var connectors: [any ModelProviderConnector] = []
        var presentation: [String: AgentUIProviderPresentation] = [:]
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *) {
            let apple = try FoundationModelsProviderConnector()
            connectors.append(apple)
            let reasons: [(FoundationModelsAvailability, String)] = [
                (.modelNotReady, "모델 준비는 운영체제가 관리해요. 잠시 후 상태를 다시 확인해 주세요."),
                (.deviceNotEligible, "이 기기에서는 Apple 모델을 지원하지 않아요. 다른 AI를 선택할 수 있어요."),
                (.appleIntelligenceNotEnabled, "기기 설정에서 Apple Intelligence를 켜 주세요."),
            ]
            var explanations: [String: String] = [:]
            for (state, text) in reasons {
                if let reason = state.unavailableReason { explanations[reason] = text }
            }
            presentation[apple.descriptor.id] = .init(showsModelPicker: false,
                preparingReason: FoundationModelsAvailability.modelNotReady.unavailableReason,
                unsupportedReason: FoundationModelsAvailability.deviceNotEligible.unavailableReason,
                explanations: explanations)
        }
        #endif
        let modelsRoot = dataDirectory.appendingPathComponent("models", isDirectory: true)
        let mlxRoot = modelsRoot.appendingPathComponent("mlx", isDirectory: true)
        let mlxRuntime = try MLXTextRuntime(store: ModelArtifactStore(rootURL: mlxRoot),
            specificationsPersistenceURL: mlxRoot.appendingPathComponent("catalog.json"))
        let mlx = try MLXHubModelProviderConnector(runtime: mlxRuntime)
        let liteRTRoot = modelsRoot.appendingPathComponent("litert", isDirectory: true)
        let liteRT = try LiteRTHuggingFaceModelProviderConnector(store: ModelArtifactStore(rootURL: liteRTRoot),
            catalogPersistenceURL: liteRTRoot.appendingPathComponent("catalog.json"),
            thinkingEnabled: false, contextWindowTokens: 2_048)
        let qadRoot = modelsRoot.appendingPathComponent("qad", isDirectory: true)
        let leapRuntime = try LeapRuntime(store: ModelArtifactStore(rootURL: qadRoot))
        let qad = try LEAPHuggingFaceModelProviderConnector(runtime: leapRuntime,
            catalogPersistenceURL: qadRoot.appendingPathComponent("catalog.json"))
        let initialID = preferChatGPT && account != nil ? ChatGPTRuntime.providerID : (connectors.first?.descriptor.id ?? mlx.descriptor.id)
        connectors += [qad, mlx, liteRT]
        var actions: [String: AgentUIProviderActions] = [:]
        if let server {
            let remote = try LinoProviderConnector(configuration: server,
                consentStoreURL: dataDirectory.appendingPathComponent("server-ai-consent.json"))
            connectors.append(remote)
            actions[remote.descriptor.id] = .freeAI(remote)
        }
        if let account {
            let remote = try ChatGPTProviderConnector(account: account, retryAfterUnauthorized: configureReading == nil)
            connectors.append(remote)
            actions[remote.descriptor.id] = .chatGPT(account: account)
        }
        let controller = Self(dataStore: .directory(dataDirectory), providers: try ModelProviderRegistry(connectors),
                    initialProvider: try ModelProviderSelection(providerID: initialID),
                    knowledgeOwnership: knowledgeOwnership, initialResponse: initialResponse, agentID: agentID, context: context, tools: tools, capabilities: capabilities,
                    toolPacks: toolPacks, skillScriptRunner: skillScriptRunner,
                    skillIntentRouter: skillIntentRouter, providerActions: actions,
                    localModels: AgentUILocalModel.defaults(memoryBytes: ProcessInfo.processInfo.physicalMemory),
                    modelInstaller: try HubModelInstaller(backends: [qad, mlx, liteRT]),
                    residentReleases: [
                        mlx.descriptor.id: { try await mlxRuntime.unload() },
                        qad.descriptor.id: { try await leapRuntime.unload() },
                    ], allowsAutomaticProviderSelection: !(preferChatGPT && account != nil), reconcileEffect: reconcileEffect)
        controller.providerPresentation = presentation
        configureReading?(controller, connectors)
        return controller
    }
}
