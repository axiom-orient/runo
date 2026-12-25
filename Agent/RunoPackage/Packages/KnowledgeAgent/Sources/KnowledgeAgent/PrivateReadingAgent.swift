import CitationTool
import Foundation
import LanguageModelCore
import LanguageModelRuntime
import Runo
import RunoDomain
import RunoManager

/// The application owns the store, the approval surface and model connector.
/// Prepare uses the loaded model by reference. It never creates an agent record.
public actor PrivateReadingAgent {
    public typealias CheckGrant = @Sendable (AgentMemoryBinding, String) async throws -> Void

    private let manager: AgentManager
    public nonisolated let provider: ModelProviderSelection
    public nonisolated let binding: AgentMemoryBinding
    public nonisolated let evidenceKey: String
    private let definition: ToolDefinition
    private let checkGrant: CheckGrant
    private var busy = false
    private var pending: ApprovalRequest?
    public private(set) var lastSessionID: String?

    public init(tool: CitationTool, local: any ModelProviderConnector,
                store: AgentDataStore, checkGrant: @escaping CheckGrant) async throws {
        let tools = tool.executors()
        guard tools.count == 1, let expected = tools.first?.definition,
              expected.isReadOnly, expected.approvalPolicy == .requireApproval else {
            throw AgentError.invalidConfiguration("Expected one approved read.")
        }
        try await checkGrant(tool.binding, tool.evidenceKey)
        try Task.checkCancellation()
        guard local.descriptor.kind == .onDevice, try await local.availability() == .available else {
            throw ModelGenerationFailure(.policyViolation, "An available on-device connector is required.")
        }
        let catalogue = try await local.models()
        guard catalogue.count == 1,
              let selected = catalogue.first, selected.providerID == local.descriptor.id,
              selected.capabilities.contains(.toolCalls) else {
            throw ModelGenerationFailure(.policyViolation, "A single on-device tool model is required.")
        }
        try Task.checkCancellation()
        self.binding = tool.binding
        self.evidenceKey = tool.evidenceKey
        self.definition = expected
        self.checkGrant = checkGrant
        self.provider = try ModelProviderSelection(providerID: local.descriptor.id, modelID: selected.id)
        self.manager = AgentManager(
            dataStore: store, providers: try ModelProviderRegistry([local]),
            toolPacks: [tool], approval: .deferToHost)
    }

    /// Explicit write for a new identity only. Callers reopening an existing
    /// record use existing() instead. Do not automatically retry creation.
    public func create(name: String, response: AgentResponseConfiguration = .standard)
        async throws -> AgentDefinition {
        try begin()
        defer { busy = false }
        try await checkCurrentGrant()
        guard response.conversationMode == binding.mode else {
            throw AgentError.invalidConfiguration("The conversation mode changed.")
        }
        _ = try await manager.createAgent(
            id: binding.agentID, name: name, provider: provider,
            knowledgeOwnership: .externalKnowledgeBase, response: response,
            allowsAutomaticProviderSelection: false)
        return try await existing()
    }

    /// Validate persisted policy without changing it. Runo additionally checks
    /// the private tool scope on the pinned conversation before each run.
    public func existing() async throws -> AgentDefinition {
        try await checkCurrentGrant()
        let agent = try await manager.definition(agentID: binding.agentID)
        let response = try await manager.responseConfiguration(agentID: binding.agentID)
        guard agent.knowledgeOwnership == .externalKnowledgeBase,
              !agent.allowsAutomaticProviderSelection, agent.provider == provider,
              response.conversationMode == binding.mode else {
            throw AgentError.invalidConfiguration("The persisted agent and current scope differ.")
        }
        let available = try await manager.availableTools(agentID: binding.agentID)
        guard available == [definition] else {
            throw AgentError.invalidConfiguration("The reading workspace must have no additional tools or selected skills.")
        }
        try await checkCurrentGrant()
        return agent
    }

    /// Use a fresh session. Never adopt a historical prompt or a pinned Skill
    /// catalog supplied by a different client. Persist the returned ID for recovery.
    public func ask(_ input: String) async throws -> AgentRun {
        try begin()
        defer { busy = false }
        guard !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AgentError.invalidConfiguration("A question is required.")
        }
        _ = try await existing()
        let id = UUID().uuidString.lowercased()
        lastSessionID = id
        let run = try await manager.run(agentID: binding.agentID, input: input,
                                        expectedProvider: provider, sessionID: id)
        return try await present(run, for: id)
    }

    /// Restore only an outstanding approval. Reading the snapshot never resumes a model or replays a tool.
    public func recoverApproval(sessionID: String) async throws -> ApprovalRequest {
        try begin()
        defer { busy = false }
        _ = try await existing()
        let snapshot = try await manager.session(agentID: binding.agentID, id: sessionID)
        guard snapshot.providerID == provider.providerID, snapshot.modelID == provider.modelID,
              snapshot.waitState?.kind == .approval else {
            throw AgentError.invalidConfiguration("This reading has no matching approval.")
        }
        _ = try await present(AgentRun(snapshot: snapshot), for: sessionID)
        guard let pending else { throw AgentError.invalidConfiguration("Approval missing.") }
        lastSessionID = sessionID
        return pending
    }

    /// Each pending request must be shown with its actual selected document.
    /// Approval is single-use and tied to the latest session of this actor.
    public func decide(_ request: ApprovalRequest, approved: Bool) async throws -> AgentRun {
        guard !busy, let stored = pending, request == stored, stored.sessionID == lastSessionID else {
            throw AgentError.invalidConfiguration("The approval is no longer current.")
        }
        busy = true
        defer { busy = false }
        if approved { _ = try await existing() }
        else { try await checkCurrentGrant() }
        pending = nil
        let result = try await manager.resolveApproval(
            agentID: binding.agentID, sessionID: stored.sessionID, requestID: stored.id,
            decision: approved ? .approved(reason: nil) : .denied(reason: nil),
            continueRunning: approved)
        return try await present(result, for: stored.sessionID)
    }

    private func checkCurrentGrant() async throws {
        try Task.checkCancellation()
        try await checkGrant(binding, evidenceKey)
        try Task.checkCancellation()
    }

    private func begin() throws {
        guard !busy, pending == nil else {
            throw AgentError.invalidConfiguration("A read or approval is already pending.")
        }
        busy = true
    }

    private func present(_ run: AgentRun, for sessionID: String) async throws -> AgentRun {
        guard run.sessionID == sessionID,
              run.snapshot.metadata[ToolDefinition.privateKnowledgeScopeKey] ==
                definition.metadata[ToolDefinition.privateKnowledgeScopeKey] else {
            throw AgentError.invalidConfiguration("Unexpected reading session.")
        }
        let waiting = run.snapshot.waitState
        if waiting?.kind == .approval || waiting?.approvalRequest != nil {
            guard waiting?.kind == .approval, let request = waiting?.approvalRequest,
                  request.sessionID == sessionID, request.definition == definition,
                  request.toolCall.name == definition.name,
                  request.toolCall.arguments == .object([:]) else {
                throw AgentError.invalidConfiguration("Unexpected reading request.")
            }
        }
        try await checkCurrentGrant()
        pending = waiting?.approvalRequest
        return run
    }
}
