import Foundation

extension SkillLibrary {
    package func restoreExecutionSnapshot(skills: [ManagedSkill], digest: String) async throws -> SkillExecutionSnapshot {
        try await prepare()
        return try await withLibraryAccess(kind: .read) {
            try SkillExecutionSnapshot.restore(
                selectedSkills: skills,
                digest: digest,
                cacheRoot: workspace.supportRootURL.appendingPathComponent("runtime/skill-execution-snapshots"),
                fileManager: fileManager
            )
        }
    }

    package func captureExecutionSnapshot(
        requiring selectedName: String? = nil, matching expectedDigest: String? = nil
    ) async throws -> SkillExecutionSnapshot {
        if selectedName == nil { try await prepare() }
        return try await withLibraryAccess(kind: .read) {
            let state: SkillState
            if selectedName != nil {
                // A choice cannot recover, initialize, or edit the live Skill library.
                try workspaceTransaction.requireSettledForRead()
                state = try await stateStore.readExisting() ?? SkillState()
            } else {
                state = try await stateStore.load()
            }
            let selected = try snapshotSkills(from: state)
                .filter(\.selected)
                .sorted { $0.name < $1.name }
            if let selectedName, !selected.contains(where: { $0.name == selectedName }) {
                throw SkillExecutionSnapshotError.requiredSkillUnavailable
            }
            var sourceRoots: [String: URL] = [:]
            sourceRoots.reserveCapacity(selected.count)
            for skill in selected {
                sourceRoots[skill.name] = try skillDirectoryURL(for: skill)
                    .standardizedFileURL
                    .resolvingSymlinksInPath()
            }
            let cacheRoot = workspace.supportRootURL
                .appendingPathComponent("runtime/skill-execution-snapshots", isDirectory: true)
                .standardizedFileURL
            return try SkillExecutionSnapshot.captureSelectedSkills(
                selected,
                sourceRoots: sourceRoots,
                cacheRoot: cacheRoot,
                fileManager: fileManager,
                expectedDigest: expectedDigest
            )
        }
    }
}
