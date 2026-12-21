import Foundation
import Testing
import Runo
import RunoDomain
import RunoSkills
import RunoTestSupport

@Suite(.serialized)
struct SkillAgentIntegrationTests {
    @Test
    func agentCanCorrectMalformedSkillInputWithoutRunningItTwice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = SkillLibrary(workspace: SkillWorkspace(
            supportRootURL: root.appendingPathComponent("Support"),
            userSkillsRootURL: root.appendingPathComponent("Skills")), secretStore: RecordingSecretStore())
        _ = try await library.addCustomTextSkill(
            name: "demo", description: "Demo", instructions: "Use main.js.",
            requiresSecret: false, requiresSecretDescription: "", homepage: "",
            scripts: ["main.js": "window.runoRun = () => ({result: 'ok'})"])
        let runner = RecordingScriptRunner(response: SkillScriptResponse(result: "verified-result"))
        let runtime = SkillRuntime(library: library, scriptRunner: runner, intentService: NoopIntentService())
        let integration = SkillAgentIntegration(promptSource: library, runtime: runtime)
        func turn(_ id: String, _ data: String) -> ModelTurn {
            ModelTurn(content: "", toolCalls: [ToolCall(id: id, name: "run_js",
                arguments: ["skill_name": "demo", "script_name": "main.js", "data": .string(data)])])
        }
        let model = ScriptedModelClient(scriptedTurns: [
            turn("invalid", "{private-invalid"), turn("corrected", "{}"), ModelTurn(content: "done")
        ])
        let agent = try Agent(model: model, storage: .directory(root.appendingPathComponent("Session")),
                              instructions: "Use demo.", capabilities: [integration])
        let result = try await agent.run("Run demo.")
        let requests = await model.recordedRequests()
        #expect(result.status == .completed)
        #expect(requests.count == 3)
        let reports = requests.compactMap { $0.messages.last?.content }
        #expect(reports.contains { $0.contains("valid JSON") })
        #expect(!reports.contains { $0.contains("private-invalid") })
        #expect(reports.contains { $0.contains("verified-result") })
        #expect(await runner.recordedInvocations().map(\.inputJSON) == ["{}"])
    }

    @Test
    func agentReceivesSkillCatalogAndSkillToolsThroughHighLevelFacade() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("Runo-SkillAgentIntegration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let integration = SkillAgentIntegration(
            promptSource: FixedSkillPromptSource(),
            runtime: RecordingSkillRuntime()
        )
        let model = ScriptedModelClient(scriptedTurns: [
            ModelTurn(content: "ready")
        ])
        let agent = try Agent(
            model: model,
            storage: .directory(root),
            instructions: "Base agent instruction.",
            capabilities: [integration]
        )

        let result = try await agent.run("Use an appropriate skill.")
        let request = try #require(await model.recordedRequests().first)
        let systemPrompt = try #require(
            request.messages.first(where: { $0.role == .system })?.content
        )

        #expect(result.status == .completed)
        #expect(systemPrompt.contains("Base agent instruction."))
        #expect(systemPrompt.contains("Available skills: deterministic-demo"))
        #expect(Set(request.tools.map(\.name)) == Set(["load_skill", "read_skill_file", "run_js", "run_intent"]))
    }
}

private struct FixedSkillPromptSource: SkillPromptSource {
    func makeSystemPrompt(basePrompt: String) async throws -> String {
        [basePrompt, "Available skills: deterministic-demo"]
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}

private struct RecordingSkillRuntime: SkillRuntimeClient {
    func loadSkill(named skillName: String, callID: String) async throws -> ToolResult {
        .text(callID: callID, toolName: "load_skill", content: skillName)
    }

    func readSkillFile(
        skillName: String,
        relativePath: String,
        characterOffset: Int,
        maxCharacters: Int,
        callID: String
    ) async throws -> ToolResult {
        .text(
            callID: callID,
            toolName: "read_skill_file",
            content: "read \(skillName):\(relativePath):\(characterOffset):\(maxCharacters)"
        )
    }

    func runJS(
        skillName: String,
        scriptName: String,
        dataJSONString: String,
        callID: String,
        context: ToolExecutionContext
    ) async throws -> ToolResult {
        .text(callID: callID, toolName: "run_js", content: dataJSONString)
    }

    func runIntent(
        intent: String,
        parametersJSON: String,
        callID: String,
        context: ToolExecutionContext
    ) async throws -> ToolResult {
        .text(callID: callID, toolName: "run_intent", content: parametersJSON)
    }
}

/// Chooses the next call from the provider-visible observation, without access to the file.
private struct PagingModel: ModelClient {
    let providerID = "test.page-reader"

    func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        scriptedModelEvents(descriptor: nil) { try await generate(request: request) }
    }

    func generate(request: ModelRequest) async throws -> ModelTurn {
        var offset = 0
        var text = ""
        for message in request.messages where message.role == .tool {
            let wire = try message.modelVisibleContent()
            let observation = try JSONDecoder().decode(JSONValue.self, from: Data(wire.utf8))
            let page = try #require(observation["output"])
            #expect(observation["isError"] == .bool(false))
            #expect(page["characterOffset"]?.intValue == offset)
            text += try #require(page["content"]?.stringValue)
            if page["nextCharacterOffset"] == .null { return ModelTurn(content: text) }
            offset = try #require(page["nextCharacterOffset"]?.intValue)
        }
        let call = ToolCall(id: "page-\(offset)", name: "read_skill_file", arguments: [
            "skill_name": "demo", "path": "assets/guide.txt", "character_offset": .integer(Int64(offset)),
            "max_characters": 3
        ])
        return ModelTurn(content: "", toolCalls: [call])
    }
}

extension SkillAgentIntegrationTests {
    @Test
    func agentReadsUntilTheReportedEndOfAUnicodeFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = "가👨‍👧나다라마끝"
        let library = SkillLibrary(workspace: SkillWorkspace(
            supportRootURL: root.appendingPathComponent("Support"),
            userSkillsRootURL: root.appendingPathComponent("Skills")), secretStore: RecordingSecretStore())
        _ = try await library.addCustomTextSkill(
            name: "demo", description: "Demo", instructions: "Read assets/guide.txt.",
            requiresSecret: false, requiresSecretDescription: "", homepage: "",
            assets: ["guide.txt": text])
        let runtime = SkillRuntime(library: library,
            scriptRunner: RecordingScriptRunner(response: .init(result: "unused")),
            intentService: NoopIntentService())
        let agent = try Agent(model: PagingModel(), storage: .directory(root.appendingPathComponent("Session")),
            instructions: "Read the guide.", capabilities: [SkillAgentIntegration(promptSource: library, runtime: runtime)])
        let result = try await agent.run("Read the whole file.")
        #expect(result.status == .completed)
        #expect(result.messages.last?.content == text)
        let calls = result.messages.flatMap(\.toolCalls)
        let pages = result.messages.filter { $0.role == .tool }
        #expect(pages.compactMap(\.toolCallID) == ["page-0", "page-3", "page-6"])
        #expect(calls.count == pages.count)
        for (call, page) in zip(calls, pages) {
            #expect(SkillRuntime.matchesRecordedSupportingFileRead(call: call, result: page))
        }
    }
}
