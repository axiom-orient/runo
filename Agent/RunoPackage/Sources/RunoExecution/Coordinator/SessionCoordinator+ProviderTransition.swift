import Foundation
import RunoDomain
import LanguageModelCore
import LanguageModelRuntime

extension SessionCoordinator {
    /// Rebinds only a terminal, settled conversation. No model or tool invocation is dispatched.
    public func transitionProvider(sessionID: String, providerID: String, modelID: String,
        requestedModelID: String?, identity: AgentCommandIdentity) async throws -> AgentCommandReceipt {
        try validateCommand(identity)
        return try await withSessionExecution(sessionID: sessionID) {
            let snapshot = try await loadAdmissionCheckedSnapshot(sessionID: sessionID)
            let key = AgentCommandIdentity.providerTransitionMetadataKey
            var transitions = snapshot.metadata[key]?.objectValue ?? [:]
            if let old = transitions[identity.operationID]?.objectValue {
                try resourceValidator.validate(snapshot: snapshot)
                guard old["expectedRevision"] == .integer(identity.expectedRevision),
                      old["providerID"] == .string(providerID),
                      old["requestedModelID"] == (requestedModelID.map(JSONValue.string) ?? .null),
                      case .integer(let revision)? = old["revision"] else {
                    throw AgentError.invariantViolation("Provider transition identity was reused with a different intent.")
                }
                return AgentCommandReceipt(operationID: identity.operationID, sessionID: sessionID, revision: revision)
            }
            try await snapshotWriter.registerLoadedSnapshotForAdvancement(snapshot)
            try validate(identity, for: snapshot)
            guard snapshot.permitsProviderTransition, snapshot.waitState == nil else {
                throw AgentError.invariantViolation("Only a completed conversation can change provider.")
            }
            try InitialTurnRead.requireProviderTransitionAllowed(in: snapshot)
            let inspection = try await inspectRecovery(snapshot: snapshot)
            guard !inspection.requiresHostReconciliation, inspection.pendingToolEffects.isEmpty else {
                throw AgentError.invariantViolation("Pending effects must settle before changing provider.")
            }
            let status = await modelRuntime.status()
            guard (status.phase == .idle || status.phase == .closed), modelRuntime.providerID == providerID,
                  modelRuntime.modelDescriptor.id == modelID else {
                throw AgentError.invariantViolation("Target runtime is not idle or has a different identity.")
            }
            let history = ModelRequest(sessionID: sessionID, modelID: modelID, messages: snapshot.messages, tools: [])
            try history.validateGenerationContract()
            try history.validateSupportedCapabilities(modelRuntime.capabilities)
            guard snapshot.revision < Int64.max, transitions.count < 4_096 else { throw AgentError.budgetExceeded("Provider transition history is full.") }
            transitions[identity.operationID] = .object([
                "expectedRevision": .integer(identity.expectedRevision), "revision": .integer(snapshot.revision + 1),
                "providerID": .string(providerID), "modelID": .string(modelID),
                "requestedModelID": requestedModelID.map(JSONValue.string) ?? .null,
                "previousProviderID": snapshot.providerID.map(JSONValue.string) ?? .null,
                "previousModelID": snapshot.modelID.map(JSONValue.string) ?? .null,
            ])
            var metadata = commandMetadata(identity, in: snapshot.metadata)
            metadata[ConversationScope.key] = ConversationScope.value(
                modelRuntime.conversationScope)
            metadata[key] = .object(transitions)
            let reduction = try SessionReducer.reduce(.transitionProvider(providerID: providerID,
                modelID: modelID, metadata: metadata, updatedAt: now()), state: snapshot)
            let saved = try await snapshotWriter.persist(reduction)
            return AgentCommandReceipt(operationID: identity.operationID, sessionID: sessionID, revision: saved.revision)
        }
    }
}
