import RunoDomain
import RunoExecution

extension Agent {
    /// The facade is already composed with the target runtime; the kernel commits the checked transition.
    public func transitionProvider(sessionID: String, providerID: String, modelID: String,
        requestedModelID: String?, identity: AgentCommandIdentity) async throws -> AgentCommandReceipt {
        try await coordinator.transitionProvider(sessionID: sessionID, providerID: providerID, modelID: modelID,
            requestedModelID: requestedModelID, identity: identity)
    }
}
