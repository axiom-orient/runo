import Foundation
import HuggingFace
import LanguageModelRuntime
import ModelArtifactStore
import ModelHub
import Testing
@testable import LEAPProvider

struct LFM3AdmissionTests {
  @Test func textFamilyAdmissionRejectsMultimodalArtifacts() throws {
    for (repository, type, allowed) in [
      ("LiquidAI/LFM3-1.7B-GGUF", "lfm3", true),
      ("LiquidAI/LFM2.5-1.2B-Instruct-GGUF", "lfm2", true),
      ("LiquidAI/LFM3-VL-2B-GGUF", "lfm3", false),
      ("LiquidAI/LFM3-Omni-2B-GGUF", "lfm3", false),
      ("LiquidAI/LFM3-Audio-2B-GGUF", "lfm3", false),
      ("LiquidAI/d1-2B-GGUF", "lfm3", false),
    ] {
      let data = try JSONSerialization.data(withJSONObject: ["id": repository, "config": ["model_type": type]])
      let model = try JSONDecoder().decode(HuggingFace.Model.self, from: data)
      #expect(LEAPHuggingFaceModelProviderConnector.isLFMText(model, repositoryID: repository) == allowed)
    }
  }

  @Test func pinnedCheckpointRejectsForeignBytesBeforePublication() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("lfm3-admission-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("source")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    let model = LeapTextModel.qad
    try Data([0]).write(to: source.appendingPathComponent(model.modelPath))
    let candidate = try HubModelImportCandidate(backendID: "leap-lfm", providerID: "leap.text",
      repositoryID: model.repositoryID, revision: model.revision, displayName: "LFM3",
      artifactPaths: [model.modelPath], totalBytes: 1)
    let connector = try LEAPHuggingFaceModelProviderConnector(
      runtime: LeapRuntime(store: ModelArtifactStore(rootURL: root.appendingPathComponent("store"))),
      catalogPersistenceURL: root.appendingPathComponent("catalog.json"))
    await #expect(throws: ArtifactStoreError.sizeMismatch) {
      _ = try await connector.installDownloadedModel(candidate, from: source)
    }
    #expect(try await connector.models().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("catalog.json").path))
  }

  @Test func explicitOlderModelKeepsItsStoredIdentifier() {
    let model = LeapTextModel.qad1_2B
    #expect(LEAPProviderConnector.modelID(model) == "lfm2.5-qad-\(model.manifestDigest.rawValue)")
    #expect(LEAPProviderConnector.modelID(.default) != LEAPProviderConnector.modelID(model))
  }
}
