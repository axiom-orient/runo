import LanguageModelCore
import Runo
@testable import RunoChatUI
import Testing

struct AnswerSkillActivityTests {
    private let sessionID = "viewed-session"
    private let answer = AgentMessage(id: "current-answer", role: .assistant,
        content: "저는 그림 카드 도구를 사용합니다.")
    private let earlierAnswer = AgentMessage(id: "earlier-answer", role: .assistant,
        content: "Earlier answer")

    @Test func sameProseShowsOnlyCommittedResultsOfTheVisibleReply() throws {
        let previous = skill("past-load", operation: "load_skill")
        let history = [user("past-user"), assistant("past-call", [previous]), receipt(previous), earlierAnswer]
        let prefix = history + [user("current-user")]
        let silent = prefix + [answer]
        let load = skill("current-load", operation: "load_skill")
        let read = skill("current-read", operation: "read_skill_file")
        let rejected = skill("rejected-read", operation: "read_skill_file")
        let active = prefix + [
            assistant("load-call", [load]), receipt(load),
            assistant("read-calls", [read, rejected]), receipt(read), receipt(rejected, failed: true),
            answer,
        ]

        #expect(silent.last?.content == active.last?.content)
        #expect(activity(silent) == .init(loadNames: [], reads: 0, failures: 0))
        #expect(activity(active) == .init(loadNames: ["field-card"], reads: 1, failures: 1))
        // A separate visible response ends the span even without a new user message.
        #expect(activity(history + [answer]) == .init(loadNames: [], reads: 0, failures: 0))
    }

    @Test func ambiguousOrStaleTranscriptCannotAttestToASkillResult() {
        let load = skill("current-load", operation: "load_skill")
        let prefix = [user("current-user"), assistant("load-call", [load])]
        let success = receipt(load)
        let complete = prefix + [success, answer]
        #expect(activity(complete, session: "other-session") == nil)
        #expect(activity(complete, id: earlierAnswer.id) == nil)
        #expect(activity(complete, status: .running) == nil)
        #expect(activity(prefix + [answer]) == nil)
        #expect(activity(prefix + [success, success, answer]) == nil)
        #expect(activity(prefix + [receipt(load, resultName: "read_skill_file"), answer]) == nil)
        #expect(activity([user("current-user"), success, answer]) == nil)
        #expect(activity(prefix + [answer, success]) == nil)
        #expect(activity([user("current-user"), assistant(answer.id, [load])]) == nil)

        let read = skill("read-one-file", operation: "read_skill_file")
        let readPrefix = [user("current-user"), assistant("read-call", [read])]
        #expect(activity(readPrefix + [receipt(read, returnedPath: "references/other.txt"), answer]) == nil)
        #expect(activity(readPrefix + [receipt(read, digest: "not-a-digest"), answer]) == nil)
        #expect(activity(readPrefix + [receipt(read, digest: String(repeating: "0", count: 64)), answer]) == nil)
    }

    @Test @MainActor func interruptedTurnRequiresItsOwnCompletedMutationReceipt() async throws {
        let call = ToolCall(id: "synthetic-write", name: "files.commit", arguments: .object([:]))
        let proposal = assistant("write-proposal", [call])
        let output = AgentMessage(id: "result", role: .tool, content: "Synthetic result",
                                  toolCallID: call.id, toolName: call.name, metadata: ["isError": .bool(false)])
        let failure = SessionFailure(code: "cancelled", message: "Synthetic interruption")
        func interrupted(_ messages: [AgentMessage]) -> SessionSnapshot {
            .init(sessionID: sessionID, status: .failed, messages: messages, failure: failure)
        }
        func record(_ result: AgentMessage?, status: EffectStatus, owner: String? = nil) throws -> EffectRecord {
            .init(sessionID: owner ?? sessionID, scope: .toolCall, key: call.id, effectType: call.name, status: status,
                  input: try JSONValue.encode(call), result: try result.map {
                      .object(["message": try JSONValue.encode($0), "artifacts": .array([])])
                  })
        }
        let active = [user("current-user"), proposal, output]
        let confirmed = try record(output, status: .completed)
        #expect(await AgentUIController.confirmsInterruptedMutation(in: interrupted(active)) { id in
            id == call.id ? confirmed : nil
        })

        let notStarted = try record(nil, status: .started)
        let otherSession = try record(output, status: .completed, owner: "another-session")
        for rejected in [nil, notStarted, otherSession] as [EffectRecord?] {
            #expect(!(await AgentUIController.confirmsInterruptedMutation(in: interrupted(active)) { _ in rejected }))
        }

        let errorOutput = AgentMessage(id: output.id, role: .tool, content: output.content,
            toolCallID: call.id, toolName: call.name, metadata: ["isError": .bool(true)])
        let rejectedResult = try record(errorOutput, status: .completed)
        #expect(!(await AgentUIController.confirmsInterruptedMutation(
            in: interrupted([user("current-user"), proposal, errorOutput])) { _ in rejectedResult }))

        var oldLookups = 0
        #expect(!(await AgentUIController.confirmsInterruptedMutation(
            in: interrupted(active + [earlierAnswer, user("next-user")])) { _ in
                oldLookups += 1
                return confirmed
            }))
        #expect(oldLookups == 0)
    }

    private func activity(
        _ messages: [AgentMessage], session: String? = nil, id: String? = nil, status: SessionStatus = .completed
    ) -> AgentUIAnswerSkillActivity? {
        AgentUIAnswerSkillActivity.project(
            snapshot: .init(sessionID: sessionID, status: status, messages: messages),
            sessionID: session ?? sessionID, answerID: id ?? answer.id)
    }

    private func user(_ id: String) -> AgentMessage {
        .init(id: id, role: .user, content: "Prepare a handover note.")
    }

    private func assistant(_ id: String, _ calls: [ToolCall]) -> AgentMessage {
        // Nonempty assistant *proposal* is visible prose but is not a terminal answer.
        .init(id: id, role: .assistant, content: "Checking only.", toolCalls: calls)
    }

    private func skill(_ id: String, operation: String) -> ToolCall {
        var arguments: [String: JSONValue] = ["skill_name": .string("field-card")]
        if operation == "read_skill_file" {
            // The owning Skill path validator normalizes the requested separators and outer whitespace.
            arguments["path"] = .string(" references//shift.txt ")
        }
        return .init(id: id, name: operation, arguments: .object(arguments))
    }

    private func receipt(
        _ call: ToolCall, failed: Bool = false, resultName: String? = nil,
        returnedPath: String = "references/shift.txt", digest: String? = nil
    ) -> AgentMessage {
        let fileContent = "actual fixture text"
        var metadata: [String: JSONValue] = ["isError": .bool(failed)]
        if !failed {
            metadata["skillName"] = .string("field-card")
            if call.name == "read_skill_file" {
                let sha = digest ?? SHA256HexDigest.digest(fileContent)
                metadata["relativePath"] = .string(returnedPath)
                metadata["contentSHA256"] = .string(sha)
                metadata["output"] = .object([
                    "relativePath": .string(returnedPath), "content": .string(fileContent),
                    "characterOffset": .integer(0), "nextCharacterOffset": .null,
                    "totalCharacters": .integer(Int64(fileContent.count)), "byteCount": .integer(Int64(fileContent.utf8.count)),
                    "contentSHA256": .string(sha), "truncated": .bool(false),
                ])
            } else {
                metadata["output"] = .object(["cardKind": .string("skill.load"), "skillName": .string("field-card")])
            }
        }
        let rendered = failed ? "Fixture read failed." : (call.name == "read_skill_file" ? fileContent : "fixture instructions")
        return .init(id: call.id + "-result", role: .tool, content: rendered,
                     toolCallID: call.id, toolName: resultName ?? call.name, metadata: metadata)
    }
}
