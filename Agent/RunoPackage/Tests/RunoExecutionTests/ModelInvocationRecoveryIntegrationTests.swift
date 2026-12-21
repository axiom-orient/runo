import RunoTestSupport
import Foundation
import Testing
@testable import RunoDomain
@testable import RunoExecution
@testable import RunoStore

private actor CountingModelClient: ModelClient {
    nonisolated func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        scriptedModelEvents(descriptor: modelDescriptor) { try await self.generate(request: request) }
    }

    nonisolated let providerID = "provider.test.counting"
    private var invocationCount = 0

    func generate(request: ModelRequest) async throws -> ModelTurn {
        invocationCount += 1
        return ModelTurn(content: "response-\(invocationCount)")
    }

    func count() -> Int {
        invocationCount
    }
}

private actor OutcomeUnknownModelClient: ModelClient {
    nonisolated func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        scriptedModelEvents(descriptor: modelDescriptor) { try await self.generate(request: request) }
    }

    nonisolated let providerID = "provider.test.outcome-unknown"
    private var invocationCount = 0

    func generate(request: ModelRequest) async throws -> ModelTurn {
        invocationCount += 1
        throw EffectFailure.outcomeUnknown(
            operation: "model.generate",
            cause: "transport ended before the provider outcome was confirmed",
            context: ["sessionID": request.sessionID]
        )
    }

    func count() -> Int {
        invocationCount
    }
}

private final class PreStartOutcomeUnknownModelClient: ModelClient, @unchecked Sendable {
    let providerID = "provider.test.pre-start-outcome-unknown"
    private let lock = NSLock()
    private var invocationCount = 0

    func generate(request: ModelRequest) async throws -> ModelTurn {
        throw EffectFailure.outcomeUnknown(
            operation: "model.generate",
            cause: "preflight failure before provider dispatch",
            context: ["sessionID": request.sessionID]
        )
    }

    func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        lock.lock()
        invocationCount += 1
        lock.unlock()
        return AsyncThrowingStream { continuation in
            continuation.finish(throwing: EffectFailure.outcomeUnknown(
                operation: "model.preflight",
                cause: "preflight failure before provider dispatch",
                context: ["sessionID": request.sessionID]
            ))
        }
    }

    func count() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return invocationCount
    }
}

private actor AssistantCommitFailureStore:
    SessionRuntimeStore,
    SessionEventStore,
    EffectLedgerStore,
    SessionExecutionClaimStore
{
    private let base: ApplicationSupportSessionStore
    private var remainingCompletedModelCommitFailures: Int
    private var failAfterFirstModelCommit: Bool
    private let omitsModelAdmissionEvidence: Bool
    private var committedModelTransactions: [SessionPersistenceTransaction] = []

    init(
        base: ApplicationSupportSessionStore,
        failures: Int,
        failAfterFirstModelCommit: Bool = false,
        omitsModelAdmissionEvidence: Bool = false
    ) {
        self.base = base
        self.remainingCompletedModelCommitFailures = failures
        self.failAfterFirstModelCommit = failAfterFirstModelCommit
        self.omitsModelAdmissionEvidence = omitsModelAdmissionEvidence
    }

    func modelTransactions() -> [SessionPersistenceTransaction] { committedModelTransactions }

    func prepare() async throws { try await base.prepare() }
    func loadSessionRuntimeAdmission(sessionID: String) async throws -> SessionRuntimeAdmission? {
        let admission = try await base.loadSessionRuntimeAdmission(sessionID: sessionID)
        guard omitsModelAdmissionEvidence, let admission else { return admission }
        return SessionRuntimeAdmission(
            schemaVersion: admission.schemaVersion, revision: admission.revision,
            messageCount: admission.messageCount, hydrationPayloadBytes: admission.hydrationPayloadBytes,
            artifactCount: admission.artifactCount
        )
    }
    func createSession(
        _ snapshot: SessionSnapshot,
        events: [SessionEvent],
        effects: [EffectRecord]
    ) async throws {
        try await base.createSession(snapshot, events: events, effects: effects)
    }
    func loadSnapshot(sessionID: String) async throws -> SessionSnapshot? {
        try await base.loadSnapshot(sessionID: sessionID)
    }
    func commit(_ transaction: SessionPersistenceTransaction) async throws {
        let completesModelInvocation = transaction.effects.contains {
            $0.scope == .modelInvocation && $0.status == .completed
        }
        if completesModelInvocation && remainingCompletedModelCommitFailures > 0 {
            remainingCompletedModelCommitFailures -= 1
            throw AgentError.persistenceFailure(
                "Injected assistant/model-invocation transaction failure"
            )
        }
        try await base.commit(transaction)
        if completesModelInvocation {
            committedModelTransactions.append(transaction)
            if failAfterFirstModelCommit {
                failAfterFirstModelCommit = false
                throw AgentError.persistenceFailure("Injected interruption after durable model outcome")
            }
        }
    }
    func loadEvents(sessionID: String) async throws -> [SessionEvent] {
        try await base.loadEvents(sessionID: sessionID)
    }
    func loadEffect(
        sessionID: String,
        scope: EffectScope,
        key: String
    ) async throws -> EffectRecord? {
        try await base.loadEffect(sessionID: sessionID, scope: scope, key: key)
    }
    func saveEffect(_ effect: EffectRecord) async throws {
        try await base.saveEffect(effect)
    }
    func acquireExecutionClaim(sessionID: String) async throws -> SessionExecutionClaim {
        try await base.acquireExecutionClaim(sessionID: sessionID)
    }
    func releaseExecutionClaim(_ claim: SessionExecutionClaim) async throws {
        try await base.releaseExecutionClaim(claim)
    }
    func persistArtifact(
        sessionID: String,
        artifact: ArtifactWriteRequest,
        createdAt: Date
    ) async throws -> ArtifactRecord {
        try await base.persistArtifact(
            sessionID: sessionID,
            artifact: artifact,
            createdAt: createdAt
        )
    }
    func discardUnreferencedArtifact(_ artifact: ArtifactRecord) async throws {
        try await base.discardUnreferencedArtifact(artifact)
    }
    func loadArtifact(sessionID: String, artifactID: String) async throws -> Data {
        try await base.loadArtifact(sessionID: sessionID, artifactID: artifactID)
    }
    func sandboxRootURL() async throws -> URL {
        try await base.sandboxRootURL()
    }
    func sessionDirectoryURL(sessionID: String) async throws -> URL {
        try await base.sessionDirectoryURL(sessionID: sessionID)
    }
}

private func withModelInvocationTempRoot(
    operation: (URL) async throws -> Void
) async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("runo-model-invocation-\(UUID().uuidString)", isDirectory: true)
    defer {
        if FileManager.default.fileExists(atPath: root.path) {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record(error, "Unable to remove the model invocation test directory.") }
        }
    }
    try await operation(root)
}

private struct ChangedBootstrapPrompt: PromptAugmentor {
    func augmentSystemPrompt(_ request: PromptAugmentationRequest) async throws -> String? {
        "Host facts for a newly started session only."
    }
}

private actor ChangedTurnPrompt: PromptAugmentor {
    static let text = "Changed per-turn instructions after the host restarted."
    private(set) var calls = 0

    func augmentSystemPrompt(_ request: PromptAugmentationRequest) async throws -> String? {
        calls += 1
        return Self.text
    }
}

enum StrandedModelEntry: Sendable {
    case resumeUnchanged
    case resumeWithNewTurnPrompt
    case sendBeforeResume
}

@Test(arguments: [StrandedModelEntry.resumeUnchanged, .resumeWithNewTurnPrompt, .sendBeforeResume])
func uncertainModelInvocationWaitsInsteadOfBlindlyCallingProviderAgain(entry: StrandedModelEntry) async throws {
    try await withModelInvocationTempRoot { root in
        let base = ApplicationSupportSessionStore(rootURL: root)
        let store = AssistantCommitFailureStore(base: base, failures: 1)
        let model = ScriptedModelClient(providerID: "provider.test.counting", scriptedTurns: [
            .init(content: "response-1"), .init(content: "response-2"), .init(content: "response-3"),
        ])
        let originalSystem = "Original host facts at session start."
        let sessionID = "model-uncertain-session"

        let firstCoordinator = try SessionCoordinator(
            modelClient: model,
            approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: store,
            toolPacks: [],
            configuration: .agentDefault
        )

        do {
            _ = try await firstCoordinator.startSession(
                sessionID: sessionID,
                userPrompt: "hello",
                systemPrompt: originalSystem
            )
            Issue.record("Expected injected model response commit failure")
        } catch let error as AgentError {
            guard case .persistenceFailure(let message) = error else {
                Issue.record("Unexpected AgentError: \(error)")
                return
            }
            #expect(message.contains("assistant/model-invocation"))
        }
        let beforeRestart = await model.recordedRequests()
        try #require(beforeRestart.count == 1)
        let uncommitted = try #require(try await base.loadSnapshot(sessionID: sessionID))
        #expect(uncommitted.status == .running && uncommitted.waitState == nil)
        #expect(beforeRestart[0].messages.first(where: { $0.role == .system })?.content == originalSystem)
        let admission = try #require(try await store.loadSessionRuntimeAdmission(sessionID: sessionID))
        guard case .unsettled(let exactKey) = admission.modelInvocationAdmission else {
            Issue.record("The original started receipt must provide its exact persisted key.")
            return
        }

        let otherSession = SessionSnapshot(sessionID: "other-model-branch")
        try await base.createSession(otherSession, events: [], effects: [])
        let otherAdmission = try #require(try await store.loadSessionRuntimeAdmission(
            sessionID: otherSession.sessionID
        ))
        #expect(otherAdmission.modelInvocationAdmission == .clear)

        let turnPrompt = ChangedTurnPrompt()
        let changesTurnPrompt = entry == .resumeWithNewTurnPrompt
        let restarted = try SessionCoordinator(
            modelRuntime: makeTestModelRuntime(model),
            approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: store,
            toolPacks: [],
            configuration: .agentDefault,
            promptAugmentor: ChangedBootstrapPrompt(),
            turnPromptAugmentor: changesTurnPrompt ? turnPrompt : nil
        )
        await #expect(throws: AgentError.invariantViolation(
            "Retry is blocked until unsettled model invocations in this session are reconciled."
        )) {
            _ = try await restarted.retryCommand(
                sessionID: sessionID,
                identity: AgentCommandIdentity(operationID: "generic-retry", expectedRevision: uncommitted.revision)
            )
        }
        #expect(try await base.loadSnapshot(sessionID: sessionID) == uncommitted)
        #expect(await model.recordedRequests() == beforeRestart)

        if entry == .sendBeforeResume {
            await #expect(throws: AgentError.invariantViolation(
                "Sending is blocked until unsettled model invocations in this session are reconciled."
            )) {
                _ = try await restarted.continueSession(sessionID: sessionID, userPrompt: "not appended")
            }
            try #require(try await base.loadSnapshot(sessionID: sessionID) == uncommitted)
            try #require(await model.recordedRequests() == beforeRestart)
        }

        let waiting = try await restarted.run(sessionID: sessionID)
        #expect(waiting.status == .waiting)
        #expect(waiting.waitState?.kind == .modelInvocation)
        #expect(waiting.waitState?.identifier == exactKey)
        #expect(waiting.messages == uncommitted.messages)
        #expect(await model.recordedRequests() == beforeRestart)
        #expect(await turnPrompt.calls == 0)
        await #expect(throws: AgentError.sessionWaiting(sessionID)) {
            _ = try await restarted.run(sessionID: sessionID)
        }
        await #expect(throws: AgentError.invariantViolation(
            "A model invocation wait requires explicit reconciliation and cannot be timed out."
        )) {
            _ = try await restarted.timeoutWait(sessionID: sessionID, identifier: exactKey)
        }
        #expect(try await base.loadSnapshot(sessionID: sessionID) == waiting)

        let pending = try #require(
            try await restarted.pendingModelInvocation(sessionID: sessionID)
        )
        let expectedProviderID = await model.providerID
        #expect(pending.id == exactKey)
        #expect(pending.providerID == expectedProviderID)
        #expect(pending.snapshotRevision == uncommitted.revision)
        #expect(pending.request == beforeRestart[0])

        let oldRecord = try #require(try await store.loadEffect(
            sessionID: sessionID,
            scope: .modelInvocation,
            key: pending.id
        ))
        #expect(oldRecord.status == .started)
        let startedInput = try oldRecord.input.canonicalString()
        #expect(oldRecord.input.objectValue?["schemaVersion"]?.stringValue == "native-agent.model-invocation/2")
        #expect(startedInput.contains("hello") == false)
        #expect(pending.request.messages.contains(where: { $0.role == .user && $0.content == "hello" }))

        let completed = try await restarted.resolvePendingModelInvocation(
            sessionID: sessionID,
            invocationID: pending.id,
            resolution: .retry(reason: "Host confirmed the first request did not complete")
        )

        let afterReconciliation = await model.recordedRequests()
        try #require(afterReconciliation.count == 2)
        #expect(await turnPrompt.calls == (changesTurnPrompt ? 1 : 0))
        #expect(afterReconciliation[1].messages.first(where: { $0.role == .system })?.content
            == (changesTurnPrompt ? ChangedTurnPrompt.text : originalSystem))
        #expect(completed.status == .completed)
        #expect(completed.messages.last(where: { $0.role == .assistant })?.content == "response-2")

        let resolvedOldRecord = try #require(try await store.loadEffect(
            sessionID: sessionID,
            scope: .modelInvocation,
            key: pending.id
        ))
        #expect(resolvedOldRecord.status == .failed)
        let settledAdmission = try #require(try await store.loadSessionRuntimeAdmission(sessionID: sessionID))
        #expect(settledAdmission.modelInvocationAdmission == .clear)
        let next = try await restarted.continueSession(sessionID: sessionID, userPrompt: "next turn")
        #expect(next.messages.last(where: { $0.role == .assistant })?.content == "response-3")
        #expect(await model.recordedRequests().count == 3)
    }
}

enum UnusableModelAdmission: Sendable {
    case multiple
    case legacyHeader
    case olderRevision
}

@Test(arguments: [UnusableModelAdmission.multiple, .legacyHeader, .olderRevision])
func modelAdmissionDoesNotGuessWhichReceiptToRecover(reason: UnusableModelAdmission) async throws {
    try await withModelInvocationTempRoot { root in
        let base = ApplicationSupportSessionStore(rootURL: root)
        let store = AssistantCommitFailureStore(
            base: base, failures: 0, omitsModelAdmissionEvidence: reason == .legacyHeader)
        let model = ScriptedModelClient(scriptedTurns: [.init(content: "unwanted invocation")])
        let sessionID = "ambiguous-model-admission"
        let message = AgentMessage(id: "original-input", role: .user, content: "original")
        let beforeInvocation = SessionSnapshot(sessionID: sessionID, messages: [message])
        let current = reason == .olderRevision
            ? SessionSnapshot(revision: 1, sessionID: sessionID, messages: [message])
            : beforeInvocation
        try await base.createSession(current, events: [], effects: [])
        let ledger = ModelInvocationLedger(store: base, now: { Date() })
        let providerID = await model.providerID
        for tag in (reason == .multiple ? ["first", "second"] : ["first"]) {
            let request = ModelRequest(
                sessionID: sessionID, messages: [message.providerMessage], tools: [],
                metadata: ["fixture": .string(tag)]
            )
            let decision = try await ledger.decision(
                request: request, snapshot: beforeInvocation,
                snapshotRevision: beforeInvocation.revision, providerID: providerID
            )
            guard case .invoke(_, let started) = decision else {
                Issue.record("The fixture needs a distinct persisted start for each request.")
                return
            }
            try await ledger.save(started)
        }

        let coordinator = try SessionCoordinator(
            modelClient: model, approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: store, toolPacks: [], configuration: .agentDefault
        )
        let admission = try #require(try await store.loadSessionRuntimeAdmission(sessionID: sessionID))
        if reason == .olderRevision {
            guard case .unsettled = admission.modelInvocationAdmission else {
                Issue.record("A valid older receipt is still unsettled, not absent.")
                return
            }
            await #expect(throws: AgentError.effectLedgerFailure(
                "The unsettled model invocation belongs to an older or different session revision. Reconcile its original record before resuming."
            )) {
                _ = try await coordinator.run(sessionID: sessionID)
            }
            await #expect(throws: AgentError.invariantViolation(
                "Sending is blocked until unsettled model invocations in this session are reconciled."
            )) {
                _ = try await coordinator.continueSession(sessionID: sessionID, userPrompt: "not appended")
            }
        } else {
            #expect(admission.modelInvocationAdmission == .unverified)
            await #expect(throws: AgentError.invariantViolation(
                "Resume is blocked because the session store cannot verify unsettled model invocations."
            )) {
                _ = try await coordinator.run(sessionID: sessionID)
            }
            await #expect(throws: AgentError.invariantViolation(
                "Sending is blocked because the session store cannot verify unsettled model invocations."
            )) {
                _ = try await coordinator.continueSession(sessionID: sessionID, userPrompt: "not appended")
            }
        }
        #expect(try await base.loadSnapshot(sessionID: sessionID) == current)
        #expect(await model.recordedRequests().isEmpty)
    }
}

enum StrandedModelMutation: String, CaseIterable, Sendable {
    case queue = "Queueing input"
    case edit = "Editing input"
    case fork = "Creating a fork"
    case hostTool = "Executing a host tool"
    case signalWait = "Entering a signal wait"
    case timeWait = "Entering a time wait"
}

@Test(arguments: StrandedModelMutation.allCases)
func revisionWritersPreserveStrandedModelReceipt(operation: StrandedModelMutation) async throws {
    try await withModelInvocationTempRoot { root in
        let store = ApplicationSupportSessionStore(rootURL: root)
        let model = ScriptedModelClient(scriptedTurns: [.init(content: "unwanted invocation")])
        let coordinator = try SessionCoordinator(
            modelClient: model, approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: store, toolPacks: [], configuration: .agentDefault
        )
        let sessionID = "model-revision-writers"
        let original = AgentMessage(id: "original-input", role: .user, content: "original")
        let initial = SessionSnapshot(sessionID: sessionID, messages: [original])
        try await store.createSession(initial, events: [], effects: [])
        let recordedFork = AgentCommandIdentity(operationID: "known-fork", expectedRevision: initial.revision)
        let fork = try await coordinator.forkCommand(
            sessionID: sessionID, throughMessageIndex: 1, newSessionID: "known-branch",
            identity: recordedFork, title: nil, metadata: [:]
        )
        let source = try #require(try await store.loadSnapshot(sessionID: sessionID))
        let ledger = ModelInvocationLedger(store: store, now: { Date(timeIntervalSince1970: 123) })
        let decision = try await ledger.decision(
            request: ModelRequest(sessionID: sessionID, messages: source.messages, tools: []),
            snapshot: source, snapshotRevision: source.revision, providerID: await model.providerID
        )
        guard case .invoke(_, let started) = decision else {
            Issue.record("Expected a new started model invocation.")
            return
        }
        try await ledger.save(started)
        let receiptBefore = try #require(try await store.loadEffect(
            sessionID: sessionID, scope: .modelInvocation, key: started.key))
        try #require(receiptBefore.key == started.key && receiptBefore.status == .started)
        try #require(receiptBefore.metadata["snapshotRevision"] == .integer(source.revision))
        let command = AgentCommandIdentity(operationID: "new-command", expectedRevision: source.revision)

        await #expect(throws: AgentError.invariantViolation(
            "\(operation.rawValue) is blocked until unsettled model invocations in this session are reconciled."
        )) {
            switch operation {
            case .queue:
                _ = try await coordinator.queueCommand(
                    sessionID: sessionID, input: "new", identity: command, metadata: [:])
            case .edit:
                _ = try await coordinator.editCommand(
                    sessionID: sessionID, messageID: original.id, input: "edited", identity: command, metadata: [:])
            case .fork:
                _ = try await coordinator.forkCommand(
                    sessionID: sessionID, throughMessageIndex: 1, newSessionID: "must-not-exist",
                    identity: command, title: nil, metadata: [:])
            case .hostTool:
                let call = ToolCall(id: "do-not-start", name: "unused.fixture", arguments: [:])
                _ = try await coordinator.executeToolCall(call, sessionID: sessionID)
            case .signalWait:
                _ = try await coordinator.waitForSignal(sessionID: sessionID, identifier: "do-not-wait")
            case .timeWait:
                _ = try await coordinator.waitUntil(
                    sessionID: sessionID, resumeAt: Date(timeIntervalSince1970: 100), identifier: "do-not-wait")
            }
        }

        let replayed = try await coordinator.forkCommand(
            sessionID: sessionID, throughMessageIndex: 1, newSessionID: "known-branch",
            identity: recordedFork, title: nil, metadata: [:]
        )
        #expect(replayed == fork)
        #expect(try await store.loadSnapshot(sessionID: "must-not-exist") == nil)
        #expect(try await store.loadSnapshot(sessionID: sessionID) == source)
        #expect(try await store.loadEffect(
            sessionID: sessionID, scope: .modelInvocation, key: started.key) == receiptBefore)
        #expect(await model.recordedRequests().isEmpty)
    }
}

@Test
func resolvedModelReceiptDoesNotContinueWhileAnotherIsUnsettled() async throws {
    try await withModelInvocationTempRoot { root in
        let fixture = try await makeStartedInvocationFixture(root: root)
        let sessionID = fixture.snapshot.sessionID
        let model = ScriptedModelClient(scriptedTurns: [.init(content: "unwanted continuation")])
        let coordinator = try SessionCoordinator(
            modelClient: model, approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: fixture.store, toolPacks: [], configuration: .agentDefault
        )
        let waiting = try await coordinator.run(sessionID: sessionID)
        try #require(waiting.waitState?.identifier == fixture.pending.id)

        // Keep a second independent, older receipt to represent an already inconsistent store.
        let candidate = try await fixture.ledger.decision(
            request: ModelRequest(sessionID: sessionID, messages: fixture.request.messages, tools: [],
                metadata: ["fixture": .string("another outstanding request")]),
            snapshot: fixture.snapshot, snapshotRevision: fixture.snapshot.revision,
            providerID: fixture.pending.providerID
        )
        guard case .invoke(_, let another) = candidate else {
            Issue.record("Expected a distinct model invocation fixture.")
            return
        }
        try await fixture.ledger.save(another)

        await #expect(throws: AgentError.invariantViolation(
            "The model invocation resolution was saved, but continuation did not start. Continuation is blocked until unsettled model invocations in this session are reconciled."
        )) {
            _ = try await coordinator.resolvePendingModelInvocation(
                sessionID: sessionID, invocationID: fixture.pending.id,
                resolution: .retry(reason: "The host reconciled the original request.")
            )
        }
        let resolved = try #require(try await fixture.store.loadSnapshot(sessionID: sessionID))
        #expect(resolved.revision == waiting.revision + 1)
        #expect(resolved.status == .running && resolved.waitState == nil)
        #expect(resolved.messages == waiting.messages)
        let first = try await fixture.store.loadEffect(
            sessionID: sessionID, scope: .modelInvocation, key: fixture.started.key)
        #expect(first?.status == .failed)
        #expect(try await fixture.store.loadEffect(
            sessionID: sessionID, scope: .modelInvocation, key: another.key) == another)
        #expect(await model.recordedRequests().isEmpty)
    }
}

@Test
func preStartOutcomeUnknownFailureIsDefiniteAndDoesNotEnterReconciliation() async throws {
    try await withModelInvocationTempRoot { root in
        let store = ApplicationSupportSessionStore(rootURL: root)
        let model = PreStartOutcomeUnknownModelClient()
        let sessionID = "model-pre-start-definite-session"
        let coordinator = try SessionCoordinator(
            modelClient: model,
            approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: store,
            toolPacks: [],
            configuration: .agentDefault
        )

        do {
            _ = try await coordinator.startSession(
                sessionID: sessionID,
                userPrompt: "hello"
            )
            Issue.record("Expected pre-start model failure")
        } catch {}

        let failed = try #require(try await store.loadSnapshot(sessionID: sessionID))
        #expect(failed.status == .failed)
        #expect(failed.waitState == nil)
        #expect(model.count() == 1)
        #expect(try await coordinator.pendingModelInvocation(sessionID: sessionID) == nil)
    }
}

@Test
func outcomeUnknownModelFailureKeepsStartedReceiptUntilExplicitResolution() async throws {
    try await withModelInvocationTempRoot { root in
        let store = ApplicationSupportSessionStore(rootURL: root)
        let model = OutcomeUnknownModelClient()
        let sessionID = "model-outcome-unknown-session"
        let coordinator = try SessionCoordinator(
            modelClient: model,
            approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: store,
            toolPacks: [],
            configuration: .agentDefault
        )

        do {
            _ = try await coordinator.startSession(
                sessionID: sessionID,
                userPrompt: "hello"
            )
            Issue.record("Expected outcome-unknown model failure")
        } catch let error as ModelGenerationFailure {
            #expect(error.code == .transportFailure)
        }

        let waiting = try #require(try await store.loadSnapshot(sessionID: sessionID))
        #expect(waiting.status == .waiting)
        #expect(waiting.waitState?.kind == .modelInvocation)
        #expect(waiting.failure == nil)
        #expect(await model.count() == 1)

        let pending = try #require(
            try await coordinator.pendingModelInvocation(sessionID: sessionID)
        )
        let receipt = try #require(try await store.loadEffect(
            sessionID: sessionID,
            scope: .modelInvocation,
            key: pending.id
        ))
        #expect(receipt.status == .started)

        await #expect(throws: AgentError.self) {
            _ = try await coordinator.run(sessionID: sessionID)
        }
        #expect(await model.count() == 1)

        // An invalid host-supplied terminal must not clear an actually uncertain invocation.
        let eventsBefore = try await store.loadEvents(sessionID: sessionID)
        let call = ToolCall(id: "uncommitted-call", name: "notes.apply", arguments: ["content": "synthetic"])
        await #expect(throws: ModelGenerationFailure(
            .limitExceeded, "Model generation reached the token limit with tool calls."
        )) {
            _ = try await coordinator.resolvePendingModelInvocation(
                sessionID: sessionID,
                invocationID: pending.id,
                resolution: .completed(ModelTurn(content: "partial", toolCalls: [call], stopReason: .maxTokens))
            )
        }
        #expect(try await store.loadSnapshot(sessionID: sessionID) == waiting)
        #expect(try await store.loadEffect(sessionID: sessionID, scope: .modelInvocation, key: pending.id) == receipt)
        #expect(try await store.loadEvents(sessionID: sessionID) == eventsBefore)
        #expect(await model.count() == 1)

        let resolved = try await coordinator.resolvePendingModelInvocation(
            sessionID: sessionID,
            invocationID: pending.id,
            resolution: .completed(ModelTurn(content: "host verified response"))
        )
        #expect(resolved.status == .completed)
        #expect(resolved.messages.last(where: { $0.role == .assistant })?.content == "host verified response")
        #expect(await model.count() == 1)
        let completedReceipt = try #require(try await store.loadEffect(
            sessionID: sessionID,
            scope: .modelInvocation,
            key: pending.id
        ))
        #expect(completedReceipt.status == .completed)
        let completedResult = try #require(completedReceipt.result).canonicalString()
        #expect(completedReceipt.result?.objectValue?["schemaVersion"]?.stringValue == "native-agent.model-turn/2")
        #expect(completedResult.contains("host verified response") == false)
    }
}

@Test
func hostVerifiedModelResponseCompletesWithoutAnotherProviderCall() async throws {
    try await withModelInvocationTempRoot { root in
        let base = ApplicationSupportSessionStore(rootURL: root)
        let store = AssistantCommitFailureStore(base: base, failures: 1)
        let model = CountingModelClient()
        let sessionID = "model-verified-session"

        let coordinator = try SessionCoordinator(
            modelClient: model,
            approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: store,
            toolPacks: [],
            configuration: .agentDefault
        )
        do {
            _ = try await coordinator.startSession(
                sessionID: sessionID,
                userPrompt: "hello"
            )
            Issue.record("Expected injected model response commit failure")
        } catch {
            // The exact failure is asserted by the preceding regression test.
        }

        let restarted = try SessionCoordinator(
            modelClient: model,
            approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: store,
            toolPacks: [],
            configuration: .agentDefault
        )
        _ = try await restarted.run(sessionID: sessionID)
        let pending = try #require(
            try await restarted.pendingModelInvocation(sessionID: sessionID)
        )

        do {
            _ = try await restarted.resolvePendingModelInvocation(
                sessionID: sessionID,
                invocationID: "stale-model-invocation",
                resolution: .completed(ModelTurn(content: "stale-response"))
            )
            Issue.record("Expected stale model invocation resolution to be rejected")
        } catch let error as AgentError {
            guard case .invariantViolation = error else {
                Issue.record("Unexpected AgentError: \(error)")
                return
            }
        }
        #expect(await model.count() == 1)
        #expect(try await restarted.pendingModelInvocation(sessionID: sessionID) == pending)

        let final = try await restarted.resolvePendingModelInvocation(
            sessionID: sessionID,
            invocationID: pending.id,
            resolution: .completed(
                ModelTurn(content: "verified-response")
            )
        )

        #expect(await model.count() == 1)
        #expect(final.status == .completed)
        #expect(final.messages.last(where: { $0.role == .assistant })?.content == "verified-response")
        #expect(try await restarted.pendingModelInvocation(sessionID: sessionID) == nil)
    }
}

private struct LegacyModelInvocationKeyInput: Codable {
    let providerID: String
    let snapshotRevision: Int64
    let request: ModelRequest
}

private func makeStartedInvocationFixture(
    root: URL,
    sessionID: String = "model-manifest-fixture"
) async throws -> (
    root: URL,
    store: ApplicationSupportSessionStore,
    ledger: ModelInvocationLedger,
    snapshot: SessionSnapshot,
    request: ModelRequest,
    started: EffectRecord,
    pending: PendingModelInvocation
) {
    let store = ApplicationSupportSessionStore(rootURL: root)
    let message = AgentMessage(
        id: "user-fixture",
        role: .user,
        content: "fixture-secret-body",
        createdAt: Date(timeIntervalSince1970: 1)
    )
    let snapshot = SessionSnapshot(
        revision: 0,
        sessionID: sessionID,
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 1),
        messages: [message]
    )
    try await store.createSession(snapshot, events: [], effects: [])
    let request = ModelRequest(sessionID: sessionID, messages: [message], tools: [])
    let ledger = ModelInvocationLedger(store: store, now: { Date(timeIntervalSince1970: 2) })
    let decision = try await ledger.decision(
        request: request,
        snapshot: snapshot,
        snapshotRevision: snapshot.revision,
        providerID: "provider.fixture"
    )
    guard case let .invoke(pending, started) = decision else {
        throw AgentError.invariantViolation("Expected a new model invocation fixture.")
    }
    try await ledger.save(started)
    return (root, store, ledger, snapshot, request, started, pending)
}

@Test
func providerIndependentRecoveryDiscoversWithoutWriteAndPreparesOneExactWait() async throws {
    try await withModelInvocationTempRoot { root in
        let fixture = try await makeStartedInvocationFixture(root: root)
        let sessionID = fixture.snapshot.sessionID
        let revision = fixture.snapshot.revision
        let store = fixture.store
        let reader = try SessionRecoveryReader(
            runtimeStore: store, executionClaimStore: store,
            executionAuthority: SessionExecutionAuthority(), toolPacks: [], configuration: .agentDefault
        )
        let snapshotBefore = try #require(try await store.loadSnapshot(sessionID: sessionID))
        let eventsBefore = try await store.loadEvents(sessionID: sessionID)
        let receiptBefore = try #require(try await store.loadEffect(
            sessionID: sessionID, scope: .modelInvocation, key: fixture.pending.id))
        #expect(try await reader.pendingModelInvocation(sessionID: sessionID) == nil)

        let claim = try await store.acquireExecutionClaim(sessionID: sessionID)
        await #expect(throws: AgentError.sessionBusy(sessionID)) {
            _ = try await reader.discoverInterruptedModelInvocation(
                sessionID: sessionID, expectedRevision: revision)
        }
        try await store.releaseExecutionClaim(claim)

        let discovered = try #require(try await reader.discoverInterruptedModelInvocation(
            sessionID: sessionID, expectedRevision: revision))
        #expect(discovered == fixture.pending)
        #expect(try await store.loadSnapshot(sessionID: sessionID) == snapshotBefore)
        #expect(try await store.loadEvents(sessionID: sessionID) == eventsBefore)
        #expect(try await store.loadEffect(
            sessionID: sessionID, scope: .modelInvocation, key: discovered.id) == receiptBefore)

        await #expect(throws: AgentError.invariantViolation(
            "Model recovery preparation does not match a discovered invocation."
        )) {
            _ = try await reader.prepareModelInvocationRecovery(
                sessionID: sessionID, invocationID: "wrong-identity", expectedRevision: revision)
        }
        #expect(try await store.loadSnapshot(sessionID: sessionID) == snapshotBefore)
        #expect(try await store.loadEvents(sessionID: sessionID) == eventsBefore)

        let prepared = try await reader.prepareModelInvocationRecovery(
            sessionID: sessionID, invocationID: discovered.id, expectedRevision: discovered.snapshotRevision)
        #expect(prepared.revision == revision + 1)
        #expect(prepared.status == .waiting && prepared.waitState?.kind == .modelInvocation)
        #expect(prepared.waitState?.identifier == discovered.id)
        #expect(prepared.messages == snapshotBefore.messages)
        #expect(try await store.loadSnapshot(sessionID: sessionID) == prepared)
        #expect(try await reader.pendingModelInvocation(sessionID: sessionID) == discovered)
        #expect(try await reader.discoverInterruptedModelInvocation(
            sessionID: sessionID, expectedRevision: prepared.revision) == nil)
        #expect(try await store.loadEffect(
            sessionID: sessionID, scope: .modelInvocation, key: discovered.id) == receiptBefore)
        let preparedEvents = try await store.loadEvents(sessionID: sessionID)
        #expect(preparedEvents.filter { $0.kind == .waitEntered }.count == 1)

        await #expect(throws: AgentError.invariantViolation(
            "The conversation changed. Refresh before preparing model recovery."
        )) {
            _ = try await reader.prepareModelInvocationRecovery(
                sessionID: sessionID, invocationID: discovered.id, expectedRevision: revision)
        }
        #expect(try await store.loadSnapshot(sessionID: sessionID) == prepared)
        #expect(try await store.loadEvents(sessionID: sessionID) == preparedEvents)

        let resolved = try await reader.resolveModelInvocation(
            sessionID: sessionID, invocationID: discovered.id, resolution: .failed("Verified by the host."))
        #expect(resolved.snapshot.status == .failed && !resolved.requiresContinuation)
        #expect(try await store.loadEffect(
            sessionID: sessionID, scope: .modelInvocation, key: discovered.id)?.status == .failed)
    }
}

@Test(arguments: [false, true])
func providerIndependentRecoveryRefusesOlderOrMultipleReceipts(multiple: Bool) async throws {
    try await withModelInvocationTempRoot { root in
        let fixture = try await makeStartedInvocationFixture(root: root)
        let store = fixture.store
        let sessionID = fixture.snapshot.sessionID
        let reader = try SessionRecoveryReader(
            runtimeStore: store, executionClaimStore: store,
            executionAuthority: SessionExecutionAuthority(), toolPacks: [], configuration: .agentDefault
        )
        let expectedError: AgentError
        if multiple {
            let alternate = ModelRequest(
                sessionID: sessionID, messages: fixture.request.messages, tools: fixture.request.tools,
                metadata: ["fixture": .string("second active invocation")])
            let decision = try await fixture.ledger.decision(
                request: alternate, snapshot: fixture.snapshot, snapshotRevision: fixture.snapshot.revision,
                providerID: fixture.pending.providerID)
            guard case .invoke(_, let second) = decision else {
                Issue.record("Expected a second distinct invocation.")
                return
            }
            try await fixture.ledger.save(second)
            expectedError = .invariantViolation(
                "The session store cannot identify one unsettled model invocation for recovery.")
        } else {
            // Construct historical state where a previous writer changed the source revision.
            try await replaceFixtureMessages(fixture.snapshot.messages, snapshot: fixture.snapshot, store: store)
            expectedError = .effectLedgerFailure(
                "The unsettled model invocation belongs to an older or different session revision. Reconcile its original record before resuming.")
        }
        let current = try #require(try await store.loadSnapshot(sessionID: sessionID))
        let eventsBefore = try await store.loadEvents(sessionID: sessionID)
        await #expect(throws: expectedError) {
            _ = try await reader.discoverInterruptedModelInvocation(
                sessionID: sessionID, expectedRevision: current.revision)
        }
        await #expect(throws: expectedError) {
            _ = try await reader.prepareModelInvocationRecovery(
                sessionID: sessionID, invocationID: fixture.pending.id, expectedRevision: current.revision)
        }
        #expect(try await store.loadSnapshot(sessionID: sessionID) == current)
        #expect(try await store.loadEvents(sessionID: sessionID) == eventsBefore)
        #expect(try await store.loadEffect(
            sessionID: sessionID, scope: .modelInvocation, key: fixture.pending.id) == fixture.started)
    }
}

private func replaceFixtureMessages(
    _ messages: [AgentMessage],
    snapshot: SessionSnapshot,
    store: ApplicationSupportSessionStore
) async throws {
    let updated = SessionSnapshot(
        revision: snapshot.revision + 1,
        sessionID: snapshot.sessionID,
        title: snapshot.title,
        status: snapshot.status,
        createdAt: snapshot.createdAt,
        updatedAt: Date(timeIntervalSince1970: 3),
        messages: messages,
        artifacts: snapshot.artifacts,
        providerID: snapshot.providerID,
        modelID: snapshot.modelID,
        metadata: snapshot.metadata,
        contextCheckpoint: snapshot.contextCheckpoint,
        waitState: snapshot.waitState,
        failure: snapshot.failure,
        lastSignal: snapshot.lastSignal
    )
    try await store.commit(
        SessionPersistenceTransaction(
            snapshot: updated,
            delta: SessionPersistenceDelta(
                expectedRevision: snapshot.revision,
                messages: .replace(messages: messages)
            )
        )
    )
}

@Test
func modelInvocationStartedReceiptStoresReferencesAndUsesCanonicalRequestIdentity() async throws {
    try await withModelInvocationTempRoot { root in
        let fixture = try await makeStartedInvocationFixture(root: root, sessionID: "model-manifest-reference")

        let input = try fixture.started.input.canonicalString()
        #expect(fixture.started.input.objectValue?["schemaVersion"]?.stringValue == "native-agent.model-invocation/2")
        #expect(input.contains("user-fixture"))
        #expect(input.contains("fixture-secret-body") == false)

        let identity = LegacyModelInvocationKeyInput(
            providerID: "provider.fixture",
            snapshotRevision: fixture.snapshot.revision,
            request: fixture.request
        )
        let expected = "model-\(SHA256HexDigest.digest(try JSONValue.encode(identity).canonicalString()))"
        #expect(fixture.pending.id == expected)

        let hydrated = try await fixture.ledger.pending(
            sessionID: fixture.snapshot.sessionID,
            key: fixture.pending.id
        )
        #expect(hydrated.request == fixture.request)
    }
}

@Test
func modelInvocationHydrationRejectsMissingReferencedMessage() async throws {
    try await withModelInvocationTempRoot { root in
        let fixture = try await makeStartedInvocationFixture(root: root, sessionID: "model-manifest-missing")
        try await replaceFixtureMessages([], snapshot: fixture.snapshot, store: fixture.store)

        await #expect(throws: AgentError.self) {
            _ = try await fixture.ledger.pending(
                sessionID: fixture.snapshot.sessionID,
                key: fixture.pending.id
            )
        }
    }
}

@Test
func modelInvocationHydrationRejectsDigestMismatch() async throws {
    try await withModelInvocationTempRoot { root in
        let fixture = try await makeStartedInvocationFixture(root: root, sessionID: "model-manifest-digest")
        let changed = AgentMessage(
            id: "user-fixture",
            role: .user,
            content: "changed-body",
            createdAt: Date(timeIntervalSince1970: 1)
        )
        try await replaceFixtureMessages([changed], snapshot: fixture.snapshot, store: fixture.store)

        await #expect(throws: AgentError.self) {
            _ = try await fixture.ledger.pending(
                sessionID: fixture.snapshot.sessionID,
                key: fixture.pending.id
            )
        }
    }
}

@Test
func modelInvocationHydrationRejectsDuplicateMessageIDsWithoutTrap() async throws {
    try await withModelInvocationTempRoot { root in
        let fixture = try await makeStartedInvocationFixture(root: root, sessionID: "model-manifest-duplicate")
        let duplicate = AgentMessage(
            id: "user-fixture",
            role: .user,
            content: "duplicate-body",
            createdAt: Date(timeIntervalSince1970: 1)
        )
        try await replaceFixtureMessages(
            [fixture.snapshot.messages[0], duplicate],
            snapshot: fixture.snapshot,
            store: fixture.store
        )

        await #expect(throws: AgentError.self) {
            _ = try await fixture.ledger.pending(
                sessionID: fixture.snapshot.sessionID,
                key: fixture.pending.id
            )
        }
    }
}

@Test
func v2ReceiptRejectsDifferentDurableKey() async throws {
    try await withModelInvocationTempRoot { root in
        let fixture = try await makeStartedInvocationFixture(root: root, sessionID: "audit-v2-invalid-key")
        let original = fixture.started
        let corrupted = EffectRecord(
            sessionID: original.sessionID, scope: original.scope, key: "model-wrong-identity",
            effectType: original.effectType, status: original.status,
            createdAt: original.createdAt, updatedAt: original.updatedAt,
            input: original.input, metadata: original.metadata)
        try await fixture.ledger.save(corrupted)
        await #expect(throws: AgentError.self) {
            _ = try await fixture.ledger.pending(sessionID: original.sessionID, key: corrupted.key)
        }
    }
}

// Frozen full-body payloads emitted by the v1 writer's Codable field layout.
// Keep these literals independent of the current writer so a codec/key change is detectable.
private let v1InvocationInputJSON = #"""
{
  "providerID": "provider.test.counting",
  "request": {
    "deadline": {
      "attoseconds": 0,
      "seconds": 30
    },
    "limits": {
      "maxBinaryInputBytes": 16777216,
      "maxBinaryOutputBytes": 33554432,
      "maxBinaryOutputParts": 8,
      "maxBinaryParts": 8,
      "maxDeadline": {
        "attoseconds": 0,
        "seconds": 30
      },
      "maxDeltaBytes": 4096,
      "maxFrameBytes": 65536,
      "maxInputBytes": 131072,
      "maxMessageBytes": 16384,
      "maxMessages": 32,
      "maxOutputBytes": 16384,
      "version": "v1"
    },
    "maxOutputBytes": 16384,
    "messages": [
      {
        "content": "v1 persisted request body",
        "contentParts": [
          {
            "kind": "text",
            "text": "v1 persisted request body"
          }
        ],
        "createdAt": 1000,
        "id": "user-v1",
        "metadata": {},
        "role": "user",
        "toolCalls": []
      }
    ],
    "metadata": {
      "legacy": "request-metadata"
    },
    "modelID": "legacy-model",
    "outputFormat": {
      "text": {}
    },
    "requiredCapabilities": 3,
    "sessionID": "model-v1-compatibility",
    "tools": []
  },
  "snapshotRevision": 0
}
"""#
private let v1InvocationResultJSON = #"""
{
  "content": "v1 persisted response body",
  "contentParts": [
    {
      "kind": "text",
      "text": "v1 persisted response body"
    }
  ],
  "metadata": {
    "legacy": "response-metadata"
  },
  "reasoningSummary": "legacy reasoning summary",
  "responseID": "legacy-response-1",
  "stopReason": "stop",
  "toolCalls": [],
  "usage": {
    "inputTokens": 7,
    "outputTokens": 5,
    "totalTokens": 12
  }
}
"""#
private let v1InvocationKey = "model-3a7084937228bc6b496a005e892a9483c64e4e2230b45ab970559df3ee34e7d6"

private func makeV1InvocationFixture(
    root: URL,
    waiting: Bool = false,
    completed: Bool = false,
    input replacementInput: JSONValue? = nil,
    key replacementKey: String? = nil,
    result replacementResult: JSONValue? = nil
) async throws -> (
    root: URL,
    store: ApplicationSupportSessionStore,
    requestSnapshot: SessionSnapshot,
    request: ModelRequest,
    record: EffectRecord,
    expectedTurn: ModelTurn
) {
    let input = try JSONDecoder().decode(JSONValue.self, from: Data(v1InvocationInputJSON.utf8))
    let legacy = try input.decode(LegacyModelInvocationKeyInput.self)
    let result = try JSONDecoder().decode(JSONValue.self, from: Data(v1InvocationResultJSON.utf8))
    let expectedTurn = try result.decode(ModelTurn.self)
    let request = legacy.request
    let requestSnapshot = SessionSnapshot(
        revision: legacy.snapshotRevision,
        sessionID: request.sessionID,
        createdAt: Date(timeIntervalSince1970: 1),
        updatedAt: Date(timeIntervalSince1970: 1),
        messages: request.messages,
        providerID: legacy.providerID,
        modelID: request.modelID
    )
    let record = EffectRecord(
        sessionID: request.sessionID,
        scope: .modelInvocation,
        key: replacementKey ?? v1InvocationKey,
        effectType: "model_invocation",
        status: completed ? .completed : .started,
        createdAt: Date(timeIntervalSince1970: 2),
        updatedAt: Date(timeIntervalSince1970: completed ? 3 : 2),
        input: replacementInput ?? input,
        result: completed ? .some(replacementResult ?? result) : .none,
        metadata: [
            "providerID": .string(legacy.providerID),
            "snapshotRevision": .integer(legacy.snapshotRevision),
        ]
    )
    let snapshot = waiting ? SessionSnapshot(
        revision: 1,
        sessionID: request.sessionID,
        status: .waiting,
        createdAt: requestSnapshot.createdAt,
        updatedAt: Date(timeIntervalSince1970: 3),
        messages: request.messages,
        providerID: legacy.providerID,
        modelID: request.modelID,
        waitState: .modelInvocation(
            identifier: record.key,
            providerID: legacy.providerID,
            snapshotRevision: legacy.snapshotRevision,
            createdAt: Date(timeIntervalSince1970: 3)
        )
    ) : requestSnapshot
    let store = ApplicationSupportSessionStore(rootURL: root)
    do {
        // This uses the real SQLite store; no in-memory ledger or provider result is substituted.
        try await store.createSession(snapshot, events: [], effects: [record])
    } catch {
        throw error
    }
    return (root, store, requestSnapshot, request, record, expectedTurn)
}

@Test(arguments: [false, true])
func oldInvocationEnvelopeIsRejectedWithoutRewritingOrProviderExecution(completed: Bool) async throws {
    try await withModelInvocationTempRoot { root in
        let fixture = try await makeV1InvocationFixture(root: root, waiting: true, completed: completed)
        let reopened = ApplicationSupportSessionStore(rootURL: fixture.root)
        let original = try await reopened.loadSnapshot(sessionID: fixture.request.sessionID)
        let ledger = ModelInvocationLedger(store: reopened, now: { Date(timeIntervalSince1970: 4) })
        await #expect(throws: AgentError.self) {
            _ = try await ledger.pending(sessionID: fixture.request.sessionID, key: v1InvocationKey)
        }
        await #expect(throws: AgentError.self) {
            _ = try await ledger.decision(
                request: fixture.request, snapshot: fixture.requestSnapshot,
                snapshotRevision: 0, providerID: "provider.test.counting"
            )
        }
        let model = CountingModelClient()
        let coordinator = try SessionCoordinator(
            modelClient: model, approvalRouter: DenyAllApprovalRouter(), runtimeStore: reopened,
            toolPacks: [], configuration: .agentDefault
        )
        await #expect(throws: AgentError.self) {
            _ = try await coordinator.resolvePendingModelInvocation(
                sessionID: fixture.request.sessionID, invocationID: v1InvocationKey,
                resolution: .completed(fixture.expectedTurn)
            )
        }
        #expect(await model.count() == 0)
        #expect(try await reopened.loadSnapshot(sessionID: fixture.request.sessionID) == original)
        #expect(try await reopened.loadEffect(
            sessionID: fixture.request.sessionID, scope: .modelInvocation, key: v1InvocationKey
        ) == fixture.record)
    }
}

@Test(arguments: [false, true])
func completedInvocationRequiresCurrentResultEnvelope(missingSchema: Bool) async throws {
    try await withModelInvocationTempRoot { root in
        let fixture = try await makeStartedInvocationFixture(root: root)
        let result: JSONValue = missingSchema
            ? try JSONValue.encode(ModelTurn(content: "unsupported full-body result"))
            : .object(["schemaVersion": .string("native-agent.model-turn/99")])
        let completed = fixture.started.applying(.completed(
            effectType: "model_invocation", result: result,
            metadata: fixture.started.metadata, updatedAt: Date(timeIntervalSince1970: 3)
        ))
        try await fixture.ledger.save(completed)
        await #expect(throws: AgentError.self) {
            _ = try await fixture.ledger.decision(
                request: fixture.request, snapshot: fixture.snapshot,
                snapshotRevision: fixture.snapshot.revision, providerID: "provider.fixture"
            )
        }
        #expect(try await fixture.store.loadEffect(
            sessionID: fixture.request.sessionID, scope: .modelInvocation, key: fixture.pending.id
        ) == completed)
    }
}

@Test(arguments: ["missing-request", "wrong-key", "foreign-session"])
func v1MalformedStartedPayloadIsRejectedWithoutRewritingIt(_ corruption: String) async throws {
    try await withModelInvocationTempRoot { root in
        var input = try JSONDecoder().decode(JSONValue.self, from: Data(v1InvocationInputJSON.utf8))
        var key = v1InvocationKey
        switch corruption {
        case "missing-request":
            var object = try #require(input.objectValue)
            object.removeValue(forKey: "request")
            input = .object(object)
        case "wrong-key":
            key = "model-v1-wrong-key"
        case "foreign-session":
            var object = try #require(input.objectValue)
            var request = try #require(object["request"]?.objectValue)
            request["sessionID"] = .string("another-session")
            object["request"] = .object(request)
            input = .object(object)
            // A matching digest must not allow another session's full request to cross the boundary.
            key = "model-" + SHA256HexDigest.digest(try input.canonicalString())
        default:
            throw AgentError.invariantViolation("Unknown fixture corruption.")
        }
        let fixture = try await makeV1InvocationFixture(root: root, input: input, key: key)
        let reopened = ApplicationSupportSessionStore(rootURL: fixture.root)
        let ledger = ModelInvocationLedger(store: reopened, now: { Date(timeIntervalSince1970: 4) })
        await #expect(throws: AgentError.self) {
            _ = try await ledger.pending(sessionID: fixture.request.sessionID, key: key)
        }
        #expect(try await reopened.loadEffect(
            sessionID: fixture.request.sessionID, scope: .modelInvocation, key: key
        ) == fixture.record)
    }
}

@Test
func v1MalformedCompletedPayloadIsRejectedWithoutRewritingIt() async throws {
    try await withModelInvocationTempRoot { root in
        let fixture = try await makeV1InvocationFixture(
            root: root,
            completed: true, result: .object(["content": .integer(7)])
        )
        let reopened = ApplicationSupportSessionStore(rootURL: fixture.root)
        let ledger = ModelInvocationLedger(store: reopened, now: { Date(timeIntervalSince1970: 4) })
        await #expect(throws: AgentError.self) {
            _ = try await ledger.decision(
                request: fixture.request, snapshot: fixture.requestSnapshot,
                snapshotRevision: 0, providerID: "provider.test.counting"
            )
        }
        #expect(try await reopened.loadEffect(
            sessionID: fixture.request.sessionID, scope: .modelInvocation, key: v1InvocationKey
        ) == fixture.record)
    }
}


@Test
func finalAssistantAndCompletionSurviveInterruptionInOneSQLiteTransaction() async throws {
    try await withModelInvocationTempRoot { root in
        let store = AssistantCommitFailureStore(
            base: ApplicationSupportSessionStore(rootURL: root), failures: 0,
            failAfterFirstModelCommit: true
        )
        let model = CountingModelClient()
        let coordinator = try SessionCoordinator(
            modelClient: model, approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: store, toolPacks: []
        )
        let sessionID = "final-outcome-atomic"
        do {
            _ = try await coordinator.startSession(sessionID: sessionID, userPrompt: "hello")
            Issue.record("Expected interruption after the committed response")
        } catch let error as AgentError {
            guard case .persistenceFailure(let message) = error else { throw error }
            #expect(message.contains("after durable model outcome"))
        }
        let transaction = try #require(await store.modelTransactions().first)
        #expect(transaction.snapshot.status == .completed)
        #expect(transaction.snapshot.revision == transaction.delta.expectedRevision + 1)
        #expect(transaction.effects.filter { $0.status == .completed }.count == 1)

        let reopened = ApplicationSupportSessionStore(rootURL: root)
        let durable = try #require(try await reopened.loadSnapshot(sessionID: sessionID))
        #expect(durable.status == .completed)
        #expect(durable.messages.filter { $0.role == .assistant }.map(\.content) == ["response-1"])
        let restarted = try SessionCoordinator(
            modelClient: model, approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: reopened, toolPacks: []
        )
        await #expect(throws: AgentError.self) { _ = try await restarted.run(sessionID: sessionID) }
        #expect(await model.count() == 1)
        #expect(try await reopened.loadSnapshot(sessionID: sessionID) == durable)
    }
}

@Test
func reconciledAssistantAndCompletionSurviveInterruptionInOneSQLiteTransaction() async throws {
    try await withModelInvocationTempRoot { root in
        let store = AssistantCommitFailureStore(
            base: ApplicationSupportSessionStore(rootURL: root), failures: 0,
            failAfterFirstModelCommit: true
        )
        let model = OutcomeUnknownModelClient()
        let coordinator = try SessionCoordinator(
            modelClient: model, approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: store, toolPacks: []
        )
        let sessionID = "reconciled-outcome-atomic"
        await #expect(throws: ModelGenerationFailure.self) {
            _ = try await coordinator.startSession(sessionID: sessionID, userPrompt: "hello")
        }
        let pending = try #require(try await coordinator.pendingModelInvocation(sessionID: sessionID))
        do {
            _ = try await coordinator.resolvePendingModelInvocation(
                sessionID: sessionID, invocationID: pending.id,
                resolution: .completed(ModelTurn(content: "verified final response"))
            )
            Issue.record("Expected interruption after the reconciled response commit")
        } catch let error as AgentError {
            guard case .persistenceFailure(let message) = error else { throw error }
            #expect(message.contains("after durable model outcome"))
        }
        let transaction = try #require(await store.modelTransactions().first)
        #expect(transaction.snapshot.status == .completed)
        #expect(transaction.snapshot.waitState == nil)
        #expect(transaction.snapshot.revision == transaction.delta.expectedRevision + 1)
        let reopened = ApplicationSupportSessionStore(rootURL: root)
        let durable = try #require(try await reopened.loadSnapshot(sessionID: sessionID))
        #expect(durable.status == .completed)
        #expect(durable.messages.filter { $0.role == .assistant }.map(\.content) == ["verified final response"])
        #expect(try await reopened.loadEffect(
            sessionID: sessionID, scope: .modelInvocation, key: pending.id)?.status == .completed)
        let restarted = try SessionCoordinator(
            modelClient: model, approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: reopened, toolPacks: []
        )
        await #expect(throws: AgentError.self) { _ = try await restarted.run(sessionID: sessionID) }
        #expect(await model.count() == 1)
    }
}

@Test
func truncatedAssistantAndContinuationPromptSurviveInterruptionTogether() async throws {
    try await withModelInvocationTempRoot { root in
        let store = AssistantCommitFailureStore(
            base: ApplicationSupportSessionStore(rootURL: root), failures: 0,
            failAfterFirstModelCommit: true
        )
        let model = ScriptedModelClient(scriptedTurns: [
            ModelTurn(content: "partial", stopReason: .maxTokens),
            ModelTurn(content: "second partial", stopReason: .maxTokens),
            ModelTurn(content: "must not be invoked")
        ])
        let coordinator = try SessionCoordinator(
            modelClient: model, approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: store, toolPacks: []
        )
        let sessionID = "continued-outcome-atomic"
        do {
            _ = try await coordinator.startSession(
                sessionID: sessionID, userPrompt: "hello",
                responseContinuation: .truncatedResponseOnly(maxAdditionalTurns: 1)
            )
            Issue.record("Expected interruption after partial response and prompt commit")
        } catch let error as AgentError {
            guard case .persistenceFailure(let message) = error else { throw error }
            #expect(message.contains("after durable model outcome"))
        }
        let reopened = ApplicationSupportSessionStore(rootURL: root)
        let durable = try #require(try await reopened.loadSnapshot(sessionID: sessionID))
        #expect(durable.status == .running)
        #expect(durable.messages.suffix(2).map(\.role) == [.assistant, .user])
        #expect(durable.messages.last?.metadata[ResponseContinuationMetadata.syntheticRequestKey]?.boolValue == true)
        #expect(await model.callCount() == 1)
        let restarted = try SessionCoordinator(
            modelClient: model, approvalRouter: DenyAllApprovalRouter(),
            runtimeStore: reopened, toolPacks: []
        )
        let completed = try await restarted.run(sessionID: sessionID)
        #expect(completed.status == .completed)
        #expect(await model.callCount() == 2)
        #expect(completed.messages.filter {
            $0.metadata[ResponseContinuationMetadata.syntheticRequestKey]?.boolValue == true
        }.count == 1)
    }
}
