import Foundation
import RunoDomain
import LanguageModelCore

public struct SkillIntentHandler: Sendable {
    public typealias Closure = @Sendable (_ parameters: JSONValue, _ context: ToolExecutionContext) async throws -> ToolResult

    public let definition: ToolDefinition?
    public let executionID: UUID
    public let executionTarget: SkillExecutionTarget?
    private let closure: Closure

    public init(
        definition: ToolDefinition? = nil,
        executionTarget: SkillExecutionTarget? = nil,
        _ closure: @escaping Closure
    ) {
        self.init(executionID: UUID(), definition: definition, executionTarget: executionTarget, closure)
    }

    /// A host may persist this ID for an unchanged operation across launches.
    /// A change to the operation, account or authorization scope requires a new ID.
    public init(
        executionID: UUID,
        definition: ToolDefinition? = nil,
        executionTarget: SkillExecutionTarget? = nil,
        _ closure: @escaping Closure
    ) {
        self.executionID = executionID
        self.definition = definition
        self.executionTarget = executionTarget
        self.closure = closure
    }

    public func execute(parameters: JSONValue, context: ToolExecutionContext) async throws -> ToolResult {
        try Task.checkCancellation()
        return try await closure(parameters, context)
    }
}

public actor SkillIntentRouterService: SkillIntentService {
    private var handlers: [String: SkillIntentHandler]

    public init(handlers: [String: SkillIntentHandler] = [:]) {
        self.handlers = handlers
    }

    public func register(intent: String, handler: SkillIntentHandler) {
        handlers[intent] = handler
    }

    public func unregister(intent: String) {
        handlers.removeValue(forKey: intent)
    }

    // The direct, unmanaged route only admits untagged handlers. Targeted bindings
    // require the managed scope's matching selected declaration.
    func binding(
        for intent: String,
        executionTargets: Set<SkillExecutionTarget?> = [nil]
    ) throws -> BoundSkillIntent {
        guard let handler = handlers[intent] else { throw AgentError.notFound("No skill intent registered for \(intent)") }
        guard executionTargets.contains(handler.executionTarget) else {
            throw AgentError.accessDenied("Skill intent is unavailable for this execution target.")
        }
        guard handler.definition?.approvalPolicy != .alwaysDeny else {
            throw AgentError.accessDenied("Skill intent is disabled by policy.")
        }
        return BoundSkillIntent(router: self, intent: intent, handler: handler)
    }

    public func toolDefinition(for intent: String) async -> ToolDefinition? {
        handlers[intent]?.definition
    }

    public func execute(
        intent: String,
        parametersJSON: String,
        context: ToolExecutionContext
    ) async throws -> ToolResult {
        try await execute(binding: binding(for: intent), context: context) {
            try SkillRuntime.decodeIntentParameters(parametersJSON)
        }
    }

    fileprivate func execute(
        binding: BoundSkillIntent, context: ToolExecutionContext, parameters: @Sendable () throws -> JSONValue
    ) async throws -> ToolResult {
        guard let current = handlers[binding.intent],
              current.executionID == binding.handler.executionID,
              current.definition == binding.handler.definition,
              current.executionTarget == binding.handler.executionTarget else {
            throw ToolPreflightFailure(
                code: .permissionDenied, operation: "run_intent",
                cause: "The approved skill intent has been removed or changed.")
        }

        return try await binding.handler.execute(parameters: try parameters(), context: context)
    }
}

struct BoundSkillIntent: SkillIntentService {
    let router: SkillIntentRouterService
    let intent: String
    let handler: SkillIntentHandler

    func approvalIdentity() throws -> String {
        let contract = try JSONValue.encode(handler.definition).canonicalString()
        let target = handler.executionTarget.map { "\nexecution-target:" + $0.rawValue } ?? ""
        return SHA256HexDigest.digest(handler.executionID.uuidString + "\n" + contract + target)
    }

    func toolDefinition(for intent: String) async -> ToolDefinition? {
        self.intent == intent ? handler.definition : nil
    }

    func execute(intent: String, parametersJSON: String, context: ToolExecutionContext) async throws -> ToolResult {
        guard self.intent == intent else { throw AgentError.invalidToolCall("Skill intent changed.") }
        return try await router.execute(binding: self, context: context) {
            try SkillRuntime.decodeIntentParameters(parametersJSON)
        }
    }

    func execute(parameters: JSONValue, context: ToolExecutionContext) async throws -> ToolResult {
        try await router.execute(binding: self, context: context) { parameters }
    }
}
