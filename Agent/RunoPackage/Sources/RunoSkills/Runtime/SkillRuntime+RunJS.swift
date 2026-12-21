import Foundation
import RunoDomain

extension SkillRuntime {
    public func runJS(
        skillName: String,
        scriptName: String,
        dataJSONString: String,
        callID: String,
        context: ToolExecutionContext
    ) async throws -> ToolResult {
        try Task.checkCancellation()
        let arguments = try SkillRunJSToolCallArguments(
            skillName: skillName, scriptName: scriptName, dataJSONString: dataJSONString)
        return try await runJS(arguments, callID: callID, context: context)
    }

    func runJS(_ arguments: SkillRunJSToolCallArguments, callID: String,
               context: ToolExecutionContext) async throws -> ToolResult {
        switch try await prepareRunJSExecution(
            skillName: arguments.skillName,
            scriptName: arguments.scriptName,
            dataJSONString: arguments.dataJSONString,
            callID: callID
        ) {
        case let .earlyReturn(result):
            return result
        case let .ready(plan):
            try Task.checkCancellation()
            let response: SkillScriptResponse
            do {
                response = try await scriptRunner.run(
                    skill: plan.skill,
                    scriptURL: plan.scriptURL,
                    readAccessURL: plan.readAccessURL,
                    inputJSON: plan.inputJSON,
                    secret: plan.secret,
                    context: context
                )
            } catch {
                // Only a classified definite failure may become a completed tool result.
                // Timeout, cancellation, and unclassified host errors leave the external
                // outcome unknown so the effect journal requires reconciliation.
                if EffectFailureClassifier.certainty(for: error) == .outcomeUnknown {
                    throw error
                }
                return resultBuilder.scriptErrorResult(
                    skill: plan.skill,
                    scriptName: plan.scriptName,
                    error: error.localizedDescription,
                    callID: callID
                )
            }
            return try await finalizeRunJSExecution(
                plan: plan,
                response: response,
                callID: callID
            )
        }
    }

    func prepareRunJSExecution(
        skillName: String,
        scriptName: String,
        dataJSONString: String,
        callID: String
    ) async throws -> RunJSPreparationOutcome {
        guard let skill = try await selectedSkill(named: skillName) else {
            return .earlyReturn(
                resultBuilder.missingSkillResult(
                    callID: callID,
                    toolName: "run_js",
                    skillName: skillName,
                    scriptName: scriptName
                )
            )
        }
        if let requiredTarget = skill.capabilityRequirements.executionTarget,
           !skill.capabilityRequirements.matchesExecutionTarget(SkillExecutionTarget.currentLocal) {
            return .earlyReturn(.text(
                callID: callID,
                toolName: "run_js",
                content: "This script requires the \(requiredTarget.rawValue) execution target.",
                isError: true,
                metadata: [
                    "errorCode": .string(ToolFailureCode.unsupported.rawValue),
                    "skillName": .string(skill.name),
                    "scriptName": .string(scriptName),
                    "requiredExecutionTarget": .string(requiredTarget.rawValue),
                ]
            ))
        }
        if let reason = skill.scriptExecutionUnavailableReason {
            return .earlyReturn(
                .text(
                    callID: callID,
                    toolName: "run_js",
                    content: reason,
                    isError: true,
                    metadata: [
                        "errorCode": .string(ToolFailureCode.unsupported.rawValue),
                        "skillName": .string(skill.name),
                        "scriptName": .string(scriptName),
                        "executionSupport": .string(skill.executionSupport.rawValue)
                    ]
                )
            )
        }

        try Task.checkCancellation()
        let secret = try await resolveSecret(
            for: skill,
            scriptName: scriptName,
            callID: callID
        )
        switch secret {
        case let .available(secretValue):
            async let scriptURL = scriptURLResolver(skill, scriptName)
            async let readAccessURL = readAccessURLResolver(skill)
            return .ready(
                RunJSExecutionPlan(
                    skill: skill,
                    scriptName: scriptName,
                    scriptURL: try await scriptURL,
                    readAccessURL: try await readAccessURL,
                    inputJSON: dataJSONString,
                    secret: secretValue
                )
            )
        case let .missing(result):
            return .earlyReturn(result)
        }
    }

    func finalizeRunJSExecution(
        plan: RunJSExecutionPlan,
        response: SkillScriptResponse,
        callID: String
    ) async throws -> ToolResult {

        if let error = response.error, !error.isEmpty {
            return resultBuilder.scriptErrorResult(
                skill: plan.skill,
                scriptName: plan.scriptName,
                error: error,
                callID: callID
            )
        }

        return try resultBuilder.scriptSuccessResult(
            skill: plan.skill,
            scriptName: plan.scriptName,
            response: response,
            resolvedWebViewURL: try await resolveWebViewURL(for: plan.skill, response: response),
            callID: callID
        )
    }

    func resolveSecret(
        for skill: ManagedSkill,
        scriptName: String,
        callID: String
    ) async throws -> RunJSSecretResolution {
        guard skill.requiresSecret else {
            return .available(nil)
        }

        let secret = try await secretReader(skill.name)
        guard let secret, !secret.isEmpty else {
            return .missing(
                resultBuilder.missingSecretResult(
                    skill: skill,
                    scriptName: scriptName,
                    callID: callID
                )
            )
        }
        return .available(secret)
    }

    func resolveReadAccessURL(for skill: ManagedSkill) async throws -> URL? {
        try await readAccessURLResolver(skill)
    }

    func resolveWebViewURL(
        for skill: ManagedSkill,
        response: SkillScriptResponse
    ) async throws -> URL? {
        guard let webview = response.webview else {
            return nil
        }
        let url = webview.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            return nil
        }
        return try await webViewURLResolver(skill, url)
    }


}

struct RunJSExecutionPlan {
    let skill: ManagedSkill
    let scriptName: String
    let scriptURL: URL
    let readAccessURL: URL?
    let inputJSON: String
    let secret: String?
}

enum RunJSPreparationOutcome {
    case ready(RunJSExecutionPlan)
    case earlyReturn(ToolResult)
}

enum RunJSSecretResolution {
    case available(String?)
    case missing(ToolResult)
}
