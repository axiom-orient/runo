import Foundation
import Testing

@testable import RunoDomain
@testable import RunoSkills

@Test
func readSkillFileReturnsExactPagedSnapshotContent() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("skill-read-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let library = SkillLibrary(
        workspace: .init(
            supportRootURL: root.appendingPathComponent("Support", isDirectory: true),
            userSkillsRootURL: root.appendingPathComponent("Documents/Skills", isDirectory: true)
        )
    )
    _ = try await library.addCustomTextSkill(
        name: "paged-reference",
        description: "Reads an exact supporting reference",
        instructions: "Read assets/references/guide.md before answering.",
        requiresSecret: false,
        requiresSecretDescription: "",
        homepage: "",
        assets: ["references/guide.md": "alphaβgammaδomega"]
    )
    let runtime = SkillRuntime(
        library: library,
        scriptRunner: RecordingScriptRunner(response: SkillScriptResponse(result: "unused")),
        intentService: NoopIntentService()
    )

    let first = try await runtime.readSkillFile(
        skillName: "paged-reference",
        relativePath: "assets/references/guide.md",
        characterOffset: 0,
        maxCharacters: 6,
        callID: "read-1"
    )
    #expect(first.output["content"]?.stringValue == "alphaβ")
    #expect(first.output["nextCharacterOffset"]?.intValue == 6)
    let digest = try #require(first.output["contentSHA256"]?.stringValue)

    let second = try await runtime.readSkillFile(
        skillName: "paged-reference",
        relativePath: "assets/references/guide.md",
        characterOffset: 6,
        maxCharacters: 64,
        callID: "read-2"
    )
    #expect(second.output["content"]?.stringValue == "gammaδomega")
    #expect(second.output["nextCharacterOffset"]?.isNull == true)
    #expect(second.output["contentSHA256"]?.stringValue == digest)
}

@Test
func readSkillFileRejectsTraversalAndBinaryResources() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("skill-read-reject-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let library = SkillLibrary(
        workspace: .init(
            supportRootURL: root.appendingPathComponent("Support", isDirectory: true),
            userSkillsRootURL: root.appendingPathComponent("Documents/Skills", isDirectory: true)
        )
    )
    _ = try await library.addCustomTextSkill(
        name: "safe-reference",
        description: "Reject invalid supporting paths",
        instructions: "Read resources when needed.",
        requiresSecret: false,
        requiresSecretDescription: "",
        homepage: "",
        binaryAssets: ["images/blob.bin": Data([0, 1, 2])]
    )
    let runtime = SkillRuntime(
        library: library,
        scriptRunner: RecordingScriptRunner(response: SkillScriptResponse(result: "unused")),
        intentService: NoopIntentService()
    )

    await #expect(throws: AgentError.self) {
        _ = try await runtime.readSkillFile(
            skillName: "safe-reference",
            relativePath: "../escape.md",
            characterOffset: 0,
            maxCharacters: 64,
            callID: "traversal"
        )
    }
    await #expect(throws: AgentError.self) {
        _ = try await runtime.readSkillFile(
            skillName: "safe-reference",
            relativePath: "assets/images/blob.bin",
            characterOffset: 0,
            maxCharacters: 64,
            callID: "binary"
        )
    }
}

@Test
func recordedSkillReadsRequireMatchingRangeAndContent() throws {
    let text = "가나다👨‍👧"
    let path = "references/guide.md"
    let bytes = Data(text.utf8)
    func accepts(offset: Int, limit: Int, changes: [String: JSONValue] = [:],
                 input: [String: JSONValue] = [:]) throws -> Bool {
        let page = try SkillSupportingFileRead.make(
            relativePath: path, data: bytes, characterOffset: offset, maxCharacters: limit)
        var arguments: [String: JSONValue] = [
            "skill_name": "demo", "path": .string(path),
            "character_offset": .integer(Int64(offset)), "max_characters": .integer(Int64(limit))
        ]
        arguments.merge(input) { _, new in new }
        let call = ToolCall(id: "read", name: "read_skill_file", arguments: .object(arguments))
        var output = try #require(page.jsonValue.objectValue)
        output.merge(changes) { _, new in new }
        let message = AgentMessage(role: .tool, content: page.content,
            toolCallID: call.id, toolName: call.name, metadata: [
                "isError": false, "skillName": "demo", "relativePath": .string(path),
                "contentSHA256": try #require(output["contentSHA256"]), "output": .object(output)
            ])
        return SkillRuntime.matchesRecordedSupportingFileRead(call: call, result: message)
    }
    #expect(try accepts(offset: 0, limit: 2))
    #expect(try accepts(offset: 2, limit: 2))
    #expect(try accepts(offset: 4, limit: 2))
    #expect(try accepts(offset: 0, limit: 10))
    #expect(try !accepts(offset: 0, limit: 2, changes: ["nextCharacterOffset": 1]))
    #expect(try !accepts(offset: 0, limit: 2, changes: ["truncated": false]))
    #expect(try !accepts(offset: 2, limit: 2, changes: ["totalCharacters": .integer(.max)]))
    #expect(try !accepts(offset: 0, limit: 2, input: ["max_characters": 1]))
    #expect(try !accepts(offset: 0, limit: 10, input: ["character_offset": "0"]))
    #expect(try !accepts(offset: 0, limit: 10, changes: ["byteCount": 4]))
    #expect(try !accepts(offset: 0, limit: 10, changes: ["contentSHA256": .string(String(repeating: "0", count: 64))]))
}
