import Foundation
import Synchronization
import Testing

@testable import RunoDomain
@testable import RunoSkills

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

@Test
func skillsPromptAugmentorUsesSkillPromptSource() async throws {
    let augmentor = SkillsPromptAugmentor(source: FakePromptSource())
    let prompt = try await augmentor.augmentSystemPrompt(
        PromptAugmentationRequest(sessionID: "session", basePrompt: "base", userPrompt: "hi")
    )

    #expect(prompt == "base\nskills")
}

@Test
func managedSkillDiscoveryEnforcesExactUTF8LimitAndOnePlacement() throws {
    let names = (0..<12).map { "item-\($0)" }
    let fullDescription = String(repeating: "가", count: 341) + "a"
    let header = "Available skills:\n"
    let separator = "\n\n"
    let fixedBytes = header.utf8.count + separator.utf8.count + names.count - 1
        + names.reduce(0) { $0 + "- \($1): ".utf8.count }
    let lastByteCount = SkillPromptLimits.maximumCatalogUTF8Bytes
        - fixedBytes - (names.count - 1) * fullDescription.utf8.count
    let finalDescription = String(repeating: "a", count: lastByteCount)
    let builder = SkillSystemPromptBuilder()
    let prompt = "Before\n___SKILLS___\nMiddle\n___SKILLS___\nAfter"

    func selected(last: String) -> [ManagedSkill] {
        names.enumerated().map { i, name in
            ManagedSkill(
                name: name, description: i == names.count - 1 ? last : fullDescription,
                instructions: "body not advertised", builtIn: false, selected: true,
                requiresSecret: false, requiresSecretDescription: "", homepage: "",
                group: "test", relativePath: "SKILL.md", excerpt: "",
                source: .init(kind: .imported, location: name))
        }
    }

    let accepted = try builder.buildChecked(basePrompt: prompt, selectedSkills: selected(last: finalDescription))
    let start = try #require(accepted.range(of: header))
    let end = try #require(accepted.range(of: separator + "Skill tool rules:", range: start.upperBound..<accepted.endIndex))
    let bytes = accepted[start.lowerBound..<accepted.index(end.lowerBound, offsetBy: 2)].utf8.count
    #expect(bytes == 12 * 1_024)
    #expect(accepted.components(separatedBy: header).count == 2)
    #expect(!accepted.contains("___SKILLS___"))
    #expect(accepted.contains("Before") && accepted.contains("Middle") && accepted.contains("After"))
    #expect(!accepted.contains("body not advertised"))
    #expect(throws: AgentError.budgetExceeded("Selected skill catalog exceeds the managed prompt budget of 12288 UTF-8 bytes.")) {
        _ = try builder.buildChecked(basePrompt: prompt, selectedSkills: selected(last: finalDescription + "a"))
    }
}

@Test
func skillToolPackExposesCanonicalSkillTools() async throws {
    let toolPack = SkillToolPack(runtime: FakeSkillRuntime())
    let tools = toolPack.executors().map(\.definition).sorted { $0.name < $1.name }

    #expect(tools.map(\.name) == ["load_skill", "read_skill_file", "run_intent", "run_js"])
    #expect(Set(tools.map(\.capabilityID)) == [.skills])
}

@Test
func skillToolPackExecutesRuntimeThroughToolExecutor() async throws {
    let toolPack = SkillToolPack(runtime: FakeSkillRuntime())
    let executor = try #require(toolPack.executors().first { $0.definition.name == "run_js" })

    let result = try await executor.execute(
        call: ToolCall(
            id: "call-1",
            name: "run_js",
            arguments: [
                "skill_name": "charts",
                "script_name": "index.html",
                "data": "{}",
            ]
        ),
        context: noopContext()
    )

    #expect(result.toolName == "run_js")
    #expect(result.renderedContent == "ran charts:index.html:{}")
}
