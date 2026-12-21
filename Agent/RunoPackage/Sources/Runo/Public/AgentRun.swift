import RunoDomain
import RunoExecution

/// One durable Agent advancement result.
///
/// `output` is derived from the transcript and is not a second source of truth.
public struct AgentRun: Sendable, Equatable {
    public let snapshot: SessionSnapshot

    public init(snapshot: SessionSnapshot) {
        self.snapshot = snapshot
    }

    public var sessionID: String { snapshot.sessionID }
    public var status: SessionStatus { snapshot.status }
    public var messages: [AgentMessage] { snapshot.messages }
    public var artifacts: [ArtifactRecord] { snapshot.artifacts }

    /// A known rejection of a first request with a chosen Skill may only be retried at its original model.
    public var requiresOriginalModelForRetry: Bool {
        InitialTurnRead.requiresOriginalModelForRetry(in: snapshot)
    }

    package func requireProviderTransitionAllowed() throws {
        try InitialTurnRead.requireProviderTransitionAllowed(in: snapshot)
    }

    public var output: String? {
        snapshot.currentTurnAssistantContent
    }

    package var completedAssistantReplyForValidation: AgentMessage? {
        guard status == .completed, let reply = messages.last,
              reply.role == .assistant, reply.toolCalls.isEmpty,
              ResponseContinuationController.stopAllowsFinalTextValidation(reply)
        else { return nil }
        return reply
    }
}
