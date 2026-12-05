import Foundation
import Testing
@testable import ModelArtifactStore

struct PersistedIdentityTests {
  @Test func originalV1QADManifestStillDecodesAfterPackageRename() throws {
    let data = Data(#"{"formatVersion":1,"artifactID":"leap-lfm3-1.7b-qad-q4_0-cd0c74c575b5c416f3011b5b4c298077f26ca8c2","files":[{"path":"LFM3-1.7B-QAD-Q4_0.gguf","byteCount":1049615680,"sha256":"43a7d09a0e9cba91b63eb7052488b9564569bddfd65754d2e426465e572a7452"}],"totalBytes":1049615680,"manifestDigest":"2fd34f531ed925355213001385e483a9417a5a238597d382a3d222eb914a0569"}"#.utf8)
    let manifest = try JSONDecoder().decode(ArtifactManifest.self, from: data)
    #expect(manifest.manifestDigest.rawValue == "2fd34f531ed925355213001385e483a9417a5a238597d382a3d222eb914a0569")
    try manifest.validate()
    let corrupted = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "2fd34f531ed925355213001385e483a9417a5a238597d382a3d222eb914a0569", with: String(repeating: "0", count: 64)).utf8)
    #expect(throws: ArtifactStoreError.invalidManifest) { try JSONDecoder().decode(ArtifactManifest.self, from: corrupted) }
  }
}
