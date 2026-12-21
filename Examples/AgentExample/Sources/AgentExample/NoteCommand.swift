import Foundation
import LanguageModelRuntime
import Runo

func noteAgent(runtime: ModelRuntime, root: URL, writer: NoteWriter) throws -> Agent {
    let file = root.appendingPathComponent("note.txt")
    let tool = AgentTool(name: "note.create", description: "Create the example note.",
        inputSchema: ToolSchema.object(properties: ["text": ToolSchema.string()], required: ["text"]),
        approvalPolicy: .requireApproval, effect: .mutation
    ) { input in try await writer.write(input, to: file) }
    let data = AgentDataStore.directory(root.appendingPathComponent("session"))
    return try Agent(modelRuntime: runtime, storage: data.storage, tools: [tool], approval: .deferToHost)
}

struct NoteCommand {
    let action: String
    let root: URL?
    private let argument: String
    var text: String { action == "prepare" ? argument : "Runo" }

    init(_ options: [String]) throws {
        let arity = ["--approve": 1, "--deny": 1, "prepare": 3, "inspect": 2,
                     "approve": 3, "approve-paused": 3, "deny": 3, "resume": 2, "confirm": 3]
        guard let first = options.first, arity[first] == options.count else {
            print("AgentExample --approve | --deny | prepare DIR TEXT | inspect DIR | (approve|approve-paused|deny) DIR REQUEST_ID | resume DIR | confirm DIR CALL_ID")
            exit(64)
        }
        action = first
        root = options.count > 1 ? URL(fileURLWithPath: options[1], isDirectory: true) : nil
        argument = options.count == 3 ? options[2] : ""
    }

    func execute(root: URL, runtime: ModelRuntime) async throws {
        let files = FileManager.default
        if action == "prepare" {
            try files.createDirectory(at: root, withIntermediateDirectories: false,
                                      attributes: [.posixPermissions: 0o700])
        } else if !files.fileExists(atPath: root.appendingPathComponent("session").path) {
            throw AgentError.invalidConfiguration("Expected an existing example directory.")
        }
        let writer = NoteWriter(pauseAfterWrite: action == "approve-paused")
        let agent = try noteAgent(runtime: runtime, root: root, writer: writer)
        let id = "example"
        switch action {
        case "prepare":
            _ = try await agent.run("Create a note.", sessionID: id)
        case "approve", "approve-paused", "deny":
            _ = try await agent.resolveApproval(sessionID: id, requestID: argument,
                decision: action == "deny" ? .denied(reason: "Example declined") : .approved(reason: nil))
        case "resume":
            _ = try await agent.resume(sessionID: id)
        case "confirm":
            let inspection = try await agent.inspectRecovery(sessionID: id)
            let pending = inspection.pendingToolEffects
            let url = root.appendingPathComponent("note.txt")
            guard pending.count == 1, let item = pending.first,
                  item.disposition == .reconciliationRequired, item.effectRecord?.status == .started,
                  item.call.name == "note.create", item.call.id == argument,
                  try NoteFile(url: url).matches(item.call.arguments.stringField("text")) else {
                throw AgentError.invariantViolation("No matching uncertain note write.")
            }
            _ = try await agent.resolveToolEffect(sessionID: id, callID: argument,
                resolution: .completed(.text(callID: argument, toolName: item.call.name, content: "saved")))
        case "inspect": break
        default: throw AgentError.invalidConfiguration("Unknown command.")
        }
        let inspection = try await agent.inspectRecovery(sessionID: id)
        let snapshot = inspection.snapshot
        let pending = try await agent.pendingApproval(sessionID: id)
        let receipt = try await agent.toolEffect(sessionID: id, callID: "note-1")
        if ["approve", "approve-paused", "confirm"].contains(action), receipt?.status != .completed {
            throw AgentError.invariantViolation("Note creation was not confirmed.")
        }
        let call = pending?.toolCall ?? inspection.pendingToolEffects.first?.call
        let state: [String: Any] = [
            "call": call?.id ?? "", "tool": call?.name ?? "",
            "text": try call?.arguments.stringField("text") ?? "",
            "pid": ProcessInfo.processInfo.processIdentifier,
            "status": snapshot.status.rawValue, "revision": snapshot.revision,
            "request": pending?.id ?? "", "receipt": receipt?.status.rawValue ?? "",
            "uncertain": inspection.requiresHostReconciliation, "processAttempts": await writer.attempts,
            "messages": snapshot.messages.count
        ]
        print(String(decoding: try JSONSerialization.data(withJSONObject: state, options: .sortedKeys), as: UTF8.self))
    }
}
