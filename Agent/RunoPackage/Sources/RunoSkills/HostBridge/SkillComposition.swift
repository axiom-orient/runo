import Foundation
import RunoDomain

public protocol SkillPromptSource: Sendable {
    func makeSystemPrompt(basePrompt: String) async throws -> String
}

public protocol SkillRuntimeClient: Sendable {
    func loadSkill(named skillName: String, callID: String) async throws -> ToolResult
    func readSkillFile(
        skillName: String,
        relativePath: String,
        characterOffset: Int,
        maxCharacters: Int,
        callID: String
    ) async throws -> ToolResult
    func runJS(
        skillName: String,
        scriptName: String,
        dataJSONString: String,
        callID: String,
        context: ToolExecutionContext
    ) async throws -> ToolResult
    func runIntent(
        intent: String,
        parametersJSON: String,
        callID: String,
        context: ToolExecutionContext
    ) async throws -> ToolResult
}

extension SkillLibrary: SkillPromptSource {}

public struct SkillsPromptAugmentor: PromptAugmentor {
    private let source: any SkillPromptSource
    private let managedToolNames: Set<String>?
    private let preparedHostFacts: String?

    public init(source: any SkillPromptSource) {
        self.source = source
        self.managedToolNames = nil
        self.preparedHostFacts = nil
    }

    init(snapshot: SkillExecutionSnapshot, scope: ManagedSkillToolScope) {
        self.source = snapshot
        self.managedToolNames = Set(SkillToolPack.contractDefinitions(for: scope).map(\.name))
        self.preparedHostFacts = scope.preparedHostFacts
    }

    public func augmentSystemPrompt(_ request: PromptAugmentationRequest) async throws -> String? {
        let basePrompt = request.normalizedBasePrompt
        let prompt: String
        if let snapshot = source as? SkillExecutionSnapshot, let managedToolNames {
            prompt = try snapshot.systemPrompt(basePrompt: basePrompt, availableTools: managedToolNames)
        } else {
            prompt = try await source.makeSystemPrompt(basePrompt: basePrompt)
        }
        // This is session-start prompt assembly, not a per-turn override. The
        // persisted prompt is reused on resume, keeping an interrupted request's identity.
        let normalized = [prompt, preparedHostFacts].compactMap { $0 }.joined(separator: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? nil : normalized
    }
}

/// Managed registration is derived once from the frozen selection and the
/// concrete host. Catalogs, prompt tools, and executors use this same scope.
package struct ManagedSkillToolScope: Sendable {
    struct Intent: Sendable {
        let target: SkillExecutionTarget?
        let bindingIdentity: String
    }

    let hasDocuments: Bool
    let scripts: [String: Set<String>]
    let intents: [String: Intent]
    let preparedHostFacts: String?

    package static func make(
        snapshot: SkillExecutionSnapshot,
        scriptRunner: any SkillScriptRunner,
        intentService: any SkillIntentService,
        executionTarget: SkillExecutionTarget? = SkillExecutionTarget.currentLocal
    ) async throws -> Self {
        try Task.checkCancellation()
        let eligibleSkills = snapshot.selectedSkills.filter {
            $0.capabilityRequirements.matchesExecutionTarget(executionTarget)
        }
        var scripts: [String: Set<String>] = [:]
        for skill in eligibleSkills where skill.isExecutionAvailable && !skill.requiresExplicitHostPolicy {
            let supported = await scriptRunner.supportsManagedScriptExecution(for: skill)
            try Task.checkCancellation()
            guard supported else { continue }
            // The frozen package declares runnable entry points through its
            // scripts directory, not through arbitrary text in SKILL.md.
            let files = try snapshot.supportingFiles(for: skill, maxPreviewFiles: 0)
            let entries = files.map(\.relativePath).filter {
                $0.hasPrefix("scripts/") && ["html", "htm", "js"].contains(($0 as NSString).pathExtension.lowercased())
            }.map { String($0.dropFirst("scripts/".count)) }
            if !entries.isEmpty { scripts[skill.name] = Set(entries) }
        }

        var intents: [String: Intent] = [:]
        if let router = intentService as? SkillIntentRouterService {
            var declarations: [String: Set<SkillExecutionTarget?>] = [:]
            for skill in eligibleSkills {
                let requirements = skill.capabilityRequirements
                for intent in requirements.hostIntents.union(requirements.bridgeIntents) {
                    declarations[intent, default: []].insert(requirements.executionTarget)
                }
            }
            for intent in declarations.keys.sorted() {
                guard let targets = declarations[intent] else { continue }
                let binding: BoundSkillIntent
                do {
                    binding = try await router.binding(for: intent, executionTargets: targets)
                } catch AgentError.notFound, AgentError.accessDenied {
                    try Task.checkCancellation()
                    continue
                }
                try Task.checkCancellation()
                guard binding.handler.definition != nil else { continue }
                intents[intent] = Intent(target: binding.handler.executionTarget,
                                         bindingIdentity: try binding.approvalIdentity())
            }
        }
        let referenceOnly = snapshot.selectedSkills.filter(\.selected).compactMap { skill -> String? in
            guard let required = skill.capabilityRequirements.executionTarget,
                  !skill.capabilityRequirements.matchesExecutionTarget(executionTarget) else { return nil }
            return "\(skill.name) (requires \(required.rawValue))"
        }.sorted()
        let hostAvailability = referenceOnly.isEmpty ? nil : """
            Managed Skill host availability at session start:
            Execution target at session start: \(executionTarget?.rawValue ?? "unavailable").
            Reference only under that scope: \(referenceOnly.joined(separator: ", ")).
            """
        return Self(hasDocuments: !snapshot.selectedSkills.isEmpty, scripts: scripts, intents: intents,
                    preparedHostFacts: hostAvailability)
    }
}

public struct SkillToolPack: ToolPack {
    public let packID = "toolpack.skills"
    private let runtime: any SkillRuntimeClient
    private let scope: ManagedSkillToolScope?

    private enum Operation {
        case load, read, script, intent
    }

    package static func contractDefinitions(for scope: ManagedSkillToolScope) -> [ToolDefinition] {
        catalog(scope).map { $0.1 }
    }

    private static func catalog(_ scope: ManagedSkillToolScope?) -> [(Operation, ToolDefinition)] {
        guard scope?.hasDocuments != false else { return [] }
        var tools: [(Operation, ToolDefinition)] = [
            (.load, loadSkillDefinition), (.read, readSkillFileDefinition)
        ]
        if scope?.scripts.isEmpty != true {
            tools.append((.script, runJSDefinition(skillNames: scope.map { $0.scripts.keys.sorted() })))
        }
        if scope?.intents.isEmpty != true {
            tools.append((.intent, runIntentDefinition(intents: scope?.intents.mapValues(\.bindingIdentity))))
        }
        return tools
    }

    public init(runtime: any SkillRuntimeClient) {
        self.runtime = runtime
        self.scope = nil
    }

    package init(runtime: SkillRuntime, scope: ManagedSkillToolScope) {
        self.runtime = runtime
        self.scope = scope
    }

    public func executors() -> [any ToolExecutor] {
        Self.catalog(scope).map { operation, definition in
            switch operation {
            case .load:
                return ClosureToolExecutor(definition: definition) { call, _ in
                    let arguments = try SkillLoadToolCallArguments(call.arguments)
                    return try await runtime.loadSkill(named: arguments.skillName, callID: call.id)
                }
            case .read:
                return ClosureToolExecutor(definition: definition) { call, _ in
                    let arguments = try SkillReadFileToolCallArguments(call.arguments)
                    return try await runtime.readSkillFile(
                        skillName: arguments.skillName, relativePath: arguments.relativePath,
                        characterOffset: arguments.characterOffset, maxCharacters: arguments.maxCharacters,
                        callID: call.id
                    )
                }
            case .script:
                return ClosureToolExecutor(definition: definition) { call, context in
                    let arguments = try SkillRunJSToolCallArguments(call.arguments)
                    if let scope {
                        guard scope.scripts[arguments.skillName]?.contains(arguments.scriptName) == true,
                              let live = runtime as? SkillRuntime,
                              let skill = try await live.selectedSkill(named: arguments.skillName),
                              await live.scriptRunner.supportsManagedScriptExecution(for: skill)
                        else { throw AgentError.accessDenied("This managed skill script is not available.") }
                    }
                    try Task.checkCancellation()
                    if let live = runtime as? SkillRuntime {
                        return try await live.runJS(arguments, callID: call.id, context: context)
                    }
                    return try await runtime.runJS(
                        skillName: arguments.skillName, scriptName: arguments.scriptName,
                        dataJSONString: arguments.dataJSONString, callID: call.id, context: context
                    )
                }
            case .intent:
                return IntentExecutor(definition: definition, runtime: runtime, scope: scope)
            }
        }
    }

    private struct IntentExecutor: ApprovalBindingExecutor {
        let definition: ToolDefinition
        let runtime: any SkillRuntimeClient
        let scope: ManagedSkillToolScope?

        func execute(call: ToolCall, context: ToolExecutionContext) async throws -> ToolResult {
            try Task.checkCancellation()
            if scope != nil {
                let bound = try await bindForApproval(call)
                return try await bound.execute(call: call, context: context)
            }
            let args = try SkillRunIntentToolCallArguments(call.arguments)
            return try await runtime.runIntent(intent: args.intent, parametersJSON: args.parametersJSON,
                                               callID: call.id, context: context)
        }

        func bindForApproval(_ call: ToolCall) async throws -> ClosureToolExecutor {
            guard let live = runtime as? SkillRuntime, let router = live.intentService as? SkillIntentRouterService else {
                guard scope == nil else { throw AgentError.accessDenied("The managed skill intent has no bound owner.") }
                return ClosureToolExecutor(definition: definition) { call, context in
                    try await self.execute(call: call, context: context)
                }
            }
            let args = try SkillRunIntentToolCallArguments(call.arguments)
            let approved = scope?.intents[args.intent]
            guard scope == nil || approved != nil else {
                throw AgentError.accessDenied("The managed skill intent is disabled or changed.")
            }
            let binding = try await router.binding(for: args.intent, executionTargets: [approved?.target])
            let identity = try binding.approvalIdentity()
            if let approved, approved.bindingIdentity != identity {
                throw AgentError.accessDenied("The managed skill intent is disabled or changed.")
            }
            let prepared = try PreparedSkillIntent(binding: binding, parametersJSON: args.parametersJSON)
            var metadata = definition.metadata
            metadata["skillIntentBinding"] = .string(identity)
            let reviewed = ToolDefinition(
                name: definition.name, description: definition.description, capabilityID: definition.capabilityID,
                inputSchema: definition.inputSchema, approvalPolicy: definition.approvalPolicy,
                effect: definition.effect, metadata: metadata)
            return ClosureToolExecutor(definition: reviewed) { invocation, context in
                guard invocation == call else { throw AgentError.invalidToolCall("Skill intent call changed.") }
                return try await live.runIntent(prepared, callID: invocation.id, context: context)
            }
        }
    }

    private static var loadSkillDefinition: ToolDefinition {
        ToolDefinition(
            name: "load_skill",
            description: "Load a selected skill and return the exact SKILL.md instructions so the model can follow them before the next call.",
            capabilityID: .skills,
            inputSchema: ToolSchema.object(
                properties: [
                    "skill_name": ToolSchema.string(description: "The exact skill name to load.", minLength: 1)
                ],
                required: ["skill_name"]
            ),
            approvalPolicy: .automatic,
            effect: .readOnly
        )
    }

    private static var readSkillFileDefinition: ToolDefinition {
        ToolDefinition(
            name: "read_skill_file",
            description: "Read a text supporting file from a selected Skill's immutable execution snapshot. Continue with nextCharacterOffset when truncated.",
            capabilityID: .skills,
            inputSchema: ToolSchema.object(
                properties: [
                    "skill_name": ToolSchema.string(description: "Exact selected Skill name.", minLength: 1),
                    "path": ToolSchema.string(description: "Supporting-file path returned by load_skill, such as references/guide.md.", minLength: 1, maxLength: 1_024),
                    "character_offset": ToolSchema.integer(description: "Character offset to start from. Defaults to 0.", minimum: 0),
                    "max_characters": ToolSchema.integer(description: "Maximum characters to return. Defaults to \(SkillSupportingFileRead.defaultCharactersPerRead).", minimum: 1, maximum: SkillSupportingFileRead.maximumCharactersPerRead),
                ],
                required: ["skill_name", "path"]
            ),
            approvalPolicy: .automatic,
            effect: .readOnly
        )
    }

    private static func runJSDefinition(skillNames: [String]?) -> ToolDefinition {
        ToolDefinition(
            name: "run_js",
            description: "Run an HTML or JS-backed skill script. Use 'index.html' when the skill instructions do not specify a different script.",
            capabilityID: .skills,
            inputSchema: ToolSchema.object(
                properties: [
                    "skill_name": ToolSchema.string(description: "The name of the loaded skill.", enum: skillNames, minLength: 1),
                    "script_name": ToolSchema.string(description: "The script entrypoint, such as index.html or get_genres.html.", minLength: 1),
                    "data": SkillJSONPayloadSupport.anyJSONSchema(
                        description: "The skill payload as an encoded JSON string. Omit when no payload is required."
                    )
                ],
                required: ["skill_name", "script_name"]
            ),
            approvalPolicy: .automatic,
            effect: .readOnly
        )
    }

    private static func runIntentDefinition(intents: [String: String]?) -> ToolDefinition {
        ToolDefinition(
            name: "run_intent",
            description: "Execute a skill-owned native intent surface. This is for explicit app actions that can mutate state or leave the chat context.",
            capabilityID: .skills,
            inputSchema: ToolSchema.object(
                properties: [
                    "intent": ToolSchema.string(description: "The exact intent name.", enum: intents.map { $0.keys.sorted() }, minLength: 1),
                    "parameters": SkillJSONPayloadSupport.objectOrJSONStringSchema(
                        description: "The intent parameters as an encoded JSON object string. Omit when no parameters are required."
                    )
                ],
                required: ["intent"]
            ),
            approvalPolicy: .requireApproval,
            effect: .mutation,
            metadata: intents.map { ["managedSkillIntentBindings": .object($0.mapValues(JSONValue.string))] } ?? [:]
        )
    }
}
