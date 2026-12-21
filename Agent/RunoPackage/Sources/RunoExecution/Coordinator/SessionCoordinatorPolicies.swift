import Foundation
import RunoDomain

/// Local to the durable session. Never use caller metadata to choose an account.
enum ConversationScope {
    static let key = "native-agent.conversationScope"
    static let mismatch = AgentError.accessDenied(
        "The account changed. Start a new session or explicitly change the provider.")

    static func value(_ scope: UUID?) -> JSONValue? {
        scope.map { .string($0.uuidString) }
    }

    static func validate(_ snapshot: SessionSnapshot, _ scope: UUID?) throws {
        guard snapshot.metadata[key] == value(scope) else { throw mismatch }
    }
}

struct SessionStartInput: Sendable {
    let sessionID: String
    let userMessage: AgentMessage
    let systemPrompt: String?
    let title: String?
    let modelID: String?
    let metadata: [String: JSONValue]
    let providerID: String?
    let timestamp: Date

    init(
        sessionID: String,
        userMessage: AgentMessage,
        systemPrompt: String?,
        title: String?,
        modelID: String?,
        metadata: [String: JSONValue],
        providerID: String?,
        timestamp: Date
    ) {
        self.sessionID = sessionID
        self.userMessage = userMessage
        self.systemPrompt = systemPrompt
        self.title = title
        self.modelID = modelID
        self.metadata = metadata
        self.providerID = providerID
        self.timestamp = timestamp
    }

    init(
        sessionID: String,
        userPrompt: String,
        systemPrompt: String?,
        title: String?,
        modelID: String?,
        metadata: [String: JSONValue],
        requestMetadata: [String: JSONValue],
        providerID: String?,
        timestamp: Date
    ) {
        self.init(
            sessionID: sessionID,
            userMessage: AgentMessage(
                id: "session-start-user",
                role: .user,
                content: userPrompt,
                createdAt: timestamp,
                metadata: requestMetadata
            ),
            systemPrompt: systemPrompt,
            title: title,
            modelID: modelID,
            metadata: metadata,
            providerID: providerID,
            timestamp: timestamp
        )
    }
}

enum SessionSnapshotTransitions {
    static func makeStartedSession(
        input: SessionStartInput,
        idGenerator: @Sendable () -> String,
        initialReadMessage: AgentMessage? = nil
    ) -> SessionSnapshot {
        var messages: [AgentMessage] = []
        if let systemPrompt = normalizedSystemPrompt(input.systemPrompt) {
            messages.append(
                AgentMessage(
                    id: idGenerator(),
                    role: .system,
                    content: systemPrompt,
                    createdAt: input.timestamp
                )
            )
        }
        messages.append(
            AgentMessage(
                id: input.userMessage.id,
                role: input.userMessage.role,
                contentParts: input.userMessage.contentParts,
                createdAt: input.timestamp,
                toolCallID: input.userMessage.toolCallID,
                toolName: input.userMessage.toolName,
                toolCalls: input.userMessage.toolCalls,
                metadata: input.userMessage.metadata
            )
        )
        if let initialReadMessage { messages.append(initialReadMessage) }
        return SessionSnapshot(
            sessionID: input.sessionID,
            title: input.title,
            status: .running,
            createdAt: input.timestamp,
            updatedAt: input.timestamp,
            messages: messages,
            providerID: input.providerID,
            modelID: input.modelID,
            metadata: input.metadata,
            waitState: nil
        )
    }

    static func appendingUserPrompt(
        _ userPrompt: String,
        requestMetadata: [String: JSONValue],
        to snapshot: SessionSnapshot,
        messageID: String,
        timestamp: Date
    ) throws -> SessionReduction {
        try appendingUserMessage(
            AgentMessage(
                id: messageID,
                role: .user,
                content: userPrompt,
                createdAt: timestamp,
                metadata: requestMetadata
            ),
            to: snapshot,
            timestamp: timestamp
        )
    }

    static func appendingUserMessage(
        _ message: AgentMessage,
        to snapshot: SessionSnapshot,
        timestamp: Date
    ) throws -> SessionReduction {
        try InitialTurnRead.requireNoPendingRead(in: snapshot)
        return try SessionReducer.reduce(
            .appendUserPrompt(
                message,
                updatedAt: timestamp
            ),
            state: snapshot
        )
    }

    static func replacingMetadata(
        _ metadata: [String: JSONValue],
        in snapshot: SessionSnapshot
    ) throws -> SessionSnapshot {
        try SessionReducer.reduce(.replaceMetadata(metadata), state: snapshot).snapshot
    }

    static func resumeIfNeeded(
        _ snapshot: SessionSnapshot,
        timestamp: Date
    ) throws -> SessionReduction? {
        guard snapshot.status == .failed else {
            return nil
        }
        return try SessionReducer.reduce(.resume(updatedAt: timestamp), state: snapshot)
    }

    static func enteringWait(
        _ waitState: SessionWaitState,
        in snapshot: SessionSnapshot,
        timestamp: Date
    ) throws -> SessionReduction {
        try SessionReducer.reduce(
            .enterWait(waitState, updatedAt: timestamp),
            state: snapshot
        )
    }

    static func clearingWait(
        _ snapshot: SessionSnapshot,
        timestamp: Date
    ) throws -> SessionReduction {
        try SessionReducer.reduce(.clearWait(updatedAt: timestamp), state: snapshot)
    }

    static func receivingSignal(
        _ signal: SessionSignal,
        in snapshot: SessionSnapshot,
        timestamp: Date
    ) throws -> SessionReduction {
        try SessionReducer.reduce(
            .receiveSignal(signal, updatedAt: timestamp),
            state: snapshot
        )
    }

    static func resolvingWait(
        _ snapshot: SessionSnapshot,
        signal: SessionSignal? = nil,
        responseContinuation: ResponseContinuationPolicy?,
        timestamp: Date
    ) throws -> SessionReduction {
        try SessionReducer.reduce(
            .resolveWaitAndUpdateMetadata(
                signal: signal,
                metadata: ResponseContinuationMetadata.applying(
                    policy: responseContinuation,
                    to: snapshot.metadata
                ),
                updatedAt: timestamp
            ),
            state: snapshot
        )
    }

    static func timingOutWait(
        _ snapshot: SessionSnapshot,
        identifier: String,
        reason: String,
        timestamp: Date
    ) throws -> SessionReduction {
        guard snapshot.status == .waiting,
              let waitState = snapshot.waitState, waitState.identifier == identifier else {
            throw AgentError.sessionWaiting(snapshot.sessionID)
        }
        guard waitState.kind != .modelInvocation else {
            throw AgentError.invariantViolation(
                "A model invocation wait requires explicit reconciliation and cannot be timed out."
            )
        }
        return try SessionReducer.reduce(
            .fail(
                SessionFailure(
                    code: "wait_timed_out",
                    message: reason,
                    occurredAt: timestamp,
                    details: ["identifier": .string(identifier)]
                ),
                updatedAt: timestamp,
                reason: .waitTimedOut
            ),
            state: snapshot
        )
    }

    private static func normalizedSystemPrompt(_ prompt: String?) -> String? {
        guard let prompt else {
            return nil
        }
        return prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : prompt
    }
}
