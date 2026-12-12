import Foundation
import RunoDomain
import LanguageModelCore

public struct SkillIntentHandler: Sendable {
    public typealias Closure = @Sendable (_ parameters: JSONValue, _ context: ToolExecutionContext) async throws -> ToolResult

    public let definition: ToolDefinition?
    public let executionID: UUID
    private let closure: Closure

    public init(
        definition: ToolDefinition? = nil,
        _ closure: @escaping Closure
    ) {
        self.init(executionID: UUID(), definition: definition, closure)
    }

    /// A host may persist this ID for an unchanged operation across launches.
    /// A change to the operation, account or authorization scope requires a new ID.
    public init(executionID: UUID, definition: ToolDefinition? = nil, _ closure: @escaping Closure) {
        self.executionID = executionID
        self.definition = definition
        self.closure = closure
    }

    public func execute(parameters: JSONValue, context: ToolExecutionContext) async throws -> ToolResult {
        try await closure(parameters, context)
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

    func binding(for intent: String) throws -> BoundSkillIntent {
        guard let handler = handlers[intent] else { throw AgentError.notFound("No skill intent registered for \(intent)") }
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
        try await execute(binding: binding(for: intent), parametersJSON: parametersJSON, context: context)
    }

    fileprivate func execute(binding: BoundSkillIntent, parametersJSON: String,
                             context: ToolExecutionContext) async throws -> ToolResult {
        guard let current = handlers[binding.intent],
              current.executionID == binding.handler.executionID,
              current.definition == binding.handler.definition else {
            throw AgentError.accessDenied("The approved skill intent has been removed or changed.")
        }

        let payload = parametersJSON.normalizedJSONPayload
        guard let data = payload.data(using: .utf8) else {
            throw AgentError.invalidToolCall("Intent parameters must be valid UTF-8 JSON")
        }
        let parameters = try JSONDecoder.runo().decode(JSONValue.self, from: data)
        guard parameters.objectValue != nil else {
            throw AgentError.invalidToolCall("Intent parameters must decode to a JSON object")
        }
        return try await binding.handler.execute(parameters: parameters, context: context)
    }
}

struct BoundSkillIntent: SkillIntentService {
    let router: SkillIntentRouterService
    let intent: String
    let handler: SkillIntentHandler

    func approvalIdentity() throws -> String {
        let contract = try JSONValue.encode(handler.definition).canonicalString()
        return SHA256HexDigest.digest(handler.executionID.uuidString + "\n" + contract)
    }

    func toolDefinition(for intent: String) async -> ToolDefinition? {
        self.intent == intent ? handler.definition : nil
    }

    func execute(intent: String, parametersJSON: String, context: ToolExecutionContext) async throws -> ToolResult {
        guard self.intent == intent else { throw AgentError.invalidToolCall("Skill intent changed.") }
        return try await router.execute(binding: self, parametersJSON: parametersJSON, context: context)
    }
}
