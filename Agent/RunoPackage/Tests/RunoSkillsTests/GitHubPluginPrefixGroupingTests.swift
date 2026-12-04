import Foundation
import Testing

@testable import RunoSkills

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Test
func githubPluginDiscoveryGroupsNestedRootsWithoutChangingFileOrder() throws {
    let repositoryURL = try #require(URL(string: "https://github.com/example/repository"))
    let sourceRoot = GitHubRepositoryRoot(
        owner: "example",
        repository: "repository",
        reference: "main",
        pathComponents: [],
        originalURL: repositoryURL
    )
    let files = [
        remoteFile("plugins/parent/child/a.txt"),
        remoteFile("plugins/parent/z.txt"),
        remoteFile("plugins/parent/child/runo-skill-plugin.json"),
        remoteFile("outside.txt"),
        remoteFile("plugins/parent/runo-skill-plugin.json"),
    ]

    let packages = try URLSessionRemoteSkillFetcher().discoverGitHubPluginPackages(
        files: files,
        sourceRoot: sourceRoot
    )

    #expect(packages.map(\.relativePath) == ["plugins/parent", "plugins/parent/child"])
    #expect(
        packages[0].files.map(\.relativePath) == [
            "child/a.txt",
            "z.txt",
            "child/runo-skill-plugin.json",
            "runo-skill-plugin.json",
        ]
    )
    #expect(
        packages[1].files.map(\.relativePath) == [
            "a.txt",
            "runo-skill-plugin.json",
        ]
    )
}

private func remoteFile(_ path: String) -> RemoteSkillPackageFile {
    RemoteSkillPackageFile(relativePath: path, data: Data(path.utf8))
}
