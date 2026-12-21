import LanguageModelCore

/// One tool-call identifier identifies exactly one call in one session.
///
/// Tool outputs and durable effect records are matched by this identifier, so a
/// reused identifier makes them ambiguous: an old approval or completed result
/// could be replayed for a new call. The invariant is enforced before the
/// assistant turn is committed and before any approval or effect starts.
package enum ToolCallIdentityPolicy {
  package static func requireUnambiguousHistory(_ messages: [AgentMessage]) throws {
    var seen = Set<String>()
    for message in messages where message.role == .assistant {
      for call in message.toolCalls {
        guard seen.insert(call.id).inserted else { throw AgentError.ambiguousToolCallHistory }
      }
    }
  }

  package static func validate(
    _ calls: [ToolCall],
    against messages: [AgentMessage]
  ) throws {
    var used = Set<String>()
    for message in messages {
      if message.role == .assistant {
        used.formUnion(message.toolCalls.map(\.id))
      }
      if let id = message.toolCallID {
        used.insert(id)
      }
    }

    for call in calls {
      guard !call.id.isEmpty else {
        throw ModelGenerationFailure(
          .malformedEvent, "A tool call must carry a non-empty identifier."
        )
      }
      guard used.insert(call.id).inserted else {
        throw ModelGenerationFailure(
          .malformedEvent,
          "Tool call identifier \(call.id) is already used in this session."
        )
      }
    }
  }
}
