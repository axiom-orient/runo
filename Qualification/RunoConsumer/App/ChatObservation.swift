import Foundation
import Runo

/// Accept one plain-text turn from this run, after a separate store read.
struct ChatObservation {
    let prompt: String
    let answer: String

    enum Outcome {
        case matched, differentAnswer, unconfirmed
    }

    func evaluate(displayed: SessionSnapshot, stored: SessionSnapshot, previous: SessionSnapshot?,
                  provider: String) -> Outcome {
        guard displayed == stored, stored.status == .completed, stored.providerID == provider,
              let model = stored.modelID, !model.isEmpty else { return .unconfirmed }
        if let previous {
            guard previous.sessionID == stored.sessionID, previous.revision < stored.revision,
                  previous.modelID == model, previous.providerID == provider,
                  stored.messages.starts(with: previous.messages) else { return .unconfirmed }
        }
        let appended = stored.messages.dropFirst(previous?.messages.count ?? 0)
        // The first committed conversation may start with the agent's instructions.
        let added = previous == nil ? appended.drop(while: { $0.role == .system }) : appended
        guard added.count == 2, let user = added.first, let reply = added.last,
              user.role == .user, user.content == prompt, reply.role == .assistant,
              reply.toolCalls.isEmpty, !reply.content.isEmpty else { return .unconfirmed }
        return reply.content.trimmingCharacters(in: .whitespacesAndNewlines) == answer ? .matched : .differentAnswer
    }
}
