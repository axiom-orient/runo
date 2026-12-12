import Foundation
import ModelHub

public struct AgentUILocalModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let providerID: String
    public let repositoryID: String
    public let revision: String
    public let artifactPath: String?
    public let downloadBytes: UInt64
    public let minimumMemoryBytes: UInt64

    public private(set) var pinnedModelID: String?
    private(set) var requiresPinnedIdentity: Bool
    public let supportsTools: Bool

    public init(id: String, title: String, providerID: String, repositoryID: String, revision: String,
                artifactPath: String? = nil, downloadBytes: UInt64, minimumMemoryBytes: UInt64,
                pinnedModelID: String? = nil, supportsTools: Bool = true) {
        self.id = id; self.title = title; self.providerID = providerID; self.repositoryID = repositoryID
        self.revision = revision; self.artifactPath = artifactPath; self.downloadBytes = downloadBytes
        self.minimumMemoryBytes = minimumMemoryBytes
        self.pinnedModelID = pinnedModelID
        self.requiresPinnedIdentity = pinnedModelID != nil
        self.supportsTools = supportsTools
    }

    /// A preset with an invalid identity must never match another revision by its display name.
    public mutating func requireModelID(_ id: String?) {
        pinnedModelID = id
        requiresPinnedIdentity = true
    }

    var address: String { "https://huggingface.co/\(repositoryID)/commit/\(revision)" }
    var licenseURL: URL? { URL(string: "https://huggingface.co/\(repositoryID)") }
}

struct AgentUIModelDownload {
    let modelID: String
    var progress: HubModelDownloadProgress?
}
