import RunoChatUI
import ModelHub
import MLXProvider
import LiteRTProvider
import LEAPProvider

extension AgentUILocalModel {
    private var resolvedModelID: String? {
        if providerID == "leap.text" {
            let model = LeapTextModel.qad
            guard repositoryID == model.repositoryID, revision == model.revision,
                  artifactPath == model.modelPath else { return nil }
            return LEAPProviderConnector.modelID(model)
        }
        if providerID == "mlx.text", let model = try? MLXModel(repositoryID: repositoryID, revision: revision) {
            return MLXHubModelProviderConnector.modelID(model)
        }
        if providerID == LiteRTProvider.providerID, let artifactPath,
           let candidate = try? HubModelImportCandidate(backendID: "litert-lm", providerID: providerID,
               repositoryID: repositoryID, revision: revision, displayName: repositoryID,
               artifactPaths: [artifactPath], totalBytes: downloadBytes) {
            return LiteRTHuggingFaceModelProviderConnector.modelID(candidate)
        }
        return nil
    }

    public static func defaults(memoryBytes: UInt64) -> [Self] {
        let gib: UInt64 = 1_024 * 1_024 * 1_024
        let highMemory = memoryBytes >= 16 * gib
        var choices: [Self] = [
            .init(id: "lfm3-qad", title: "LFM3 1.7B QAD", providerID: "leap.text",
                repositoryID: LeapTextModel.qad.repositoryID, revision: LeapTextModel.qad.revision,
                artifactPath: LeapTextModel.qad.modelPath, downloadBytes: LeapTextModel.qad.manifest.totalBytes,
                minimumMemoryBytes: 5 * gib, supportsTools: false),
            .init(id: "lfm3", title: "LFM3 1.7B", providerID: "mlx.text",
                repositoryID: highMemory ? "LiquidAI/LFM3-1.7B-MLX-8bit" : "LiquidAI/LFM3-1.7B-MLX-4bit",
                revision: highMemory ? "4d6d94c9c2c2f249f1f740f4f08e071b0dbfe099" : "91f34088d6946482cbcae11b85d4657093618c34",
                downloadBytes: highMemory ? 1_845_000_000 : 981_000_000, minimumMemoryBytes: 5 * gib),
            .init(id: "lfm3-litert", title: "LFM3 1.7B · LiteRT", providerID: LiteRTProvider.providerID,
                repositoryID: "litert-community/LFM3-1.7B-LiteRT", revision: "4c387e3895080664c3408e480b8c82fcfa425394",
                artifactPath: "LFM3-1.7B_mixed_int4_ekv2048.litertlm", downloadBytes: 1_441_620_928, minimumMemoryBytes: 5 * gib, supportsTools: false),
        ]
        for index in choices.indices {
            let id = choices[index].resolvedModelID
            choices[index].requireModelID(id)
        }
        return choices
    }
}
