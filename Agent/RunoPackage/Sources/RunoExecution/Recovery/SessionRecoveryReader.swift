import Foundation
import RunoDomain

/// Provider-independent durable recovery/read boundary.
///
/// This type deliberately has no `ModelRuntime`: inspection and claim-release recovery must remain
/// available when the selected provider is unavailable. It shares the same resolvers and validators
/// used by `SessionCoordinator` rather than introducing a second recovery policy.
package struct SessionRecoveryReader: Sendable {
    let store: any SessionRuntimeStore
    let registry: ToolRegistry
    let resourceValidator: RuntimeResourceValidator
    let configuration: RuntimeConfiguration
    let executionClaimStore: (any SessionExecutionClaimStore)?
    let executionAuthority: SessionExecutionAuthority
    let now: @Sendable () -> Date
    let idGenerator: @Sendable () -> String
    let snapshotWriter: RuntimeSnapshotWriter
    let toolErrorAppender: RuntimeToolErrorAppender

    package init(
        runtimeStore: any SessionRuntimeStore,
        executionClaimStore: (any SessionExecutionClaimStore)?,
        executionAuthority: SessionExecutionAuthority,
        toolPacks: [any ToolPack],
        contractOnlyDefinitions: [ToolDefinition] = [],
        configuration: RuntimeConfiguration,
        now: @escaping @Sendable () -> Date = { Date() },
        idGenerator: @escaping @Sendable () -> String = { UUID().uuidString }
    ) throws {
        let registry = try ToolRegistry(
            toolPacks: toolPacks,
            contractOnlyDefinitions: contractOnlyDefinitions
        )
        let resolvedClaimStore = executionClaimStore ?? (runtimeStore as? any SessionExecutionClaimStore)
        try configuration.validate(
            toolDefinitions: registry.definitions,
            executionClaimStore: resolvedClaimStore
        )
        let validator = RuntimeResourceValidator(limits: configuration.resourceLimits)
        try validator.validate(toolDefinitions: registry.definitions)
        self.store = runtimeStore
        self.registry = registry
        self.resourceValidator = validator
        self.configuration = configuration
        self.executionClaimStore = resolvedClaimStore
        self.executionAuthority = executionAuthority
        let persistedClock = PersistedTimestamp.clock(now)
        self.now = persistedClock
        self.idGenerator = idGenerator
        let journal = SessionJournal(now: persistedClock, idGenerator: idGenerator)
        let writer = RuntimeSnapshotWriter(
            journal: journal,
            resourceValidator: validator,
            transactionalStore: runtimeStore
        )
        self.snapshotWriter = writer
        self.toolErrorAppender = RuntimeToolErrorAppender(
            writer: writer,
            transitions: AgentLoopSnapshotTransitions(
                now: persistedClock,
                idGenerator: idGenerator,
                maximumFailureMessageUTF8Bytes: configuration.resourceLimits.maxFailureMessageUTF8Bytes
            )
        )
    }

    package func pendingApprovalRequest(sessionID: String) async throws -> ApprovalRequest? {
        let snapshot = try await loadExistingSnapshot(sessionID: sessionID)
        guard snapshot.status == .waiting, snapshot.waitState?.kind == .approval else { return nil }
        return try PendingApprovalResolver().request(from: snapshot)
    }

    package func pendingModelInvocation(sessionID: String) async throws -> PendingModelInvocation? {
        let snapshot = try await loadExistingSnapshot(sessionID: sessionID)
        guard snapshot.status == .waiting, snapshot.waitState?.kind == .modelInvocation else { return nil }
        return try await PendingModelInvocationResolver(store: store, now: now).pending(from: snapshot)
    }

    /// Observes the exact started receipt when interruption occurred before its
    /// wait was written. No transcript, event or effect is changed.
    package func discoverInterruptedModelInvocation(
        sessionID: String, expectedRevision: Int64
    ) async throws -> PendingModelInvocation? {
        try requireSharedModelRecoveryClaim()
        return try await withExecutionClaim(sessionID: sessionID) {
            try await readPreWaitModelInvocation(
                sessionID: sessionID, expectedRevision: expectedRevision
            ).pending
        }
    }

    /// Explicitly enters the existing model recovery wait. The host must make
    /// a separate resolution decision; this operation never calls a provider.
    package func prepareModelInvocationRecovery(
        sessionID: String, invocationID: String, expectedRevision: Int64
    ) async throws -> SessionSnapshot {
        try requireSharedModelRecoveryClaim()
        return try await withExecutionClaim(sessionID: sessionID) {
            let (snapshot, pending) = try await readPreWaitModelInvocation(
                sessionID: sessionID, expectedRevision: expectedRevision
            )
            guard let pending, pending.id == invocationID else {
                throw AgentError.invariantViolation(
                    "Model recovery preparation does not match a discovered invocation."
                )
            }
            guard try PendingToolCallIndex.calls(in: snapshot).isEmpty else {
                throw AgentError.invariantViolation(
                    "Model recovery cannot prepare a new wait while tool calls are unresolved."
                )
            }
            try await snapshotWriter.registerLoadedSnapshotForAdvancement(snapshot)
            try Task.checkCancellation()
            return try await snapshotWriter.persistModelInvocationWait(
                pending, in: snapshot, updatedAt: now()
            )
        }
    }

    private func requireSharedModelRecoveryClaim() throws {
        guard configuration.safetyPolicy.sessionExecution == .sharedClaimRequired else {
            throw AgentError.invalidConfiguration("Interrupted model recovery requires a shared session execution claim.")
        }
    }

    /// Caller holds the same shared execution claim throughout admission,
    /// hydration, and exact receipt validation.
    private func readPreWaitModelInvocation(
        sessionID: String, expectedRevision: Int64
    ) async throws -> (snapshot: SessionSnapshot, pending: PendingModelInvocation?) {
        guard let admission = try await store.loadSessionRuntimeAdmission(sessionID: sessionID) else {
            throw AgentError.sessionNotFound(sessionID)
        }
        try resourceValidator.validate(admission: admission)
        guard admission.revision == expectedRevision else {
            throw AgentError.invariantViolation("The conversation changed. Refresh before preparing model recovery.")
        }
        let snapshot = try await loadExistingSnapshot(sessionID: sessionID)
        guard snapshot.sessionID == sessionID, snapshot.revision == admission.revision else {
            throw AgentError.persistenceFailure("Model recovery admission no longer matches the saved session.")
        }
        if snapshot.status == .waiting, snapshot.waitState?.kind == .modelInvocation {
            return (snapshot, nil)  // The existing pending invocation lookup owns this case.
        }
        switch admission.modelInvocationAdmission {
        case .clear:
            return (snapshot, nil)
        case .unsettled(let key):
            guard snapshot.status == .running, snapshot.waitState == nil else {
                throw AgentError.invariantViolation(
                    "An unsettled model invocation conflicts with the current session state."
                )
            }
            let pending = try await ModelInvocationLedger(store: store, now: now)
                .unsettledInvocation(key: key, in: snapshot)
            return (snapshot, pending)
        case .unverified:
            throw AgentError.invariantViolation(
                "The session store cannot identify one unsettled model invocation for recovery."
            )
        }
    }

    package func rejectApproval(sessionID: String, requestID: String, decision: ApprovalDecision) async throws -> SessionSnapshot {
        try await withExecutionClaim(sessionID: sessionID) {
            let snapshot = try await loadExistingSnapshot(sessionID: sessionID, forAdvancement: true)
            let request = try PendingApprovalResolver().request(from: snapshot)
            guard request.id == requestID else {
                throw AgentError.invariantViolation("Approval resolution does not match the pending request.")
            }
            return try await ApprovalEffectLedger(store: store, now: now).rejectAndEnd(
                request: request, decision: decision, waiting: snapshot, writer: snapshotWriter,
                transitions: toolErrorAppender.transitions)
        }
    }

    package func inspectRecovery(snapshot: SessionSnapshot) async throws -> SessionRecoveryInspection {
        let inspection = try await ToolEffectRecoveryInspector(
            store: store,
            registry: registry,
            resourceValidator: resourceValidator,
            now: now
        ).inspect(snapshot: snapshot)
        if snapshot.waitState?.kind == .approval {
            _ = try PendingApprovalResolver().request(from: snapshot)
        }
        return inspection
    }

    package func resolveModelInvocation(
        sessionID: String,
        invocationID: String,
        resolution: ModelInvocationRecoveryResolution
    ) async throws -> ModelInvocationRecoveryReconciliation {
        try await withExecutionClaim(sessionID: sessionID) {
            let snapshot = try await loadExistingSnapshot(sessionID: sessionID, forAdvancement: true)
            return try await ModelInvocationRecoveryReconciler(
                store: store,
                registry: registry,
                resourceValidator: resourceValidator,
                configuration: configuration,
                now: now,
                idGenerator: idGenerator,
                snapshotWriter: snapshotWriter
            ).reconcile(
                snapshot: snapshot,
                invocationID: invocationID,
                resolution: resolution
            )
        }
    }

    @discardableResult
    package func retryPendingExecutionClaimRelease(sessionID: String) async throws -> Bool {
        try await executionAuthority.retryPendingRelease(
            sessionID: sessionID,
            claimStore: executionClaimStore
        )
    }


    package func resolveToolEffect(
        sessionID: String,
        callID: String,
        resolution: ToolEffectRecoveryResolution
    ) async throws -> SessionSnapshot {
        try await withExecutionClaim(sessionID: sessionID) {
            let snapshot = try await loadExistingSnapshot(sessionID: sessionID, forAdvancement: true)
            return try await ToolEffectRecoveryReconciler(
                store: store,
                registry: registry,
                resourceValidator: resourceValidator,
                configuration: configuration,
                now: now,
                idGenerator: idGenerator,
                snapshotWriter: snapshotWriter,
                toolErrorAppender: toolErrorAppender
            ).reconcile(
                persistedSnapshot: snapshot,
                sessionID: sessionID,
                callID: callID,
                resolution: resolution
            )
        }
    }

    private func withExecutionClaim<T: Sendable>(
        sessionID: String,
        operation: () async throws -> T
    ) async throws -> T {
        try await executionAuthority.withExecution(
            sessionID: sessionID,
            safety: configuration.safetyPolicy.sessionExecution,
            claimStore: executionClaimStore
        ) {
            do {
                return try await operation()
            } catch {
                await snapshotWriter.discardValidationIndex(sessionID: sessionID)
                throw error
            }
        }
    }

    package func loadArtifact(sessionID: String, artifactID: String) async throws -> Data {
        try await store.loadArtifact(sessionID: sessionID, artifactID: artifactID)
    }

    package func toolEffect(sessionID: String, callID: String) async throws -> EffectRecord? {
        try await store.loadToolReceipt(sessionID: sessionID, callID: callID)
    }

    private func loadExistingSnapshot(
        sessionID: String, forAdvancement: Bool = false
    ) async throws -> SessionSnapshot {
        guard let snapshot = try await store.loadSnapshot(sessionID: sessionID) else {
            throw AgentError.sessionNotFound(sessionID)
        }
        if forAdvancement {
            try await snapshotWriter.registerLoadedSnapshotForAdvancement(snapshot)
        } else {
            try resourceValidator.validate(snapshot: snapshot)
        }
        return snapshot
    }
}
