import Foundation
import RunoDomain

/// One host-authorized read is attached to the initial user message. The existing
/// pending tool call and result are the execution and recovery records.
package struct InitialTurnRead {
    enum State: Equatable {
        case pending
        case failed
        case succeeded
    }

    let userIndex: Int
    let call: ToolCall

    static func attached(to snapshot: SessionSnapshot) throws -> Self? {
        guard let userIndex = snapshot.messages.firstIndex(where: { $0.role == .user }),
              let reference = snapshot.messages[userIndex].metadata[TurnOrigin.initialReadKey]
        else { return nil }

        let kickoff = snapshot.messages.index(after: userIndex)
        guard let id = reference.stringValue, !id.isEmpty, kickoff < snapshot.messages.endIndex else {
            throw AgentError.invariantViolation("The initial read is missing its durable call.")
        }
        let message = snapshot.messages[kickoff]
        guard message.role == .assistant, message.content.isEmpty,
              message.metadata[TurnOrigin.hostToolKey] == .bool(true),
              message.metadata[TurnOrigin.initialReadKey] == reference,
              message.toolCalls.count == 1, let call = message.toolCalls.first, call.id == id else {
            throw AgentError.invariantViolation("The initial read did not match its host-issued call.")
        }
        return Self(userIndex: userIndex, call: call)
    }

    /// This classification is based on the existing durable source, not UI settings.
    package static func requiresOriginalModelForRetry(in snapshot: SessionSnapshot) -> Bool {
        guard snapshot.status == .failed, snapshot.failure?.isKnownRateLimitRejection == true else { return false }
        do {
            guard let read = try attached(to: snapshot) else { return false }
            return !read.hasNewUserTurn(in: snapshot)
        } catch {
            // Invalid origin must not become permission to redirect a rejected request.
            return true
        }
    }

    package static func requireProviderTransitionAllowed(in snapshot: SessionSnapshot) throws {
        // A new transition can change recipient scope even with the same provider/model IDs.
        // The ordinary retry is already pinned; it does not need a transition.
        guard !requiresOriginalModelForRetry(in: snapshot) else {
            throw AgentError.invariantViolation(
                "Retry this request with the original model. Start a new conversation to choose another model.")
        }
    }

    static func validate(_ call: ToolCall, registry: ToolRegistry) throws {
        guard let definition = registry.definition(named: call.name),
              let executor = registry.executor(named: call.name),
              executor.definition == definition,
              definition.effect == .readOnly, definition.approvalPolicy == .automatic,
              !definition.containsSensitiveData else {
            throw AgentError.invalidConfiguration("The initial tool call must be a registered automatic read.")
        }
        try ToolCallValidator().validate(call: call, against: definition)
    }

    private static let pendingFailure = AgentError.invariantViolation(
        "The initial read is still pending. Resume the current turn first.")

    static func requireNoPendingRead(in snapshot: SessionSnapshot) throws {
        guard let read = try attached(to: snapshot) else { return }
        if try read.state(in: snapshot) == .pending { throw pendingFailure }
    }

    /// Fork omits tool receipts and provenance. It may copy completed history or a
    /// separate later user turn, never the original unanswered required request.
    static func requireSettledForkPrefix(in snapshot: SessionSnapshot, count: Int) throws {
        guard let read = try attached(to: snapshot), count > read.userIndex else { return }
        let state = try read.state(in: snapshot)
        if state == .pending { throw pendingFailure }
        let prefixTail = snapshot.messages.prefix(count).dropFirst(read.userIndex + 2)
        if prefixTail.contains(where: isNewUserTurn) { return }
        guard state == .succeeded, let result = prefixTail.firstIndex(where: {
            $0.role == .tool && $0.toolCallID == read.call.id
        }), prefixTail.suffix(from: prefixTail.index(after: result)).contains(where: isSettledReply)
        else {
            throw AgentError.invariantViolation("This fork must include the settled first reply or a later user turn.")
        }
    }

    private static func isSettledReply(_ message: AgentMessage) -> Bool {
        guard message.role == .assistant, message.toolCalls.isEmpty,
              !TurnOrigin.hasToolProvenance(in: message.metadata) else { return false }
        let stop = ResponseContinuationController.normalizedStopReason(
            message.stopReason, metadata: message.metadata)
        guard stop != .maxTokens, stop != .toolUse else { return false }
        return message.contentParts.contains {
            guard let text = $0.text else { return true }
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func state(in snapshot: SessionSnapshot) throws -> State {
        let messages = snapshot.messages.dropFirst(userIndex + 2)
        let results = messages.filter { $0.role == .tool && $0.toolCallID == call.id }
        guard let result = results.first else { return .pending }
        guard results.count == 1, result.toolName == call.name,
              let isError = result.metadata["isError"]?.boolValue else {
            throw AgentError.invariantViolation("The initial read result did not match its host-issued call.")
        }
        return isError ? .failed : .succeeded
    }

    // A completed local read is insufficient if budgeting discarded the actual result.
    func requireRequestEvidence(in messages: [AgentMessage]) throws {
        guard let proposal = messages.firstIndex(where: {
            $0.role == .assistant && $0.toolCalls.contains(call)
        }), messages.dropFirst(proposal + 1).contains(where: {
            $0.role == .tool && $0.toolCallID == call.id && $0.toolName == call.name
                && $0.metadata["isError"] == .bool(false)
        }) else {
            throw AgentError.budgetExceeded("The required Skill read could not be retained in the model request.")
        }
    }

    private static func isNewUserTurn(_ message: AgentMessage) -> Bool {
        message.role == .user && !ResponseContinuationMetadata.isSyntheticContinuation(message)
    }

    func hasNewUserTurn(in snapshot: SessionSnapshot) -> Bool {
        snapshot.messages.dropFirst(userIndex + 2).contains(where: Self.isNewUserTurn)
    }

    func requireBeforeModel(in snapshot: SessionSnapshot) throws {
        let state = try state(in: snapshot)
        if state == .succeeded || (state == .failed && hasNewUserTurn(in: snapshot)) { return }
        throw AgentError.invalidToolCall("The required initial read did not complete successfully.")
    }
}
