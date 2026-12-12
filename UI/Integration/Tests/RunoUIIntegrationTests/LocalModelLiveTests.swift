import Foundation
import Testing
import Runo
import MLXProvider
import LiteRTProvider
import ModelArtifactStore
import ModelHub
import LanguageModelCore
import LanguageModelRuntime
@testable import RunoChatUI
import RunoUIIntegration

@MainActor
struct LocalModelLiveTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNO_LFM3_LIVE"] == "1"))
    func lfm3DownloadSelectionAndNativeReply() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["RUNO_LFM3_DIRECTORY"])
        let root = URL(fileURLWithPath: path)
        let storeRoot = root.appendingPathComponent("model")
        let backend = try MLXHubModelProviderConnector(runtime: MLXTextRuntime(store: ModelArtifactStore(rootURL: storeRoot),
            specificationsPersistenceURL: storeRoot.appendingPathComponent("catalog.json")))
        let model = try #require(AgentUILocalModel.defaults(memoryBytes: 8 * 1_024 * 1_024 * 1_024)
            .first { $0.providerID == "mlx.text" })
        let controller = AgentUIController(dataStore: .directory(root.appendingPathComponent("agent")),
            providers: try ModelProviderRegistry([backend]), localModels: [model], modelInstaller: try HubModelInstaller(backends: [backend]))
        try await verifyReply(controller: controller, model: model)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNO_LITERT_LIVE"] == "1"))
    func liteRTDownloadSelectionAndNativeReply() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["RUNO_LITERT_DIRECTORY"])
        let root = URL(fileURLWithPath: path)
        let storeRoot = root.appendingPathComponent("model")
        let backend = try LiteRTHuggingFaceModelProviderConnector(store: ModelArtifactStore(rootURL: storeRoot),
            catalogPersistenceURL: storeRoot.appendingPathComponent("catalog.json"), thinkingEnabled: false, contextWindowTokens: 2_048)
        let model = try #require(AgentUILocalModel.defaults(memoryBytes: ProcessInfo.processInfo.physicalMemory)
            .first { $0.providerID == LiteRTProvider.providerID })
        let controller = AgentUIController(dataStore: .directory(root.appendingPathComponent("agent")),
            providers: try ModelProviderRegistry([backend]), localModels: [model], modelInstaller: try HubModelInstaller(backends: [backend]))
        try await verifyReply(controller: controller, model: model)
        let session = try #require(controller.snapshot?.sessionID)
        controller.draft = "Repeat the exact code from your previous answer. No other text."
        controller.submit()
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while controller.isBusy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        if controller.isBusy {
            controller.stop()
            while controller.isBusy { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(controller.snapshot?.sessionID == session)
        #expect(controller.snapshot?.status == .completed)
        #expect(controller.output?.contains("LOCAL_MODEL_OK") == true, "Actual continuation: \(controller.output ?? "nil")")
        let restored = try LiteRTHuggingFaceModelProviderConnector(store: ModelArtifactStore(rootURL: storeRoot),
            catalogPersistenceURL: storeRoot.appendingPathComponent("catalog.json"), thinkingEnabled: false, contextWindowTokens: 2_048)
        #expect(try await restored.models().isEmpty == false)
    }

    private func verifyReply(controller: AgentUIController, model: AgentUILocalModel) async throws {
        await controller.open(); await controller.refreshLocalModels()
        let installed = await controller.downloadAndUse(model)
        try #require(installed, "Native model installation failed: \(controller.connectionError ?? "unknown")")
        controller.newTask()
        #expect(controller.definition?.provider.providerID == model.providerID)
        #expect(controller.installedModel(for: model) != nil)
        controller.draft = "Reply with exactly LOCAL_MODEL_OK. Do not explain or think."
        controller.submit()
        let deadline = ContinuousClock.now.advanced(by: .seconds(180))
        while controller.isBusy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        if controller.isBusy {
            controller.stop()
            let drainDeadline = ContinuousClock.now.advanced(by: .seconds(40))
            while controller.isBusy, ContinuousClock.now < drainDeadline { try await Task.sleep(for: .milliseconds(100)) }
        }
        #expect(!controller.isBusy)
        #expect(controller.snapshot?.status == .completed)
        #expect(controller.output?.contains("LOCAL_MODEL_OK") == true, "Actual native response: \(controller.output ?? "nil")")
        #expect(controller.errorMessage == nil)
    }
}
