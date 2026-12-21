import Foundation
import RunoDomain

extension AgentLoopToolProcessor {
    func resolveApproval(
        definition: ToolDefinition,
        call: ToolCall,
        snapshot: SessionSnapshot
    ) async throws -> ApprovalResolution {
        switch definition.approvalPolicy {
        case .automatic:
            return ApprovalResolution(snapshot: snapshot, errorMessage: nil)

        case .alwaysDeny:
            return ApprovalResolution(snapshot: snapshot, errorMessage: "Tool is disabled by policy.")

        case .requireApproval:
            if let durableDecision = try await approvalLedger.decision(
                for: call,
                definition: definition,
                sessionID: snapshot.sessionID
            ) {
                return ApprovalResolution(
                    snapshot: snapshot,
                    errorMessage: durableDecision.isApproved
                        ? nil
                        : (durableDecision.reason ?? "Tool invocation denied.")
                )
            }

            let defersToHost = approvalRouter is HostApprovalRouter
            if defersToHost, approvalLedger.store == nil {
                throw AgentError.invalidConfiguration("Approval resolution requires an EffectLedgerStore.")
            }
            let request = ApprovalRequest(
                sessionID: snapshot.sessionID,
                toolCall: call,
                definition: definition,
                createdAt: now()
            )
            let waitState = SessionWaitState.approval(
                request: request,
                createdAt: request.createdAt
            )
            let waitingReduction = try transitions.markingWaiting(waitState, in: snapshot)
            let waitingSnapshot = try await snapshotWriter.persist(
                waitingReduction,
                journalEntries: [.waitEntered(waitState)]
            )

            try Task.checkCancellation()
            if defersToHost {
                return ApprovalResolution(snapshot: waitingSnapshot, errorMessage: nil)
            }
            let decision = await approvalRouter.resolve(request: request)
            try Task.checkCancellation()

            let persistedResumedSnapshot = try await approvalLedger.persistDecision(
                decision,
                request: request,
                waiting: waitingSnapshot,
                writer: snapshotWriter
            )
            return ApprovalResolution(
                snapshot: persistedResumedSnapshot,
                errorMessage: decision.isApproved ? nil : (decision.reason ?? "Tool invocation denied.")
            )
        }
    }
}

struct ApprovalResolution: Sendable {
    let snapshot: SessionSnapshot
    let errorMessage: String?
}
