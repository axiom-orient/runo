import Foundation
import RunoDomain

extension SkillRuntime {
    public func runIntent(
        intent: String,
        parametersJSON: String,
        callID: String,
        context: ToolExecutionContext
    ) async throws -> ToolResult {
        if let router = intentService as? SkillIntentRouterService {
            let binding = try await router.binding(for: intent)
            return try await runIntent(intent: intent, parametersJSON: parametersJSON, callID: callID,
                                       context: context, using: binding)
        }
        return try await runIntent(intent: intent, parametersJSON: parametersJSON, callID: callID,
                                   context: context, using: intentService)
    }

    func runIntent(intent: String, parametersJSON: String, callID: String, context: ToolExecutionContext,
                   using intentService: any SkillIntentService) async throws -> ToolResult {
        let parameters = try Self.decodeIntentParameters(parametersJSON)
        let definition = await intentService.toolDefinition(for: intent)
        let binding = intentService as? BoundSkillIntent
        try await requireIntentAuthority(intent, definition: definition, target: binding?.handler.executionTarget)
        if let definition {
            try SkillIntentToolSchemaValidator().validate(parameters: parameters, against: definition)
        }

        let result: ToolResult
        if let binding {
            guard binding.intent == intent else { throw AgentError.invalidToolCall("Skill intent changed.") }
            result = try await binding.execute(parameters: parameters, context: context)
        } else {
            try Task.checkCancellation()
            result = try await intentService.execute(
                intent: intent, parametersJSON: try parameters.canonicalString(), context: context)
        }
        return intentToolResult(result, intent: intent, definition: definition, callID: callID)
    }

    func runIntent(_ prepared: PreparedSkillIntent, callID: String, context: ToolExecutionContext) async throws -> ToolResult {
        let binding = prepared.binding
        let definition = binding.handler.definition
        try await requireIntentAuthority(binding.intent, definition: definition, target: binding.handler.executionTarget)
        let result = try await binding.execute(parameters: prepared.parameters, context: context)
        return intentToolResult(result, intent: binding.intent, definition: definition, callID: callID)
    }

    private func requireIntentAuthority(
        _ intent: String, definition: ToolDefinition?, target: SkillExecutionTarget?
    ) async throws {
        guard definition?.approvalPolicy != .alwaysDeny else {
            throw AgentError.accessDenied("Skill intent is disabled by policy.")
        }
        let requiresSelectedSkill = definition?.metadata["requiresSelectedSkill"]?.boolValue == true
        if target == nil || requiresSelectedSkill {
            let declaring: [SkillCapabilityRequirements]
            do {
                declaring = try await selectedSkillsLoader().map(\.capabilityRequirements).filter {
                    $0.hostIntents.contains(intent) || $0.bridgeIntents.contains(intent)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw ToolPreflightFailure(
                    code: .temporaryFailure, operation: "run_intent",
                    cause: "Selected skill declarations could not be checked before execution."
                )
            }
            let matches = declaring.contains { $0.executionTarget == target }
            // An explicit, untagged app operation remains usable without a Skill.
            // A selected Skill that only declares this intent for a target cannot
            // use an untagged or generic handler as a substitute.
            if target == nil, !declaring.isEmpty, !matches {
                throw ToolPreflightFailure(
                    code: .permissionDenied, operation: "run_intent",
                    cause: "A targeted skill intent requires a managed handler with the same execution target."
                )
            }
            if requiresSelectedSkill, !matches {
                throw AgentError.accessDenied("Skill intent is not authorized by a selected skill: \(intent)")
            }
        }
    }

    private func intentToolResult(
        _ result: ToolResult, intent: String, definition: ToolDefinition?, callID: String
    ) -> ToolResult {
        var metadata = result.metadata
        metadata["intentName"] = .string(intent)
        if let definition {
            metadata["intentCapabilityID"] = .string(definition.capabilityID.rawValue)
            metadata["intentEffect"] = .string(definition.effect.rawValue)
            metadata["intentApprovalPolicy"] = .string(definition.approvalPolicy.rawValue)
        }

        return result
            .applying(.identityChanged(callID: callID, toolName: "run_intent"))
            .applying(.metadataChanged(metadata))
    }

    static func decodeIntentParameters(_ parametersJSON: String) throws -> JSONValue {
        let payload = parametersJSON.normalizedJSONPayload
        guard let data = payload.data(using: .utf8) else {
            throw AgentError.invalidToolCall("Intent parameters must be valid UTF-8 JSON")
        }
        let parameters = try JSONDecoder.runo().decode(JSONValue.self, from: data)
        guard parameters.objectValue != nil else {
            throw AgentError.invalidToolCall("Intent parameters must decode to a JSON object")
        }
        return parameters
    }
}


/// The handler and its validated arguments are one immutable execution input.
struct PreparedSkillIntent: Sendable {
    let binding: BoundSkillIntent
    let parameters: JSONValue

    init(binding: BoundSkillIntent, parametersJSON: String) throws {
        self.binding = binding
        do {
            let decoded = try SkillRuntime.decodeIntentParameters(parametersJSON)
            if let definition = binding.handler.definition {
                try SkillIntentToolSchemaValidator().validate(parameters: decoded, against: definition)
            }
            self.parameters = decoded
        } catch AgentError.invalidToolCall(let cause) {
            throw ToolPreflightFailure(code: .invalidInput, operation: "run_intent", cause: cause)
        } catch is DecodingError {
            throw ToolPreflightFailure(
                code: .invalidInput, operation: "run_intent", cause: "Intent parameters must be valid JSON.")
        }
    }
}
