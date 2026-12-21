import Foundation
import Runo
import LanguageModelRuntime

// Only the model is scripted. The approval, tool, storage and ledger use the public SDK.
struct NoteModel: ModelClient {
    let providerID = "example.local"
    let call: ToolCall

    init(text: String = "Runo") {
        call = ToolCall(id: "note-1", name: "note.create", arguments: ["text": .string(text)])
    }

    func generate(request: ModelRequest) -> ModelTurn {
        if let observation = request.messages.last, observation.role == .tool {
            return ModelTurn(content: observation.content)
        }
        return ModelTurn(content: "", toolCalls: [call])
    }

    func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        AsyncThrowingStream { stream in
            stream.yield(.started(descriptor: nil))
            stream.yield(.completed(generate(request: request)))
            stream.finish()
        }
    }
}

actor NoteWriter {
    private(set) var attempts = 0
    let pauseAfterWrite: Bool

    init(pauseAfterWrite: Bool = false) {
        self.pauseAfterWrite = pauseAfterWrite
    }

    func write(_ input: JSONValue, to file: URL) throws -> JSONValue {
        attempts += 1
        let text = try input.stringField("text")
        try NoteFile(url: file).create(text)
        if pauseAfterWrite {
            // The host may kill this process after the file exists but before the tool returns.
            FileHandle.standardOutput.write(Data("written-before-receipt\n".utf8))
            _ = readLine()
        }
        return ["content": "saved"]
    }
}

func runExample(approve: Bool, runtime: ModelRuntime, model: NoteModel) async throws -> Int {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("note.txt")
    let writer = NoteWriter()
    func openAgent() throws -> Agent {
        try noteAgent(runtime: runtime, root: root, writer: writer)
    }

    let session = "example"
    let waiting = try await openAgent().run("Create a note.", sessionID: session)
    guard waiting.status == .waiting, await writer.attempts == 0,
          !FileManager.default.fileExists(atPath: file.path) else {
        throw AgentError.invariantViolation("Expected a pending operation without a file.")
    }
    let agent = try openAgent()
    guard let pending = try await agent.pendingApproval(sessionID: session),
          pending.id == waiting.snapshot.waitState?.identifier, pending.toolCall == model.call else {
        throw AgentError.invariantViolation("Approval identity changed.")
    }
    let result = try await agent.resolveApproval(sessionID: session, requestID: pending.id,
        decision: approve ? .approved(reason: nil) : .denied(reason: "Example declined"))
    guard result.status == .completed else { throw AgentError.invariantViolation("Session incomplete.") }
    let reopened = try openAgent()
    do {
        _ = try await reopened.resolveApproval(sessionID: session, requestID: pending.id,
                                               decision: .approved(reason: nil))
        throw AgentError.invariantViolation("Reused approval was accepted.")
    } catch AgentError.sessionWaiting(let id) where id == session {
        // The terminal session no longer has a pending approval.
    }
    let attempts = await writer.attempts
    let receipt = try await reopened.toolEffect(sessionID: session, callID: model.call.id)
    if approve {
        guard attempts == 1, receipt?.status == .completed, result.output == "saved",
              try String(contentsOf: file, encoding: .utf8) == "Runo" else {
            throw AgentError.invariantViolation("The approved write was not confirmed.")
        }
    } else {
        guard attempts == 0, !FileManager.default.fileExists(atPath: file.path) else {
            throw AgentError.invariantViolation("A declined write was attempted.")
        }
    }
    return attempts
}

func main() async throws {
    let options = Array(CommandLine.arguments.dropFirst())
    let command = try NoteCommand(options)
    let model = NoteModel(text: command.text)
    let runtime = try ModelRuntime(id: .init(rawValue: "example.runtime"), client: model,
        descriptor: .init(id: "notes", providerID: model.providerID,
                          capabilities: [.textInput, .textOutput, .toolCalls], contextWindowTokens: 8_192))
    do {
        if let root = command.root {
            try await command.execute(root: root, runtime: runtime)
        } else {
            let approve = command.action == "--approve"
            let attempts = try await runExample(approve: approve, runtime: runtime, model: model)
            print("completed approved=\(approve) writes=\(attempts) replay=rejected")
        }
    } catch {
        try await runtime.shutdown()
        throw error
    }
    try await runtime.shutdown()
}

do {
    try await main()
} catch {
    print("AgentExample failed: \(error)")
    exit(1)
}
