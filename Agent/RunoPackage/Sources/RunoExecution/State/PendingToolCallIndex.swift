import RunoDomain

enum PendingToolCallOriginPolicy {
    struct Rejection {
        let reason: ModelStopReason
        let modelFailure: ModelGenerationFailure

        var detail: String {
            if reason == .maxTokens {
                return "A tool call from a model response cut off at the token limit cannot be approved or started."
            }
            return "A tool call from a failed model response (\(reason.rawValue)) cannot be approved or started."
        }
    }

    // Live turns and restored calls must resolve the same authoritative stop cause.
    static func rejection(
        stopReason: ModelStopReason?, metadata: [String: JSONValue]
    ) -> Rejection? {
        guard let reason = ResponseContinuationController.normalizedStopReason(stopReason, metadata: metadata)
        else { return nil }

        let failure: ModelGenerationFailure
        switch reason {
        case .maxTokens:
            failure = .init(.limitExceeded, "Model generation reached the token limit with tool calls.")
        case .malformedToolCall, .unexpectedToolCall:
            failure = .init(.malformedEvent, "Model reported unusable tool calls (\(reason.rawValue)).")
        case .tooManyToolCalls:
            failure = .init(.limitExceeded, "Model generation exceeded the tool-call limit.")
        case .refusal, .safety, .contentFilter, .recitation:
            failure = .init(.policyViolation, "Model stopped tool generation (\(reason.rawValue)).")
        case .stop, .toolUse, .other:
            return nil
        }
        return Rejection(reason: reason, modelFailure: failure)
    }
}

package enum PendingToolCallIndex {
    struct Entry {
        let call: ToolCall
        let rejection: PendingToolCallOriginPolicy.Rejection?
    }

    package static func calls(in snapshot: SessionSnapshot) throws -> [ToolCall] {
        try entries(in: snapshot).map(\.call)
    }

    static func entries(in snapshot: SessionSnapshot) throws -> [Entry] {
        try ToolCallIdentityPolicy.requireUnambiguousHistory(snapshot.messages)
        let resolvedCallIDs = Set(
            snapshot.messages
                .filter { $0.role == .tool }
                .compactMap(\.toolCallID)
        )

        var pending: [Entry] = []
        for message in snapshot.messages where message.role == .assistant && !message.toolCalls.isEmpty {
            let rejection = PendingToolCallOriginPolicy.rejection(
                stopReason: message.stopReason, metadata: message.metadata)
            for call in message.toolCalls where !resolvedCallIDs.contains(call.id) {
                pending.append(Entry(call: call, rejection: rejection))
            }
        }
        return pending
    }

    static func call(
        id: String,
        in snapshot: SessionSnapshot
    ) throws -> ToolCall {
        try entry(id: id, in: snapshot).call
    }

    static func entry(id: String, in snapshot: SessionSnapshot) throws -> Entry {
        guard let entry = try entries(in: snapshot).first(where: { $0.call.id == id }) else {
            throw AgentError.notFound("No pending tool call with identifier \(id).")
        }
        return entry
    }
}
