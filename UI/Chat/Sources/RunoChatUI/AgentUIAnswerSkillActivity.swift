import Foundation
import Runo
import RunoSkills
import RunoUI
import SwiftUI

/// Presentation-only evidence from the committed span of one visible response.
struct AgentUIAnswerSkillActivity: Equatable {
    let loadNames: [String]
    let reads: Int
    let failures: Int
    var loads: Int { loadNames.count }

    private enum Operation: String {
        case load = "load_skill"
        case read = "read_skill_file"
    }

    static func project(
        snapshot: SessionSnapshot, sessionID: String, answerID: String
    ) -> Self? {
        guard snapshot.sessionID == sessionID, snapshot.status == .completed,
              let answer = snapshot.messages.last,
              answer.id == answerID, isVisibleReply(answer) else { return nil }

        let beforeAnswer = snapshot.messages.dropLast()
        // A new user message or a separate visible assistant answer closes the previous span.
        guard let boundary = beforeAnswer.lastIndex(where: { $0.role == .user || isVisibleReply($0) })
        else { return nil }
        let start = beforeAnswer.index(after: boundary)
        var seenCalls = Set<String>()
        var claimed = Set<String>()
        var pending: [String: (operation: Operation, call: ToolCall)] = [:]
        var loadNames: [String] = []
        var reads = 0, failures = 0

        for message in beforeAnswer[start...] {
            if message.role == .assistant {
                for call in message.toolCalls {
                    guard !call.id.isEmpty, seenCalls.insert(call.id).inserted else { return nil }
                    guard let operation = Operation(rawValue: call.name) else { continue }
                    claimed.insert(call.id)
                    pending[call.id] = (operation, call)
                }
            } else if message.role == .tool {
                let operation = message.toolName.flatMap(Operation.init(rawValue:))
                guard let id = message.toolCallID, let request = pending.removeValue(forKey: id) else {
                    // Unrelated tools are outside this view. Unmatched/duplicate Skill results are not evidence.
                    if operation != nil || message.toolCallID.map(claimed.contains) == true { return nil }
                    continue
                }
                guard operation == request.operation, let failed = message.metadata["isError"]?.boolValue
                else { return nil }
                if failed {
                    // A rejected request is a recorded failure, not proof its executor ran.
                    failures += 1
                    continue
                }
                switch request.operation {
                case .load:
                    guard let skill = request.call.arguments.objectValue?["skill_name"]?.stringValue,
                          !skill.isEmpty, message.metadata["skillName"] == .string(skill),
                          let output = message.metadata["output"]?.objectValue,
                          output["cardKind"] == .string("skill.load"),
                          output["skillName"] == .string(skill) else { return nil }
                    loadNames.append(skill)
                case .read:
                    guard SkillRuntime.matchesRecordedSupportingFileRead(call: request.call, result: message)
                    else { return nil }
                    reads += 1
                }
            }
        }

        guard pending.isEmpty,
              claimed.isEmpty || !beforeAnswer[..<start].contains(where: { earlier in
                  earlier.toolCallID.map(claimed.contains) == true ||
                    earlier.toolCalls.contains { claimed.contains($0.id) }
              }) else { return nil }
        return .init(loadNames: loadNames, reads: reads, failures: failures)
    }

    private static func isVisibleReply(_ message: AgentMessage) -> Bool {
        message.role == .assistant && message.toolCalls.isEmpty &&
            !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct AgentUIAnswerSkillActivityButton: View {
    @AgentUILocalized private var l
    @Environment(\.agentUIStyle) private var style
    @State private var showsDetails = false
    let activity: AgentUIAnswerSkillActivity

    var body: some View {
        Button { showsDetails = true } label: {
            Label(l("skill.activity.title"), systemImage: "list.bullet.rectangle")
                .font(style.caption)
        }
        .buttonStyle(WorkspaceSecondaryStyle())
        .accessibilityIdentifier("runo.answerSkillActivity")
        .popover(isPresented: $showsDetails, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(l("skill.activity.title")).font(style.headline)
                if activity.loads == 0 && activity.reads == 0 { Text(l("skill.activity.none")) }
                if activity.loads > 0 {
                    Text(l("skill.activity.loads", activity.loads))
                    Text(verbatim: Set(activity.loadNames).sorted().joined(separator: ", "))
                        .font(style.caption).foregroundStyle(.secondary)
                }
                if activity.reads > 0 { Text(l("skill.activity.reads", activity.reads)) }
                if activity.failures > 0 { Text(l("skill.activity.failures", activity.failures)) }
            }
            .font(style.subheadline)
            .padding(20)
        }
    }
}
