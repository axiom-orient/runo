import Foundation
import RunoDomain

struct SkillLoadToolCallArguments: Sendable {
    let skillName: String

    init(_ arguments: JSONValue) throws {
        self.skillName = try arguments.stringField("skill_name")
    }
}


struct SkillReadFileToolCallArguments: Sendable {
    let skillName: String
    let relativePath: String
    let characterOffset: Int
    let maxCharacters: Int

    init(_ arguments: JSONValue) throws {
        self.skillName = try arguments.stringField("skill_name")
        self.relativePath = try arguments.stringField("path")
        self.characterOffset = arguments["character_offset"] == nil ? 0 : try arguments.intField("character_offset")
        self.maxCharacters = arguments["max_characters"] == nil
            ? SkillSupportingFileRead.defaultCharactersPerRead : try arguments.intField("max_characters")
    }
}

struct SkillRunJSToolCallArguments: Sendable {
    let skillName: String
    let scriptName: String
    let dataJSONString: String

    init(_ arguments: JSONValue) throws {
        try self.init(
            skillName: arguments.stringField("skill_name"),
            scriptName: arguments.stringField("script_name"),
            dataJSONString: SkillJSONPayloadSupport.canonicalJSONString(forField: "data", in: arguments)
        )
    }

    init(skillName: String, scriptName: String, dataJSONString: String) throws {
        guard !skillName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !scriptName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentError.invalidToolCall("run_js requires nonempty skill_name and script_name.")
        }
        let payload = dataJSONString.normalizedJSONPayload
        do {
            _ = try JSONSerialization.jsonObject(with: Data(payload.utf8), options: .fragmentsAllowed)
        } catch {
            throw AgentError.invalidToolCall("run_js data must be valid JSON.")
        }
        self.skillName = skillName
        self.scriptName = scriptName
        self.dataJSONString = payload
    }
}

struct SkillRunIntentToolCallArguments: Sendable {
    let intent: String
    let parametersJSON: String

    init(_ arguments: JSONValue) throws {
        self.intent = try arguments.stringField("intent")
        self.parametersJSON = try SkillJSONPayloadSupport.canonicalJSONString(
            forField: "parameters",
            in: arguments,
            requireJSONObject: true
        )
    }
}
