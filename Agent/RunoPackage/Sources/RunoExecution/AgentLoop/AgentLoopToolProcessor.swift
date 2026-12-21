import Foundation
import RunoDomain

struct AgentLoopToolProcessor: Sendable {
    let approvalRouter: any ApprovalRouter
    let store: any SessionRuntimeStore
    let registry: ToolRegistry
    let validator: ToolCallValidator
    let transitions: AgentLoopSnapshotTransitions
    let toolResultHandler: AgentLoopToolResultHandler
    let snapshotWriter: RuntimeSnapshotWriter
    let effectLedger: ToolEffectLedger
    let approvalLedger: ApprovalEffectLedger
    let observer: (any RuntimeObserver)?
    let now: @Sendable () -> Date

    func process(
        _ call: ToolCall,
        snapshot: SessionSnapshot,
        context: ToolExecutionContext
    ) async throws -> SessionSnapshot {
        guard let definition = registry.definition(named: call.name),
              registry.executor(named: call.name) != nil else {
            return try await appendToolErrorAndSave(
                callID: call.id,
                toolName: call.name,
                content: "Tool not found: \(call.name)",
                metadata: toolFailureMetadata(.unsupported),
                to: snapshot
            )
        }

        do {
            try validator.validate(call: call, against: definition)
        } catch {
            return try await appendToolErrorAndSave(
                callID: call.id,
                toolName: call.name,
                content: error.localizedDescription,
                metadata: toolFailureMetadata(.invalidInput),
                definition: definition,
                to: snapshot
            )
        }

        let boundExecutor: (any ToolExecutor)?
        do {
            boundExecutor = try await registry.invocationExecutor(for: call)
        } catch let failure as ToolPreflightFailure where failure.code == .invalidInput {
            return try await recordInvalidBinding(failure, call: call, definition: definition, snapshot: snapshot)
        }
        guard let executor = boundExecutor else {
            throw AgentError.toolNotFound(call.name)
        }
        let approval = try await resolveApproval(
            definition: executor.definition,
            call: call,
            snapshot: snapshot
        )
        let approvedSnapshot = approval.snapshot
        if approvedSnapshot.status == .waiting { return approvedSnapshot }
        if let approvalError = approval.errorMessage {
            return try await appendToolErrorAndSave(
                callID: call.id,
                toolName: call.name,
                content: approvalError,
                metadata: toolFailureMetadata(.permissionDenied),
                definition: definition,
                to: approvedSnapshot
            )
        }

        switch try await effectLedger.decision(
            for: call,
            definition: definition,
            sessionID: approvedSnapshot.sessionID
        ) {
        case .execute:
            await recordEffectDecision(.execute, call: call, definition: definition, snapshot: approvedSnapshot)
        case .block(let code, let message):
            await recordEffectDecision(.block, reason: message, call: call, definition: definition, snapshot: approvedSnapshot)
            return try await appendToolErrorAndSave(
                callID: call.id,
                toolName: call.name,
                content: message,
                metadata: toolFailureMetadata(code),
                definition: definition,
                to: approvedSnapshot
            )
        case .replay(let message, let artifacts):
            return try await replay(
                call, definition: definition, message: message, artifacts: artifacts,
                snapshot: approvedSnapshot
            )
        }

        // Cancellation observed before admission must not leave a potentially-started mutation.
        try Task.checkCancellation()
        let startedRecord = try await effectLedger.markStarted(
            call: call,
            definition: definition,
            sessionID: approvedSnapshot.sessionID
        )

        let startedUptime = ProcessInfo.processInfo.systemUptime
        let updatedReduction: SessionReduction
        var executorReturned = false
        do {
            try Task.checkCancellation()
            let result = try await executor.execute(call: call, context: context.forCall(call.id))
            executorReturned = true
            // Cancellation stops future work, not observation of an effect that already returned.
            // Persist its result/artifacts/receipt before propagating the cancellation below.
            await observer?.record(
                toolExecutionDuration: ToolExecutionDurationEvent(
                    sessionID: approvedSnapshot.sessionID,
                    callID: call.id,
                    toolName: call.name,
                    capabilityID: definition.capabilityID,
                    durationSeconds: ProcessInfo.processInfo.systemUptime - startedUptime,
                    succeeded: !result.isError,
                    createdAt: now()
                )
            )
            updatedReduction = try await toolResultHandler.applySuccessfulResult(
                result,
                for: call,
                definition: definition,
                to: approvedSnapshot
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let failureCertainty = EffectFailureClassifier.certainty(for: error)
            let boundedError = RuntimeSessionFailure.boundedMessage(
                error.localizedDescription,
                maximumUTF8Bytes: transitions.maximumFailureMessageUTF8Bytes
            ).message

            // Once the executor has returned, the external effect may already exist.
            // Result validation/publication failure cannot prove that effect failed.
            if executorReturned {
                throw error
            }

            await observer?.record(
                toolExecutionDuration: ToolExecutionDurationEvent(
                    sessionID: approvedSnapshot.sessionID,
                    callID: call.id,
                    toolName: call.name,
                    capabilityID: definition.capabilityID,
                    durationSeconds: ProcessInfo.processInfo.systemUptime - startedUptime,
                    succeeded: false,
                    createdAt: now()
                )
            )
            if startedRecord != nil, failureCertainty == .outcomeUnknown {
                throw error
            }
            let failedEffect = try await effectLedger.failedRecord(
                call: call,
                definition: definition,
                sessionID: approvedSnapshot.sessionID,
                error: boundedError,
                startedRecord: startedRecord
            )
            return try await appendToolErrorAndSave(
                callID: call.id,
                toolName: call.name,
                content: boundedError,
                metadata: toolFailureMetadata(for: error),
                definition: definition,
                effects: [failedEffect].compactMap { $0 },
                to: approvedSnapshot
            )
        }

        let updatedSnapshot = updatedReduction.snapshot
        let persistedArtifacts = Array(updatedSnapshot.artifacts.dropFirst(approvedSnapshot.artifacts.count))
        let committedSnapshot: SessionSnapshot
        do {
            var completedEffects: [EffectRecord] = []
            if let message = updatedSnapshot.messages.last {
                let completedEffect = try await effectLedger.completedRecord(
                    call: call,
                    definition: definition,
                    sessionID: updatedSnapshot.sessionID,
                    message: message,
                    artifacts: persistedArtifacts,
                    startedRecord: startedRecord
                )
                completedEffects = [completedEffect].compactMap { $0 }
            }

            let entries = updatedReduction.snapshot.messages.last.map {
                [SessionJournal.Entry.toolResult($0)]
            } ?? []
            committedSnapshot = try await snapshotWriter.persist(
                updatedReduction,
                effects: completedEffects,
                journalEntries: entries
            )
        } catch {
            try await toolResultHandler.discardUnreferencedArtifacts(
                persistedArtifacts,
                after: error
            )
        }
        // Keep this outside publication cleanup: these artifacts now have durable references.
        try Task.checkCancellation()
        return committedSnapshot
    }


    private func recordInvalidBinding(
        _ failure: ToolPreflightFailure, call: ToolCall, definition: ToolDefinition, snapshot: SessionSnapshot
    ) async throws -> SessionSnapshot {
        let decision: ToolEffectLedger.Decision
        do {
            decision = try await effectLedger.decision(for: call, definition: definition, sessionID: snapshot.sessionID)
            if case .execute = decision {
                let waitingForThisCall = snapshot.waitState?.approvalRequest?.toolCall.id == call.id
                let recorded = try await approvalLedger.recordedDecision(sessionID: snapshot.sessionID, callID: call.id)
                guard !waitingForThisCall, recorded == nil else {
                    throw ToolBindingAdmissionHold.blocked(
                        .invalidToolCall("The previously reviewed intent cannot be admitted: \(failure.cause)"))
                }
            }
        } catch let hold as ToolBindingAdmissionHold {
            throw hold
        } catch is CancellationError {
            throw ToolBindingAdmissionHold.cancelled
        } catch let error as AgentError {
            throw ToolBindingAdmissionHold.blocked(error)
        } catch {
            throw ToolBindingAdmissionHold.blocked(.effectLedgerFailure(error.localizedDescription))
        }

        switch decision {
        case .replay:
            // A matching call receipt does not prove that the current binding is the one previously approved.
            throw ToolBindingAdmissionHold.blocked(
                .invalidToolCall("The completed tool result cannot be restored with the current tool binding."))
        case .block(_, let message):
            throw ToolBindingAdmissionHold.blocked(.invariantViolation(message))
        case .execute:
            return try await appendToolErrorAndSave(
                callID: call.id, toolName: call.name, content: failure.localizedDescription,
                metadata: toolFailureMetadata(for: failure), definition: definition, to: snapshot)
        }
    }

    func replay(
        _ call: ToolCall,
        definition: ToolDefinition,
        message: AgentMessage,
        artifacts: [ArtifactRecord],
        snapshot: SessionSnapshot
    ) async throws -> SessionSnapshot {
        await recordEffectDecision(
            .replay, reason: "completed effect replayed", call: call, definition: definition,
            snapshot: snapshot
        )
        let reduction = try transitions.appendingReplayedToolResult(
            message: message, definition: definition, artifacts: artifacts, to: snapshot
        )
        let entries = reduction.snapshot.messages.last.map {
            [SessionJournal.Entry.toolResult($0)]
        } ?? []
        return try await snapshotWriter.persist(reduction, journalEntries: entries)
    }

    func reject(
        _ call: ToolCall,
        content: String,
        snapshot: SessionSnapshot
    ) async throws -> SessionSnapshot {
        try await appendToolErrorAndSave(
            callID: call.id,
            toolName: call.name,
            content: content,
            metadata: toolFailureMetadata(.conflict),
            definition: registry.definition(named: call.name),
            to: snapshot
        )
    }
}


/// A binding check cannot safely replace an existing or unreadable decision.
enum ToolBindingAdmissionHold: Error, Sendable {
    case cancelled
    case blocked(AgentError)

    func rethrowCause() throws -> Never {
        switch self {
        case .cancelled: throw CancellationError()
        case .blocked(let error): throw error
        }
    }
}
