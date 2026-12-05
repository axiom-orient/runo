#if canImport(FoundationModels, _version: 2)
  import Foundation
  import FoundationModels
  import LanguageModelCore

  @available(iOS 27.0, macOS 27.0, visionOS 27.0, *)
  private struct FoundationToolHandoff: Error {
    let call: Transcript.ToolCall
  }

  @available(iOS 27.0, macOS 27.0, visionOS 27.0, *)
  private struct FoundationToolInstructions: DynamicInstructions {
    let instructions: String
    let tools: [FoundationToolSchema]
    var body: some DynamicInstructions {
      Instructions(instructions)
      tools
    }
  }

  @available(iOS 27.0, macOS 27.0, visionOS 27.0, *)
  private struct FoundationToolProfile: LanguageModelSession.DynamicProfile {
    let model: SystemLanguageModel
    let projected: FoundationToolRequest
    let tools: [FoundationToolSchema]
    let mode: FoundationModelsToolCallingMode

    private var nativeMode: GenerationOptions.ToolCallingMode {
      switch mode {
      case .automatic: tools.isEmpty ? .disallowed : .allowed
      case .required: .required
      case .disabled: .disallowed
      }
    }

    var body: some LanguageModelSession.DynamicProfile {
      LanguageModelSession.Profile {
        FoundationToolInstructions(instructions: projected.instructions, tools: tools)
      }
      .model(model)
      .samplingMode(.greedy)
      .toolCallingMode(nativeMode)
      .historyTransform { history in
        guard projected.resumesTool else { return history }
        return history.filter { entry in
          if case .prompt(let prompt) = entry {
            return !prompt.segments.allSatisfy { segment in
              if case .text(let text) = segment { return text.content.isEmpty }
              return false
            }
          }
          return true
        }
      }
      .transcriptErrorHandlingPolicy(.preserveTranscript)
      .onToolCall { call in throw FoundationToolHandoff(call: call) }
    }
  }

  @available(iOS 27.0, macOS 27.0, visionOS 27.0, *)
  extension FoundationModelsClient {
    static func liveToolSnapshots(
      model: SystemLanguageModel, request: ModelRequest,
      toolCallingMode: FoundationModelsToolCallingMode
    )
      -> FoundationSnapshotInvocation
    {
      let pair = AsyncThrowingStream<String, any Error>.makeStream()
      let task = Task { @MainActor () -> [ToolCall] in
        do {
          try Task.checkCancellation()
          let projected = try FoundationToolRequest(
            request,
            descriptor: ModelDescriptor(
              id: "system-language-model", providerID: "apple.foundation-models",
              capabilities: liveCapabilities))
          let tools = try request.tools.enumerated().map {
            try FoundationToolSchema($0.element, index: $0.offset)
          }
          let history = try toolHistory(projected.history)
          let session = LanguageModelSession(
            profile: FoundationToolProfile(
              model: model, projected: projected, tools: tools, mode: toolCallingMode),
            history: history)
          let historyCount = session.transcript.history.count
          var handoff: FoundationToolHandoff?
          var failure: (any Error)?
          do {
            for try await snapshot in session.streamResponse(to: projected.prompt) {
              guard !Task.isCancelled else { continue }
              if case .terminated = pair.continuation.yield(snapshot.content) {
                withUnsafeCurrentTask { $0?.cancel() }
              }
            }
          } catch let marker as FoundationToolHandoff {
            handoff = marker
          } catch let wrapped as LanguageModelSession.ToolCallError {
            if let marker = wrapped.underlyingError as? FoundationToolHandoff {
              handoff = marker
            } else {
              failure = wrapped
            }
          } catch { failure = error }
          await settle(session)
          try Task.checkCancellation()
          if let failure { throw failure }
          var calls: [ToolCall] = []
          if let handoff {
            var nativeCalls = session.transcript.history.dropFirst(historyCount).flatMap {
              entry -> [Transcript.ToolCall] in
              if case .toolCalls(let group) = entry { return Array(group) }
              return []
            }
            if !nativeCalls.contains(where: { $0.id == handoff.call.id }) {
              nativeCalls.append(handoff.call)
            }
            calls = try projectedCalls(nativeCalls, request: request)
          }
          pair.continuation.finish()
          return calls
        } catch {
          pair.continuation.finish(throwing: error)
          return []
        }
      }
      pair.continuation.onTermination = { @Sendable termination in
        if case .cancelled = termination { task.cancel() }
      }
      return FoundationSnapshotInvocation(
        snapshots: pair.stream, cancel: { task.cancel() },
        waitForCompletion: { _ = await task.value }, toolCalls: { await task.value })
    }

    static func projectedCalls(_ calls: [Transcript.ToolCall], request: ModelRequest) throws
      -> [ToolCall]
    {
      guard calls.count <= ModelToolContract.maximumCallsPerTurn else {
        throw ModelGenerationFailure(
          .limitExceeded, "Apple tool-call count exceeded the turn limit.")
      }
      let names = Set(request.tools.map(\.name))
      let result = try calls.map { call in
        guard names.contains(call.toolName), call.arguments.isComplete else {
          throw ModelGenerationFailure(
            .malformedEvent, "Apple model emitted an unknown tool or incomplete arguments.")
        }
        let json = call.arguments.jsonString
        guard json.utf8.count <= request.maxOutputBytes else {
          throw ModelGenerationFailure(
            .limitExceeded, "Apple tool arguments exceeded the output limit.")
        }
        let arguments = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
        guard arguments.objectValue != nil else {
          throw ModelGenerationFailure(.malformedEvent, "Apple tool arguments must be an object.")
        }
        return ToolCall(id: call.id, name: call.toolName, arguments: arguments)
      }
      try ModelTurn(content: "", toolCalls: result, stopReason: .toolUse)
        .validateGenerationContract(for: request)
      return result
    }

    static func toolHistory(_ history: [AgentMessage]) throws -> [Transcript.Entry] {
      var entries: [Transcript.Entry] = []
      for message in history {
        let text = Transcript.Segment.text(
          .init(id: "\(message.id)-text", content: message.content))
        switch message.role {
        case .user: entries.append(.prompt(.init(id: message.id, segments: [text])))
        case .assistant:
          if !message.content.isEmpty {
            entries.append(.response(.init(id: message.id, segments: [text])))
          }
          if !message.toolCalls.isEmpty {
            let calls = try message.toolCalls.map {
              Transcript.ToolCall(
                id: $0.id, toolName: $0.name,
                arguments: try GeneratedContent(json: $0.arguments.canonicalString()))
            }
            entries.append(.toolCalls(.init(id: "\(message.id)-tools", calls)))
          }
        case .tool:
          guard let id = message.toolCallID, let name = message.toolName else {
            throw ModelGenerationFailure(.invalidRequest, "Tool result identity missing.")
          }
          // Keep untrusted observations in toolOutput; never promote them to instructions.
          entries.append(.toolOutput(.init(id: id, toolName: name, segments: [text])))
        case .system:
          throw ModelGenerationFailure(
            .invalidRequest, "Instructions crossed the history boundary.")
        }
      }
      return entries
    }
  }
#endif
