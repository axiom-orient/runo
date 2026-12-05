import Foundation
import Testing
@testable import RunoSkills

struct SkillPackageDocumentTests {
    @Test func editsPreserveThePackageSelectionAndExistingExecutionSnapshot() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let library = fixture.library
        _ = try await library.importSkill(fromDirectoryURL: fixture.source, selected: true)
        let snapshot = try await SkillExecutionSnapshot.capture(library: library)
        try await library.setSelected(skillName: "review-notes", selected: false)
        let files = try await library.packageFiles(skillName: "review-notes")
        #expect(Set(files.map(\.relativePath)) == ["SKILL.md", "references/rules.md", "scripts/run.js", "assets/pixel.bin"])
        #expect(files.first { $0.relativePath == "assets/pixel.bin" }?.isText == false)
        let reference = try await library.packageDocument(skillName: "review-notes", relativePath: "references/rules.md")
        #expect(reference.canEdit)
        let saved = try await library.savePackageDocument(reference, content: "Updated reference")
        #expect(saved.content == "Updated reference")
        let manifest = try await library.packageDocument(skillName: "review-notes", relativePath: "SKILL.md")
        _ = try await library.savePackageDocument(manifest, content: manifest.content.replacingOccurrences(of: "Original instructions", with: "Updated instructions"))
        let current = try #require(try await library.skill(named: "review-notes"))
        #expect(current.instructions.contains("Updated instructions"))
        #expect(!current.selected)
        #expect(snapshot.selectedSkill(named: "review-notes")?.instructions.contains("Original instructions") == true)
        let captured = try #require(snapshot.selectedSkill(named: "review-notes"))
        #expect(try snapshot.readSupportingFile(for: captured, relativePath: "references/rules.md",
            characterOffset: 0, maxCharacters: 100).content == "Original reference")
        let installed = fixture.workspace.userSkillDirectoryURL(named: "review-notes")
        #expect(try Data(contentsOf: installed.appendingPathComponent("assets/pixel.bin")) == Data([0xff, 0, 0x81]))
        #expect(try String(contentsOf: installed.appendingPathComponent("scripts/run.js"), encoding: .utf8) == "return 7;")
        let reopened = SkillLibrary(workspace: fixture.workspace)
        #expect(try await reopened.packageDocument(skillName: "review-notes", relativePath: "references/rules.md").content == "Updated reference")
    }

    @Test func stalePackageAndInvalidManifestAreRejectedWithoutLosingFiles() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.library.importSkill(fromDirectoryURL: fixture.source, selected: false)
        let first = try await fixture.library.packageDocument(skillName: "review-notes", relativePath: "SKILL.md")
        let second = SkillLibrary(workspace: fixture.workspace)
        let reference = try await second.packageDocument(skillName: "review-notes", relativePath: "references/rules.md")
        _ = try await second.savePackageDocument(reference, content: "Another editor's reference")
        await #expect(throws: (any Error).self) {
            try await fixture.library.savePackageDocument(first, content: first.content + "\nStale write")
        }
        let current = try await fixture.library.packageDocument(skillName: "review-notes", relativePath: "SKILL.md")
        await #expect(throws: (any Error).self) {
            try await fixture.library.savePackageDocument(current, content: current.content.replacingOccurrences(of: "name: review-notes", with: "name: renamed"))
        }
        await #expect(throws: (any Error).self) {
            try await fixture.library.savePackageDocument(current, content: "invalid frontmatter")
        }
        #expect(try await second.packageDocument(skillName: "review-notes", relativePath: "SKILL.md").content == first.content)
        #expect(try await second.packageDocument(skillName: "review-notes", relativePath: "references/rules.md").content == "Another editor's reference")
    }

    @Test func fileAccessRejectsTraversalBinaryAndSymbolicLinks() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.library.importSkill(fromDirectoryURL: fixture.source, selected: false)
        for path in ["../SKILL.md", "/SKILL.md", "assets/pixel.bin", ".private.md"] {
            await #expect(throws: (any Error).self) {
                try await fixture.library.packageDocument(skillName: "review-notes", relativePath: path)
            }
        }
        let installed = fixture.workspace.userSkillDirectoryURL(named: "review-notes")
        try FileManager.default.createSymbolicLink(at: installed.appendingPathComponent("references/escape.md"),
            withDestinationURL: fixture.source.appendingPathComponent("SKILL.md"))
        await #expect(throws: (any Error).self) { try await fixture.library.packageFiles(skillName: "review-notes") }
        await #expect(throws: (any Error).self) {
            try await fixture.library.packageDocument(skillName: "review-notes", relativePath: "references/escape.md")
        }
    }

    @Test func bundledDocumentsAreReadableButCannotBeWritten() async throws {
        let fixture = try Fixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let bundleURL = fixture.root.appendingPathComponent("Skills.bundle")
        let resources = bundleURL.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "test.skill-editor." + UUID().uuidString,
            "CFBundleName": "Skills", "CFBundlePackageType": "BNDL"], format: .xml, options: 0)
            .write(to: bundleURL.appendingPathComponent("Contents/Info.plist"))
        let bundle = try #require(Bundle(url: bundleURL))
        let skillRoot = try #require(bundle.resourceURL).appendingPathComponent("skills/built-in/review-notes")
        try FileManager.default.createDirectory(at: skillRoot.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: fixture.source, to: skillRoot)
        let library = SkillLibrary(workspace: fixture.workspace, bundle: bundle)
        let document = try await library.packageDocument(skillName: "review-notes", relativePath: "references/rules.md")
        #expect(!document.canEdit)
        await #expect(throws: (any Error).self) { try await library.savePackageDocument(document, content: "Forbidden write") }
        #expect(try await library.packageDocument(skillName: "review-notes", relativePath: "references/rules.md").content == "Original reference")
    }

    private struct Fixture {
        let root: URL
        let source: URL
        let workspace: SkillWorkspace
        let library: SkillLibrary

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("skill-file-editor-" + UUID().uuidString)
            source = root.appendingPathComponent("source")
            workspace = SkillWorkspace(supportRootURL: root.appendingPathComponent("support"), userSkillsRootURL: root.appendingPathComponent("skills"))
            library = SkillLibrary(workspace: workspace)
            for path in ["references", "scripts", "assets"] {
                try FileManager.default.createDirectory(at: source.appendingPathComponent(path), withIntermediateDirectories: true)
            }
            try Data("---\nname: review-notes\ndescription: Review supplied notes\n---\n\nOriginal instructions\n".utf8)
                .write(to: source.appendingPathComponent("SKILL.md"))
            try Data("Original reference".utf8).write(to: source.appendingPathComponent("references/rules.md"))
            try Data("return 7;".utf8).write(to: source.appendingPathComponent("scripts/run.js"))
            try Data([0xff, 0, 0x81]).write(to: source.appendingPathComponent("assets/pixel.bin"))
        }
    }
}
