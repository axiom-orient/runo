import Foundation
import RunoDomain

public struct SkillPackageFile: Sendable, Hashable, Identifiable {
    public let relativePath: String
    public let byteCount: Int
    public let isText: Bool
    public var id: String { relativePath }
}

public struct SkillPackageDocument: Sendable, Equatable {
    public let skillName: String
    public let relativePath: String
    public let content: String
    public let canEdit: Bool
    let packageDigest: String
}

extension SkillLibrary {
    public func packageFiles(skillName: String) async throws -> [SkillPackageFile] {
        try await prepare()
        return try await withLibraryAccess(kind: .read) {
            let skill = try await packageSkill(named: skillName)
            let root = try localPackageRoot(for: skill)
            _ = try fileImportPolicy.directoryDigest(at: root)
            let manifest = try root.appendingPathComponent("SKILL.md").resourceValues(forKeys: [.fileSizeKey])
            guard let size = manifest.fileSize else {
                throw AgentError.persistenceFailure("Unable to read SKILL.md size")
            }
            let supporting = try supportingFiles(for: skill, maxPreviewFiles: 0)
            return [SkillPackageFile(relativePath: "SKILL.md", byteCount: size, isText: true)]
                + supporting.map {
                    SkillPackageFile(relativePath: $0.relativePath, byteCount: $0.byteCount,
                                     isText: isPackageTextFile($0.relativePath))
                }
        }
    }

    public func packageDocument(skillName: String, relativePath: String) async throws -> SkillPackageDocument {
        try await prepare()
        return try await withLibraryAccess(kind: .read) {
            let skill = try await packageSkill(named: skillName)
            return try readPackageDocument(skill: skill, relativePath: relativePath)
        }
    }

    @discardableResult
    public func savePackageDocument(_ document: SkillPackageDocument, content: String) async throws -> SkillPackageDocument {
        try await prepare()
        return try await withLibraryAccess(kind: .customSkillMutation) {
            let state = try await stateStore.load()
            let skills = try snapshotSkills(from: state)
            guard let skill = skills.first(where: { $0.name == document.skillName }) else {
                throw AgentError.notFound("Skill no longer exists: \(document.skillName)")
            }
            guard !skill.builtIn, skill.source.kind == .imported else {
                throw AgentError.invalidToolCall("Only imported custom skill documents can be edited")
            }
            let current = try readPackageDocument(skill: skill, relativePath: document.relativePath)
            guard current == document else {
                throw AgentError.persistenceFailure("The skill package changed. Reopen the file before saving.")
            }
            guard content.utf8.count <= SkillLocalFileLimits.maximumSkillFileBytes else {
                throw AgentError.budgetExceeded("Skill document exceeds the file size limit")
            }
            if content == current.content { return current }

            let root = try localPackageRoot(for: skill)
            let temporary = workspace.userSkillsRootURL.appendingPathComponent(".runo-skill-edit-" + UUID().uuidString)
            var committed = false
            var result: SkillPackageDocument?
            var failure: (any Error)?
            do {
                try copySkillDirectory(from: root, to: temporary)
                let target = try validatedChildURL(named: current.relativePath, within: temporary)
                try Data(content.utf8).write(to: target, options: .atomic)
                let markdown = try SkillBoundedFileReader.readUTF8(
                    from: temporary.appendingPathComponent("SKILL.md"),
                    maximumByteCount: SkillLocalFileLimits.maximumSkillFileBytes, label: "SKILL.md")
                let parsed = try parseUserManagedSkill(markdown: markdown, directoryName: skill.source.location, selected: skill.selected)
                guard parsed.name == skill.name else {
                    throw AgentError.invalidToolCall("Editing SKILL.md cannot rename an installed skill")
                }
                let plan = try SkillDocumentMutationReducer().reduce(state: state, action: .install(
                    SkillDocumentInstallRequest(skill: parsed, sourceDirectory: temporary,
                        directoryName: skill.source.location, replaceExistingImportedSkill: true,
                        existingSkills: skills, updatedAt: now())))
                try await workspaceTransaction.perform(plan.workspaceMutation)
                committed = true
                let saved = try readPackageDocument(skill: parsed, relativePath: current.relativePath)
                guard saved.content == content else {
                    throw AgentError.persistenceFailure("Skill document save could not be verified")
                }
                result = saved
            } catch { failure = error }
            try finishTemporarySkillWorkspace(temporary, operation: "Skill document edit",
                operationFailure: failure, operationCommitted: committed)
            guard let result else { throw AgentError.invariantViolation("Skill document edit returned no result") }
            return result
        }
    }

    private func packageSkill(named name: String) async throws -> ManagedSkill {
        let state = try await stateStore.load()
        guard let skill = try snapshotSkills(from: state).first(where: { $0.name == name }) else {
            throw AgentError.notFound("Skill not found: \(name)")
        }
        return skill
    }

    private func localPackageRoot(for skill: ManagedSkill) throws -> URL {
        guard skill.source.kind != .remote else {
            throw AgentError.unsupportedSurface("Import the remote skill package before browsing its files")
        }
        return try skillDirectoryURL(for: skill).standardizedFileURL
    }

    private func readPackageDocument(skill: ManagedSkill, relativePath: String) throws -> SkillPackageDocument {
        let path = try sanitizeRelativeSkillPath(relativePath, kind: "skill document")
        guard !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else {
            throw AgentError.invalidToolCall("Hidden package files cannot be edited")
        }
        guard isPackageTextFile(path) else {
            throw AgentError.unsupportedSurface("This file is not a supported text document: \(path)")
        }
        let root = try localPackageRoot(for: skill)
        let digest = try fileImportPolicy.directoryDigest(at: root)
        let url = try validatedChildURL(named: path, within: root)
        let content = try SkillBoundedFileReader.readUTF8(from: url,
            maximumByteCount: SkillLocalFileLimits.maximumSkillFileBytes, label: "Skill document")
        return SkillPackageDocument(skillName: skill.name, relativePath: path, content: content,
            canEdit: !skill.builtIn && skill.source.kind == .imported, packageDigest: digest)
    }

    private func isPackageTextFile(_ path: String) -> Bool {
        let extensions: Set<String> = ["md", "markdown", "txt", "json", "yaml", "yml", "csv", "tsv", "xml",
            "html", "htm", "css", "js", "mjs", "ts", "tsx", "jsx", "py", "sh", "rb", "swift", "kt", "toml", "svg"]
        return extensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }
}
