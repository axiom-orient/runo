import Foundation
import RunoDomain
import LanguageModelCore
import RunoExecution

/// Public, provider-neutral description of a remote model invocation whose
/// outcome is unknown after interruption.
public struct AgentPendingModelInvocation: Sendable, Equatable {
    public let id: String
    public let sessionID: String
    public let providerID: String
    public let snapshotRevision: Int64
    public let request: ModelRequest
    public let createdAt: Date

    package init(_ invocation: PendingModelInvocation) {
        self.id = invocation.id
        self.sessionID = invocation.sessionID
        self.providerID = invocation.providerID
        self.snapshotRevision = invocation.snapshotRevision
        self.request = invocation.request
        self.createdAt = invocation.createdAt
    }
}

/// Application-owned resolution for an uncertain remote model invocation.
/// Runo never performs a blind retry without the explicit `.retry` decision.
public enum AgentModelInvocationResolution: Sendable, Equatable {
    case completed(ModelTurn)
    case retry(reason: String)
    case failed(String)

    package var runtimeValue: ModelInvocationRecoveryResolution {
        switch self {
        case .completed(let turn):
            .completed(turn)
        case .retry(let reason):
            .retry(reason: reason)
        case .failed(let reason):
            .failed(reason)
        }
    }
}

public enum AgentToolEffectDisposition: String, Codable, Sendable, Equatable {
    case executable
    case replayable
    case reconciliationRequired = "reconciliation_required"
    case invalid

    package init(_ value: ToolEffectRecoveryDisposition) {
        switch value {
        case .executable:
            self = .executable
        case .replayable:
            self = .replayable
        case .reconciliationRequired:
            self = .reconciliationRequired
        case .invalid:
            self = .invalid
        }
    }
}

/// One pending tool call and its durable effect receipt classification.
public struct AgentToolEffectRecoveryItem: Sendable, Equatable {
    public let call: ToolCall
    public let definition: ToolDefinition?
    public let effectRecord: EffectRecord?
    public let disposition: AgentToolEffectDisposition
    public let detail: String

    package init(_ item: ToolEffectRecoveryItem) {
        self.call = item.call
        self.definition = item.definition
        self.effectRecord = item.effectRecord
        self.disposition = AgentToolEffectDisposition(item.disposition)
        self.detail = item.detail
    }
}

/// Stable, side-effect-free inspection of pending tool work.
public struct AgentRecoveryInspection: Sendable, Equatable {
    public let snapshot: SessionSnapshot
    /// No effect dispositions are reported when `readOnlyReason` is set.
    public let pendingToolEffects: [AgentToolEffectRecoveryItem]
    public let readOnlyReason: AgentError?

    package init(_ inspection: SessionRecoveryInspection) {
        self.snapshot = inspection.snapshot
        self.pendingToolEffects = inspection.pendingToolEffects.map(AgentToolEffectRecoveryItem.init)
        self.readOnlyReason = nil
    }

    package init(ambiguousHistory snapshot: SessionSnapshot) {
        self.snapshot = snapshot
        self.pendingToolEffects = []
        self.readOnlyReason = .ambiguousToolCallHistory
    }

    public var requiresHostReconciliation: Bool {
        pendingToolEffects.contains { $0.disposition == .reconciliationRequired }
    }
}

/// Host-verified outcome for a mutating tool effect that may already have
/// occurred outside the process.
public enum AgentToolEffectResolution: Sendable, Equatable {
    case completed(ToolResult)
    case failed(String)

    package var runtimeValue: ToolEffectRecoveryResolution {
        switch self {
        case .completed(let result):
            .completed(result)
        case .failed(let reason):
            .failed(reason)
        }
    }
}


/// Package-only provider-independent recovery surface used by higher composition layers.
/// It owns no state and delegates to the same execution-module recovery readers as `Agent`.
package struct AgentRecoveryAccess: Sendable {
    private let reader: SessionRecoveryReader

    /// A completed transcript or a single approval wait carries all the information
    /// needed for display and rejection, even if the execution archive was removed.
    package static func embeddedContracts(in snapshot: SessionSnapshot) throws -> [ToolDefinition]? {
        let pending = try PendingToolCallIndex.calls(in: snapshot)
        if pending.isEmpty { return [] }
        if pending.count == 1, snapshot.waitState?.kind == .approval,
           let approval = snapshot.waitState?.approvalRequest, approval.toolCall == pending.first {
            return [approval.definition]
        }
        return nil
    }

    package init(
        storage: AgentStorage,
        contractOnlyDefinitions: [ToolDefinition] = [],
        configuration: AgentConfiguration
    ) throws {
        self.reader = try SessionRecoveryReader(
            runtimeStore: storage.store,
            executionClaimStore: storage.executionClaimStore,
            executionAuthority: storage.executionAuthority,
            toolPacks: [],
            contractOnlyDefinitions: contractOnlyDefinitions,
            configuration: configuration.recoveryRuntimeConfiguration
        )
    }

    package func pendingApproval(sessionID: String) async throws -> ApprovalRequest? {
        try await reader.pendingApprovalRequest(sessionID: sessionID)
    }

    package func rejectApproval(sessionID: String, requestID: String, decision: ApprovalDecision) async throws -> AgentRun {
        AgentRun(snapshot: try await reader.rejectApproval(sessionID: sessionID, requestID: requestID, decision: decision))
    }

    package func pendingModelInvocation(
        sessionID: String
    ) async throws -> AgentPendingModelInvocation? {
        try await reader.pendingModelInvocation(sessionID: sessionID)
            .map(AgentPendingModelInvocation.init)
    }

    package func resumeReviewed(
        sessionID: String, expectedRevision: Int64,
        confirmTarget: @escaping @Sendable () async throws -> Void,
        withAgent: @Sendable (
            SessionSnapshot, @Sendable (Agent) async throws -> SessionSnapshot
        ) async throws -> SessionSnapshot
    ) async throws -> AgentRun {
        let snapshot = try await reader.resumeReviewed(
            sessionID: sessionID, expectedRevision: expectedRevision,
            coordinator: { (agent: Agent) in agent.coordinator },
            confirmTarget: confirmTarget, withPrepared: withAgent
        )
        return AgentRun(snapshot: snapshot)
    }

    package func discoverInterruptedModelInvocation(
        sessionID: String, expectedRevision: Int64
    ) async throws -> AgentPendingModelInvocation? {
        try await reader.discoverInterruptedModelInvocation(
            sessionID: sessionID, expectedRevision: expectedRevision
        ).map(AgentPendingModelInvocation.init)
    }

    package func prepareModelInvocationRecovery(
        sessionID: String, invocationID: String, expectedRevision: Int64
    ) async throws -> AgentRun {
        AgentRun(snapshot: try await reader.prepareModelInvocationRecovery(
            sessionID: sessionID, invocationID: invocationID, expectedRevision: expectedRevision
        ))
    }

    package func inspectRecovery(snapshot: SessionSnapshot) async throws -> AgentRecoveryInspection {
        do {
            return AgentRecoveryInspection(try await reader.inspectRecovery(snapshot: snapshot))
        } catch AgentError.ambiguousToolCallHistory {
            return AgentRecoveryInspection(ambiguousHistory: snapshot)
        }
    }

    package func resolveModelInvocation(
        sessionID: String,
        invocationID: String,
        resolution: AgentModelInvocationResolution
    ) async throws -> (run: AgentRun, requiresContinuation: Bool) {
        let reconciliation = try await reader.resolveModelInvocation(
            sessionID: sessionID,
            invocationID: invocationID,
            resolution: resolution.runtimeValue
        )
        return (AgentRun(snapshot: reconciliation.snapshot), reconciliation.requiresContinuation)
    }

    package func resolveToolEffect(
        sessionID: String,
        callID: String,
        resolution: AgentToolEffectResolution
    ) async throws -> AgentRun {
        AgentRun(
            snapshot: try await reader.resolveToolEffect(
                sessionID: sessionID,
                callID: callID,
                resolution: resolution.runtimeValue
            )
        )
    }

    @discardableResult
    package func retryPendingExecutionClaimRelease(sessionID: String) async throws -> Bool {
        try await reader.retryPendingExecutionClaimRelease(sessionID: sessionID)
    }

    package func loadArtifact(sessionID: String, artifactID: String) async throws -> Data {
        try await reader.loadArtifact(sessionID: sessionID, artifactID: artifactID)
    }

    package func toolEffect(sessionID: String, callID: String) async throws -> EffectRecord? {
        try await reader.toolEffect(sessionID: sessionID, callID: callID)
    }
}
