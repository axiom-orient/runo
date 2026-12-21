import Foundation
import RunoDomain

struct PendingToolCallRecovery: Sendable {
    enum Step: Sendable {
        case dispatch(ToolCall)
        case replay(ToolCall, ToolDefinition, AgentMessage, [ArtifactRecord])
    }

    let toolProcessor: AgentLoopToolProcessor

    /// Admit saved calls before the failure handler can synthesize interrupted results.
    /// Only a validated tool receipt can supply a result for a rejected origin.
    func plan(in snapshot: SessionSnapshot) async throws -> [Step] {
        var steps: [Step] = []
        for pending in try PendingToolCallIndex.entries(in: snapshot) {
            let call = pending.call
            guard let rejection = pending.rejection else {
                steps.append(.dispatch(call))
                continue
            }
            guard let definition = toolProcessor.registry.definition(named: call.name) else {
                throw AgentError.invariantViolation(rejection.detail)
            }
            switch try await toolProcessor.effectLedger.decision(
                for: call, definition: definition, sessionID: snapshot.sessionID
            ) {
            case .execute:
                throw AgentError.invariantViolation(rejection.detail)
            case .block(_, let message):
                throw AgentError.invariantViolation(message)
            case .replay(let message, let artifacts):
                steps.append(.replay(call, definition, message, artifacts))
            }
        }
        return steps
    }

    func recoverPendingToolCalls(
        _ steps: [Step],
        in snapshot: SessionSnapshot,
        context: ToolExecutionContext
    ) async throws -> SessionSnapshot {
        var updatedSnapshot = snapshot
        for step in steps {
            switch step {
            case .dispatch(let call):
                updatedSnapshot = try await toolProcessor.process(
                    call, snapshot: updatedSnapshot, context: context
                )
            case .replay(let call, let definition, let message, let artifacts):
                updatedSnapshot = try await toolProcessor.replay(
                    call, definition: definition, message: message, artifacts: artifacts,
                    snapshot: updatedSnapshot
                )
            }
            if updatedSnapshot.status == .waiting { return updatedSnapshot }
        }
        return updatedSnapshot
    }
}
