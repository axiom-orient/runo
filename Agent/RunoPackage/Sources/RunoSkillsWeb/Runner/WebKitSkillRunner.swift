import RunoDomain
import RunoSkills
import Foundation

#if canImport(WebKit)
import WebKit

@MainActor
public final class WebKitSkillRunner: NSObject, SkillScriptRunner {
    private let policy: WebKitSkillRunnerPolicy

    public init(policy: WebKitSkillRunnerPolicy = .localPure) {
        self.policy = policy
    }

    public func supportsManagedScriptExecution(for skill: ManagedSkill) async -> Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return false }
        #endif
        return restrictions(for: skill, hasSecret: false).isEmpty
    }

    private func restrictions(for skill: ManagedSkill, hasSecret: Bool) -> [String] {
        var blocked = policy.unsupportedCapabilities(
            for: skill.capabilityRequirements, exposesSecret: skill.requiresSecret || hasSecret
        )
        if !skill.selected || !skill.isExecutionAvailable { blocked.append("reference-only") }
        if !skill.capabilityRequirements.matchesExecutionTarget(.currentLocal) {
            blocked.append("execution-target")
        }
        return blocked
    }

    public func run(
        skill: ManagedSkill,
        scriptURL: URL,
        readAccessURL: URL?,
        inputJSON: String,
        secret: String?,
        context: ToolExecutionContext
    ) async throws -> SkillScriptResponse {
        let unsupported = restrictions(for: skill, hasSecret: secret?.isEmpty == false)
        guard unsupported.isEmpty else {
            throw WebKitSkillRunnerError.policyViolation(
                "skill \(skill.name) requires capabilities outside local run_js: "
                    + unsupported.joined(separator: ", ")
            )
        }

        let inputSize = Data(inputJSON.utf8).count
        guard inputSize <= policy.maxInputBytes else {
            throw WebKitSkillRunnerError.inputTooLarge(
                inputSize,
                limit: policy.maxInputBytes
            )
        }

        let rawResult = try await WebKitExecutor.execute(
            scriptURL: scriptURL,
            readAccessURL: readAccessURL,
            inputJSON: inputJSON,
            policy: policy
        )
        let outputSize = Data(rawResult.utf8).count
        guard outputSize <= policy.maxOutputBytes else {
            throw WebKitSkillRunnerError.outputTooLarge(
                outputSize,
                limit: policy.maxOutputBytes
            )
        }
        guard let response = try? JSONDecoder().decode(
            SkillScriptResponse.self,
            from: Data(rawResult.utf8)
        ) else {
            throw WebKitSkillRunnerError.invalidJSON
        }
        return response
    }
}
#endif
