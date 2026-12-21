import Foundation
import Testing
@testable import RunoDomain
@testable import RunoExecution
@testable import RunoStore
import RunoTestSupport

private func makeEffectLedgerRuntimeTempRoot() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
}

private actor ExecutionCounter {
    private var valueStorage = 0

    func increment() -> Int {
        valueStorage += 1
        return valueStorage
    }

    func value() -> Int {
        valueStorage
    }
}

private struct CountingToolPack: ToolPack {
    let packID = "toolpack.counting"
    let definition: ToolDefinition
    let counter: ExecutionCounter
    let includeArtifact: Bool

    func executors() -> [any ToolExecutor] {
        [
            ClosureToolExecutor(definition: definition) { call, _ in
                let invocation = await counter.increment()
                let artifacts: [ArtifactWriteRequest]
                if includeArtifact {
                    artifacts = [
                        ArtifactWriteRequest(
                            preferredFilename: "result-\(invocation).txt",
                            mimeType: "text/plain",
                            data: Data("artifact-\(invocation)".utf8)
                        )
                    ]
                } else {
                    artifacts = []
                }

                return .text(
                    callID: call.id,
                    toolName: call.name,
                    content: "applied-run-\(invocation)",
                    artifacts: artifacts
                )
            }
        ]
    }
}

private struct PreflightFailureToolPack: ToolPack {
    let packID = "toolpack.preflight-failure"
    let definition: ToolDefinition

    func executors() -> [any ToolExecutor] {
        [
            ClosureToolExecutor(definition: definition) { _, _ in
                throw ToolPreflightFailure(
                    code: .conflict,
                    operation: "notes.apply.preflight",
                    cause: "revision mismatch",
                    context: ["expected": "a", "actual": "b"]
                )
            }
        ]
    }
}

enum RejectedToolOriginFixture: CaseIterable, Equatable, Sendable {
    case typedLimit, metadataLimit, malformed, unexpected, tooMany, filtered

    var stopReason: ModelStopReason? {
        switch self {
        case .typedLimit: .maxTokens
        case .metadataLimit: nil
        case .malformed: .malformedToolCall
        case .unexpected: .unexpectedToolCall
        case .tooMany: .tooManyToolCalls
        case .filtered: .contentFilter
        }
    }

    var metadata: [String: JSONValue] {
        self == .metadataLimit ? ["finishReason": .string("length")] : [:]
    }

    var expectedModelFailure: ModelGenerationFailure {
        switch self {
        case .typedLimit, .metadataLimit:
            .init(.limitExceeded, "Model generation reached the token limit with tool calls.")
        case .malformed:
            .init(.malformedEvent, "Model reported unusable tool calls (malformedToolCall).")
        case .unexpected:
            .init(.malformedEvent, "Model reported unusable tool calls (unexpectedToolCall).")
        case .tooMany:
            .init(.limitExceeded, "Model generation exceeded the tool-call limit.")
        case .filtered:
            .init(.policyViolation, "Model stopped tool generation (contentFilter).")
        }
    }

    var expectedRestoredRejection: String {
        let name: String
        switch self {
        case .typedLimit, .metadataLimit:
            return "A tool call from a model response cut off at the token limit cannot be approved or started."
        case .malformed: name = "malformedToolCall"
        case .unexpected: name = "unexpectedToolCall"
        case .tooMany: name = "tooManyToolCalls"
        case .filtered: name = "contentFilter"
        }
        return "A tool call from a failed model response (\(name)) cannot be approved or started."
    }
}

@Test(arguments: RejectedToolOriginFixture.allCases)
func failedModelToolOriginCannotCommitToolCallOrRequestApproval(
    origin: RejectedToolOriginFixture
) async throws {
    let root = makeEffectLedgerRuntimeTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = ApplicationSupportSessionStore(rootURL: root)
    let approvalCount = ExecutionCounter()
    let executionCount = ExecutionCounter()
    let definition = ToolDefinition(
        name: "notes.apply", description: "Apply a synthetic note.", capabilityID: .files,
        inputSchema: ToolSchema.object(
            properties: ["content": ToolSchema.string(description: "Content")], required: ["content"]),
        approvalPolicy: .requireApproval)
    let call = ToolCall(id: "tool-terminal", name: definition.name, arguments: ["content": "alpha"])
    let failed = ModelTurn(content: "partial", toolCalls: [call], metadata: origin.metadata,
                           stopReason: origin.stopReason)
    let provider = ScriptedModelClient(scriptedTurns: [
        failed,
        ModelTurn(content: "Unsafe continuation would reach this provider turn.", stopReason: .stop),
    ])
    let coordinator = try SessionCoordinator(
        modelClient: provider,
        approvalRouter: ClosureApprovalRouter { _ in
            _ = await approvalCount.increment()
            return .approved(reason: "synthetic fixture")
        },
        runtimeStore: store,
        toolPacks: [CountingToolPack(definition: definition, counter: executionCount, includeArtifact: false)],
        configuration: .agentDefault)

    let rejected = "failed-tool-origin"
    await #expect(throws: origin.expectedModelFailure) {
        _ = try await coordinator.startSession(sessionID: rejected, userPrompt: "Apply a note.")
    }
    let snapshot = try #require(try await store.loadSnapshot(sessionID: rejected))
    let events = try await store.loadEvents(sessionID: rejected)
    #expect(snapshot.status == .failed && snapshot.failure?.code == origin.expectedModelFailure.code.rawValue)
    #expect(snapshot.waitState == nil)
    #expect(snapshot.messages.allSatisfy { $0.role != .assistant && $0.role != .tool })
    #expect(events.filter { $0.kind == .sessionFailed }.count == 1)
    #expect(!events.contains { [.assistantTurnAppended, .waitEntered, .approvalResolved, .toolResultAppended].contains($0.kind) })
    #expect(try await store.loadEffect(sessionID: rejected, scope: .approval, key: call.id) == nil)
    #expect(try await store.loadEffect(sessionID: rejected, scope: .toolCall, key: call.id) == nil)
    #expect(try await coordinator.pendingModelInvocation(sessionID: rejected) == nil)
    #expect(await approvalCount.value() == 0)
    #expect(await executionCount.value() == 0)
    #expect(await provider.recordedRequests().count == 1)

    let accepted = "tool-complete"
    let acceptedApprovals = ExecutionCounter()
    let acceptedExecutions = ExecutionCounter()
    let acceptedProvider = ScriptedModelClient(scriptedTurns: [
        // An authoritative typed outcome wins over conflicting metadata.
        ModelTurn(content: "tool", toolCalls: [call],
                  metadata: ModelStopReasonMetadata.applying(origin.stopReason ?? .maxTokens,
                                                            to: ["finishReason": .string("length")]),
                  stopReason: .toolUse),
        ModelTurn(content: "done", stopReason: .stop),
    ])
    let acceptedCoordinator = try SessionCoordinator(
        modelClient: acceptedProvider,
        approvalRouter: ClosureApprovalRouter { _ in
            _ = await acceptedApprovals.increment()
            return .approved(reason: "synthetic fixture")
        },
        runtimeStore: store,
        toolPacks: [CountingToolPack(definition: definition, counter: acceptedExecutions, includeArtifact: false)],
        configuration: .agentDefault)
    let complete = try await acceptedCoordinator.startSession(sessionID: accepted, userPrompt: "Apply a note.")
    #expect(complete.status == .completed)
    #expect(complete.messages.filter { $0.role == .tool }.map(\.content) == ["applied-run-1"])
    #expect(try await store.loadEffect(sessionID: accepted, scope: .approval, key: call.id)?.status == .completed)
    #expect(try await store.loadEffect(sessionID: accepted, scope: .toolCall, key: call.id)?.status == .completed)
    #expect(await acceptedApprovals.value() == 1)
    #expect(await acceptedExecutions.value() == 1)
    #expect(await acceptedProvider.recordedRequests().count == 2)
}

@Test
func mutatingToolRejectsReusedIDAndPreservesOriginalArtifact() async throws {
    let tempRoot = makeEffectLedgerRuntimeTempRoot()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let sessionID = "rejected-duplicate-call"
    let store = ApplicationSupportSessionStore(rootURL: tempRoot)
    let counter = ExecutionCounter()
    let definition = ToolDefinition(
        name: "notes.apply",
        description: "Apply a note update.",
        capabilityID: .files,
        inputSchema: ToolSchema.object(
            properties: [
                "content": ToolSchema.string(description: "Content")
            ],
            required: ["content"]
        ),
        approvalPolicy: .requireApproval
    )
    let repeatedCall = ToolCall(id: "call-1", name: definition.name, arguments: ["content": "alpha"])
    let provider = ScriptedModelClient(scriptedTurns: [
        ModelTurn(
            content: "apply once",
            toolCalls: [repeatedCall]
        ),
        ModelTurn(
            content: "apply again",
            toolCalls: [repeatedCall]
        ),
        ModelTurn(content: "done")
    ])

    let coordinator = try SessionCoordinator(
        modelClient: provider,
        approvalRouter: AllowAllApprovalRouter(),
        runtimeStore: store,
        toolPacks: [
            CountingToolPack(
                definition: definition,
                counter: counter,
                includeArtifact: true
            )
        ]
    )

    await #expect(throws: ModelGenerationFailure(
        .malformedEvent, "Tool call identifier \(repeatedCall.id) is already used in this session."
    )) {
        _ = try await coordinator.startSession(sessionID: sessionID, userPrompt: "apply")
    }
    let snapshot = try #require(try await store.loadSnapshot(sessionID: sessionID))
    let effect = try #require(try await store.loadEffect(sessionID: sessionID, scope: .toolCall, key: repeatedCall.id))
    let toolMessages = snapshot.messages.filter { $0.role == .tool }
    let events = try await store.loadEvents(sessionID: sessionID)

    #expect(snapshot.status == .failed)
    #expect(await counter.value() == 1)
    #expect(await provider.recordedRequests().count == 2)
    #expect(snapshot.messages.flatMap(\.toolCalls) == [repeatedCall])
    #expect(toolMessages.map(\.content) == ["applied-run-1"])
    #expect(toolMessages.first?.metadata["effectReplayed"]?.boolValue != true)
    #expect(events.filter { $0.kind == .toolResultAppended }.count == 1)
    #expect(snapshot.artifacts.count == 1)
    #expect(effect.status == .completed)
    let originalResult = try #require(toolMessages.first)
    #expect(effect.result?.objectValue?["message"] == (try JSONValue.encode(originalResult)))

    let artifactID = try #require(snapshot.artifacts.first?.id)
    let artifactData = try await coordinator.loadArtifact(sessionID: snapshot.sessionID, artifactID: artifactID)
    #expect(String(decoding: artifactData, as: UTF8.self) == "artifact-1")
}

@Test
func mutatingToolRequiresReconciliationWhenStartedEffectAlreadyExists() async throws {
    let tempRoot = makeEffectLedgerRuntimeTempRoot()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let store = ApplicationSupportSessionStore(rootURL: tempRoot)
    let counter = ExecutionCounter()
    let sessionID = "session-effect-started"
    let definition = ToolDefinition(
        name: "notes.apply",
        description: "Apply a note update.",
        capabilityID: .files,
        inputSchema: ToolSchema.object(
            properties: [
                "content": ToolSchema.string(description: "Content")
            ],
            required: ["content"]
        ),
        approvalPolicy: .requireApproval
    )
    let call = ToolCall(id: "call-1", name: definition.name, arguments: ["content": "alpha"])
    let provider = ScriptedModelClient(scriptedTurns: [
        ModelTurn(
            content: "apply once",
            toolCalls: [call]
        ),
        ModelTurn(content: "done")
    ])

    try await store.prepare()
    try await store.createSession(
        SessionSnapshot(
            sessionID: sessionID,
            status: .running,
            messages: [
                AgentMessage(id: "user-1", role: .user, content: "apply"),
                AgentMessage(
                    id: "assistant-1",
                    role: .assistant,
                    content: "apply once",
                    toolCalls: [call]
                )
            ]
        ), events: [], effects: [])
    try await store.saveEffect(
        EffectRecord(
            sessionID: sessionID,
            scope: .toolCall,
            key: call.id,
            effectType: definition.name,
            status: .started,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1),
            input: try JSONValue.encode(call)
        )
    )

    let coordinator = try SessionCoordinator(
        modelClient: provider,
        approvalRouter: AllowAllApprovalRouter(),
        runtimeStore: store,
        toolPacks: [
            CountingToolPack(
                definition: definition,
                counter: counter,
                includeArtifact: false
            )
        ],
        idGenerator: { sessionID }
    )

    let beforeRun = try #require(try await store.loadSnapshot(sessionID: sessionID))
    let providerCallsBeforeRun = await provider.callCount()
    await #expect(throws: AgentError.self) {
        _ = try await coordinator.run(sessionID: sessionID)
    }
    let afterRun = try #require(try await store.loadSnapshot(sessionID: sessionID))
    let effect = try #require(
        try await store.loadEffect(sessionID: sessionID, scope: .toolCall, key: call.id)
    )
    let inspection = try await coordinator.inspectRecovery(sessionID: sessionID)
    let item = try #require(inspection.pendingToolEffects.first)

    #expect(afterRun == beforeRun)
    #expect(afterRun.revision == beforeRun.revision)
    #expect(afterRun.messages == beforeRun.messages)
    #expect(afterRun.messages.contains(where: { $0.role == .tool }) == false)
    #expect(await counter.value() == 0)
    #expect(await provider.callCount() == providerCallsBeforeRun)
    #expect(effect.status == .started)
    #expect(inspection.requiresHostReconciliation)
    #expect(item.call == call)
    #expect(item.effectRecord?.status == .started)
    #expect(item.disposition == .reconciliationRequired)
}

@Test
func readOnlyToolsDoNotPersistEffectLedgerRecords() async throws {
    let tempRoot = makeEffectLedgerRuntimeTempRoot()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let store = ApplicationSupportSessionStore(rootURL: tempRoot)
    let counter = ExecutionCounter()
    let definition = ToolDefinition(
        name: "notes.preview",
        description: "Preview a note update.",
        capabilityID: .files,
        inputSchema: ToolSchema.object(
            properties: [
                "content": ToolSchema.string(description: "Content")
            ],
            required: ["content"]
        ),
        approvalPolicy: .automatic,
        effect: .readOnly
    )
    let first = ToolCall(id: "preview-1", name: definition.name, arguments: ["content": "alpha"])
    let second = ToolCall(id: "preview-2", name: definition.name, arguments: first.arguments)
    let provider = ScriptedModelClient(scriptedTurns: [
        ModelTurn(content: "preview once", toolCalls: [first]),
        ModelTurn(content: "preview again", toolCalls: [second]),
        ModelTurn(content: "done")
    ])

    let coordinator = try SessionCoordinator(
        modelClient: provider,
        approvalRouter: AllowAllApprovalRouter(),
        runtimeStore: store,
        toolPacks: [
            CountingToolPack(
                definition: definition,
                counter: counter,
                includeArtifact: false
            )
        ]
    )

    let snapshot = try await coordinator.startSession(userPrompt: "preview")
    let toolMessages = snapshot.messages.filter { $0.role == .tool }

    #expect(await counter.value() == 2)
    #expect(toolMessages.compactMap(\.toolCallID) == [first.id, second.id])
    #expect(toolMessages.map(\.content) == ["applied-run-1", "applied-run-2"])
    #expect(toolMessages.contains(where: { $0.metadata["effectReplayed"]?.boolValue == true }) == false)
    for call in [first, second] {
        #expect(try await store.loadEffect(sessionID: snapshot.sessionID, scope: .toolCall, key: call.id) == nil)
    }
}

private struct MismatchedResultToolPack: ToolPack {
    let packID = "toolpack.mismatched-result"
    let definition: ToolDefinition

    func executors() -> [any ToolExecutor] {
        [
            ClosureToolExecutor(definition: definition) { _, _ in
                ToolResult.text(
                    callID: "wrong-call",
                    toolName: "wrong.tool",
                    content: "must not be accepted",
                    artifacts: [
                        ArtifactWriteRequest(
                            preferredFilename: "must-not-exist.txt",
                            mimeType: "text/plain",
                            data: Data("must-not-exist".utf8)
                        )
                    ]
                )
            }
        ]
    }
}

@Test
func mismatchedToolResultIdentityKeepsStartedReceiptForReconciliation() async throws {
    let tempRoot = makeEffectLedgerRuntimeTempRoot()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let store = ApplicationSupportSessionStore(rootURL: tempRoot)
    let definition = ToolDefinition(
        name: "notes.apply",
        description: "Apply a note update.",
        capabilityID: .files,
        inputSchema: ToolSchema.object(properties: [:]),
        approvalPolicy: .automatic
    )
    let call = ToolCall(id: "call-identity", name: definition.name, arguments: .object([:]))
    let coordinator = try SessionCoordinator(
        modelClient: ScriptedModelClient(scriptedTurns: [
            ModelTurn(
                content: "apply",
                toolCalls: [call]
            ),
            ModelTurn(content: "must-not-run")
        ]),
        approvalRouter: AllowAllApprovalRouter(),
        runtimeStore: store,
        toolPacks: [MismatchedResultToolPack(definition: definition)]
    )

    await #expect(throws: AgentError.self) {
        _ = try await coordinator.startSession(
            sessionID: "mismatched-result-session",
            userPrompt: "apply"
        )
    }

    let snapshot = try await coordinator.loadSession(sessionID: "mismatched-result-session")
    let effect = try #require(
        try await store.loadEffect(
            sessionID: snapshot.sessionID,
            scope: .toolCall,
            key: call.id
        )
    )
    let inspection = try await coordinator.inspectRecovery(sessionID: snapshot.sessionID)
    let pending = try #require(inspection.pendingToolEffects.first)

    #expect(snapshot.status == .failed)
    #expect(snapshot.artifacts.isEmpty)
    #expect(snapshot.messages.contains(where: { $0.role == .tool }) == false)
    #expect(effect.status == .started)
    #expect(inspection.requiresHostReconciliation)
    #expect(pending.call == call)
    #expect(pending.effectRecord?.status == .started)
    #expect(pending.disposition == .reconciliationRequired)

    let artifactsDirectory = store.layout.artifactsDirectoryURL(sessionID: snapshot.sessionID)
    let artifactNames = try FileManager.default.contentsOfDirectory(atPath: artifactsDirectory.path)
    #expect(artifactNames.isEmpty)
}

@Test
func completedEffectReplayRejectsPayloadWhoseToolIdentityDoesNotMatchLedgerRecord() async throws {
    let tempRoot = makeEffectLedgerRuntimeTempRoot()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let store = ApplicationSupportSessionStore(rootURL: tempRoot)
    let definition = ToolDefinition(
        name: "notes.apply",
        description: "Apply a note update.",
        capabilityID: .files,
        inputSchema: ToolSchema.object(properties: [:]),
        approvalPolicy: .automatic
    )
    let call = ToolCall(id: "call-replay", name: definition.name, arguments: .object([:]))
    let invalidMessage = AgentMessage(
        role: .tool,
        content: "corrupt",
        toolCallID: "different-call",
        toolName: definition.name
    )
    let completionPayload: JSONValue = .object([
        "message": try JSONValue.encode(invalidMessage),
        "artifacts": .array([])
    ])

    try await store.prepare()
    try await store.createSession(
        SessionSnapshot(
            sessionID: "replay-integrity-session",
            status: .running
        ), events: [], effects: [])
    try await store.saveEffect(
        EffectRecord(
            sessionID: "replay-integrity-session",
            scope: .toolCall,
            key: call.id,
            effectType: definition.name,
            status: .completed,
            input: try JSONValue.encode(call),
            result: completionPayload
        )
    )

    let ledger = ToolEffectLedger(store: store, now: { Date(timeIntervalSince1970: 1) })
    await #expect(throws: AgentError.self) {
        _ = try await ledger.decision(
            for: call,
            definition: definition,
            sessionID: "replay-integrity-session"
        )
    }
}

@Test
func typedPreflightConflictCompletesFailedReceiptWithoutReconciliation() async throws {
    let tempRoot = makeEffectLedgerRuntimeTempRoot()
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    let store = ApplicationSupportSessionStore(rootURL: tempRoot)
    let definition = ToolDefinition(
        name: "notes.apply",
        description: "Apply a note update.",
        capabilityID: .files,
        inputSchema: ToolSchema.object(properties: [:]),
        approvalPolicy: .automatic
    )
    let call = ToolCall(id: "call-preflight", name: definition.name, arguments: .object([:]))
    let provider = ScriptedModelClient(scriptedTurns: [
        ModelTurn(content: "apply", toolCalls: [call]),
        ModelTurn(content: "handled")
    ])
    let coordinator = try SessionCoordinator(
        modelClient: provider,
        approvalRouter: AllowAllApprovalRouter(),
        runtimeStore: store,
        toolPacks: [PreflightFailureToolPack(definition: definition)]
    )

    let snapshot = try await coordinator.startSession(
        sessionID: "preflight-conflict-session",
        userPrompt: "apply"
    )
    let effect = try #require(
        try await store.loadEffect(sessionID: snapshot.sessionID, scope: .toolCall, key: call.id)
    )
    let toolMessage = try #require(snapshot.messages.last(where: { $0.role == .tool }))
    let inspection = try await coordinator.inspectRecovery(sessionID: snapshot.sessionID)

    #expect(snapshot.status == .completed)
    #expect(effect.status == .failed)
    #expect(toolMessage.metadata["errorCode"]?.stringValue == ToolFailureCode.conflict.rawValue)
    #expect(toolMessage.metadata["effectCertainty"]?.stringValue == EffectFailureCertainty.definiteFailure.rawValue)
    #expect(inspection.requiresHostReconciliation == false)
    #expect(inspection.pendingToolEffects.isEmpty)
    #expect(await provider.callCount() == 2)
}
