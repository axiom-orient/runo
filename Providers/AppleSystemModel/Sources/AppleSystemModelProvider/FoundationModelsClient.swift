import Foundation
import LanguageModelCore
import LanguageModelRuntime

#if canImport(FoundationModels)
  import FoundationModels
#endif

public enum FoundationModelsAvailability: Sendable, Equatable {
  case available
  case deviceNotEligible
  case appleIntelligenceNotEnabled
  case modelNotReady

  public var unavailableReason: String? {
    switch self {
    case .available: nil
    case .deviceNotEligible: "This device is not eligible for Apple Foundation Models."
    case .appleIntelligenceNotEnabled: "Apple Intelligence is not enabled."
    case .modelNotReady: "Apple Foundation Models is not ready."
    }
  }
}

/// Separate EOF from producer settlement. Only the live SDK constructor is
/// public through the provider factory; injection below is internal test scope.
struct FoundationSnapshotInvocation: Sendable {
  let snapshots: AsyncThrowingStream<String, any Error>
  let cancel: @Sendable () -> Void
  struct Completion: Sendable {
    var calls: [ToolCall] = []
    var usage: ModelUsage?
  }

  let finish: @Sendable () async throws -> Completion

  init(snapshots: AsyncThrowingStream<String, any Error>, producer: Task<Completion, Never>) {
    self.snapshots = snapshots
    self.cancel = { producer.cancel() }
    self.finish = { await producer.value }
  }

  init(
    snapshots: AsyncThrowingStream<String, any Error>,
    cancel: @escaping @Sendable () -> Void,
    waitForCompletion: @escaping @Sendable () async throws -> Void,
    toolCalls: @escaping @Sendable () async -> [ToolCall] = { [] }
  ) {
    self.snapshots = snapshots
    self.cancel = cancel
    self.finish = {
      try await waitForCompletion()
      return Completion(calls: await toolCalls())
    }
  }
}

struct FoundationModelsClient: ModelClientWithOwnedInvocation, Sendable {
  static let defaultProviderID = "apple.foundation-models"
  static let systemModelID = "system-language-model"
  let providerID: String
  let modelDescriptor: ModelDescriptor?
  private let availabilitySource: @Sendable () -> FoundationModelsAvailability
  private enum Input: Sendable {
    case text(ModelTextRequest)
    case tools(FoundationToolRequest)
  }

  private typealias Producer = @Sendable () -> FoundationSnapshotInvocation
  private let prepareResponse:
    @Sendable (Input, ModelRequest, FoundationModelsToolCallingMode) async throws -> Producer
  private let toolCallingMode: @Sendable (ModelRequest) -> FoundationModelsToolCallingMode

  #if canImport(FoundationModels)
    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    init(
      model: SystemLanguageModel = .default,
      providerID: String = FoundationModelsClient.defaultProviderID,
      modelDescriptor: ModelDescriptor? = nil,
      toolCallingMode: @escaping @Sendable (ModelRequest) -> FoundationModelsToolCallingMode = {
        _ in .automatic
      }
    ) {
      self.providerID = providerID
      self.modelDescriptor = modelDescriptor ?? Self.systemDescriptor(providerID: providerID)
      self.availabilitySource = { Self.availability(of: model) }
      self.toolCallingMode = toolCallingMode
      self.prepareResponse = { input, request, mode in
        switch input {
        case .text(let text):
          let conversation = try Self.conversation(from: text)
          try await Self.checkContext(model: model, history: conversation.transcript, prompt: conversation.prompt)
          return { Self.liveSnapshots(model: model, conversation: conversation) }
        case .tools(let projected):
          #if canImport(FoundationModels, _version: 2)
            if #available(iOS 27, macOS 27, visionOS 27, *) {
              let tools = try request.tools.enumerated().map {
                try FoundationToolSchema($0.element, index: $0.offset)
              }
              let history = try Self.toolHistory(projected.history)
              return {
                Self.liveToolSnapshots(model: model, request: request, projected: projected,
                                       tools: tools, history: history, toolCallingMode: mode)
              }
            }
          #endif
          throw ModelGenerationFailure(.sourceUnavailable, "Apple tool calls require OS 27 and FoundationModels 2.")
        }
      }
    }

  #endif
  init(
    providerID: String = FoundationModelsClient.defaultProviderID, modelDescriptor: ModelDescriptor? = nil,
    availability: @escaping @Sendable () -> FoundationModelsAvailability,
    responses: @escaping @Sendable (ModelRequest) -> FoundationSnapshotInvocation,
    toolCallingMode: @escaping @Sendable (ModelRequest) -> FoundationModelsToolCallingMode = { _ in
      .automatic
    }
  ) {
    self.providerID = providerID
    self.modelDescriptor = modelDescriptor
    self.availabilitySource = availability
    self.prepareResponse = { _, request, _ in { responses(request) } }
    self.toolCallingMode = toolCallingMode
  }
  var availability: FoundationModelsAvailability { availabilitySource() }

  func generate(request: ModelRequest) async throws -> ModelTurn {
    let owned = invocation(request: request, onStarted: {})
    return try await withTaskCancellationHandler {
      do {
        var collector = try ModelStreamCollector(request: request)
        for try await event in owned.events { try collector.receive(event) }
        try await owned.waitForCompletion()
        try Task.checkCancellation()
        return try collector.finish()
      } catch {
        try await owned.cancelAndDrain()
        if Task.isCancelled {
          throw ModelGenerationFailure(.cancelled, "Model generation was cancelled.")
        }
        throw error
      }
    } onCancel: {
      owned.cancel()
    }
  }

  func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
    invocation(request: request, onStarted: {}).events
  }

  func invocation(request: ModelRequest, onStarted: @escaping @Sendable () -> Void)
    -> ModelClientInvocation
  {
    let pair = AsyncThrowingStream<ModelEvent, any Error>.makeStream()
    let task = Task {
      do {
        try Task.checkCancellation()
        let descriptor =
          modelDescriptor
          ?? ModelDescriptor(
            id: request.modelID ?? Self.systemModelID,
            providerID: providerID, capabilities: [.textInput, .textOutput, .streaming])
        let input: Input
        if descriptor.capabilities.contains(.toolCalls) && request.effectiveRequiredCapabilities.contains(.toolCalls) {
          input = .tools(try FoundationToolRequest(request, descriptor: descriptor))
        } else {
          input = .text(try ModelTextRequest(request, descriptor: descriptor))
        }
        let mode = toolCallingMode(request)
        if case .required = mode {
          guard !request.tools.isEmpty, descriptor.capabilities.contains(.toolCalls) else {
            throw ModelGenerationFailure(
              .invalidRequest, "Required Apple tool calling needs registered tools on OS 27.")
          }
        }
        guard availabilitySource() == .available else {
          throw ModelGenerationFailure(
            .sourceUnavailable, "Apple on-device Foundation Models is unavailable.")
        }
        let start = try await prepareResponse(input, request, mode)
        try Task.checkCancellation()
        // No generation has started while projecting history or checking the input budget.
        onStarted()
        pair.continuation.yield(.started(descriptor: modelDescriptor))
        let native = start()
        try await withTaskCancellationHandler {
          var accumulator = ModelTextSnapshotAccumulator(request: request)
          var receivedSnapshot = false
          do {
            for try await snapshot in native.snapshots {
              try Task.checkCancellation()
              receivedSnapshot = true
              for delta in try accumulator.receive(snapshot) {
                if case .terminated = pair.continuation.yield(.textDelta(delta)) {
                  throw CancellationError()
                }
              }
            }
          } catch {
            native.cancel()
            _ = try await Self.join(native)
            throw error
          }
          let completion = try await Self.join(native)
          let calls = completion.calls
          try Task.checkCancellation()
          if case .required = mode, calls.isEmpty {
            throw ModelGenerationFailure(
              .malformedEvent, "Apple model did not return the required tool call.")
          }
          if case .disabled = mode, !calls.isEmpty {
            throw ModelGenerationFailure(
              .malformedEvent, "Apple model emitted a disabled tool call.")
          }
          if !calls.isEmpty, !receivedSnapshot { _ = try accumulator.receive("") }
          let turn = ModelTurn(
            content: try accumulator.finish(), toolCalls: calls, usage: completion.usage,
            stopReason: calls.isEmpty ? nil : .toolUse)
          try turn.validateGenerationContract(for: request)
          guard calls.allSatisfy({ call in request.tools.contains { $0.name == call.name } })
          else {
            throw ModelGenerationFailure(
              .malformedEvent, "Apple model emitted an unregistered tool call.")
          }
          pair.continuation.yield(.completed(turn))
          pair.continuation.finish()
        } onCancel: {
          native.cancel()
        }
      } catch let failure as ModelExecutorDrainFailure {
        pair.continuation.finish(throwing: failure)
        throw failure
      } catch {
        pair.continuation.finish(throwing: Self.mapFailure(error))
      }
    }
    pair.continuation.onTermination = { termination in
      if case .cancelled = termination { task.cancel() }
    }
    return ModelClientInvocation(
      events: pair.stream, cancel: { task.cancel() },
      waitForCompletion: { try await task.value })
  }

  private static func join(_ native: FoundationSnapshotInvocation) async throws -> FoundationSnapshotInvocation.Completion {
    do { return try await native.finish() } catch {
      throw ModelExecutorDrainFailure("Apple SDK snapshot producer did not prove completion.")
    }
  }

  private static func mapFailure(_ error: any Error) -> any Error {
    if error is CancellationError {
      return ModelGenerationFailure(.cancelled, "Model generation was cancelled.")
    }
    if let failure = error as? any ModelClientFailure { return failure }
    #if canImport(FoundationModels, _version: 2)
      if #available(iOS 27.0, macOS 27.0, visionOS 27.0, *) {
        // Availability can succeed before the OS service rejects generation. Never
        // expose arbitrary userInfo, prompts or localized error descriptions.
        let native = error as NSError
        let managerDomain = "ModelManagerServices.ModelManagerError"
        let causes = native.domain == "FoundationModels.LanguageModelError"
          ? native.underlyingErrors.map { $0 as NSError } : [native]
        if let service = causes.first(where: { $0.domain == managerDomain }) {
          return ModelGenerationFailure(.transportFailure,
            "Apple on-device generation failed (ModelManager error \(service.code)).")
        }
        if let failure = error as? FoundationModels.LanguageModelError {
          switch failure {
          case .contextSizeExceeded:
            return ModelGenerationFailure(
              .limitExceeded, "Apple model context window was exceeded.")
          case .guardrailViolation, .refusal:
            return ModelGenerationFailure(
              .policyViolation, "Apple model policy rejected the request.")
          case .unsupportedCapability, .unsupportedTranscriptContent, .unsupportedGenerationGuide:
            return ModelGenerationFailure(
              .invalidRequest,
              "Apple model does not support the requested capability, history, or guide.")
          case .unsupportedLanguageOrLocale:
            return ModelGenerationFailure(
              .sourceUnavailable, "Apple model does not support the active language or locale.")
          case .rateLimited:
            return ModelGenerationFailure(
              .sourceUnavailable, "Apple model is temporarily unavailable.")
          case .timeout:
            return ModelGenerationFailure(.deadlineExceeded, "Apple model request timed out.")
          @unknown default:
            return ModelGenerationFailure(
              .transportFailure, "Apple on-device model generation failed.")
          }
        }
        if error is SystemLanguageModel.Error {
          return ModelGenerationFailure(.sourceUnavailable, "Apple model assets are unavailable.")
        }
        if error is LanguageModelSession.Error {
          return ModelGenerationFailure(
            .invalidRequest, "Apple session rejected a concurrent request or transcript mutation.")
        }
      }
    #endif
    #if canImport(FoundationModels)
      if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *),
        let failure = mapGenerationError(error)
      {
        return failure
      }
    #endif
    return ModelGenerationFailure(.transportFailure, "Apple on-device model generation failed.")
  }

  #if canImport(FoundationModels)
    static func systemDescriptor(providerID: String) -> ModelDescriptor {
      ModelDescriptor(id: systemModelID, providerID: providerID,
                      displayName: "Apple Intelligence", capabilities: liveCapabilities)
    }

    static var liveCapabilities: ModelCapabilities {
      #if canImport(FoundationModels, _version: 2)
        if #available(iOS 27.0, macOS 27.0, visionOS 27.0, *) {
          return [.textInput, .textOutput, .streaming, .toolCalls]
        }
      #endif
      return [.textInput, .textOutput, .streaming]
    }

    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    private static func checkContext(model: SystemLanguageModel, history: Transcript, prompt: String) async throws {
      #if compiler(>=6.3)
        if #available(iOS 26.4, macOS 26.4, visionOS 26.4, *) {
          var input = Array(history)
          input.append(.prompt(Transcript.Prompt(segments: [.text(.init(content: prompt))])))
          let count = try await model.tokenCount(for: input)
          guard count < model.contextSize else {
            throw ModelGenerationFailure(.limitExceeded, "Apple model context window was exceeded.")
          }
        }
      #endif
    }

    @available(iOS 26, macOS 26, visionOS 26, *)
    @MainActor
    static func reportedUsage(_ session: LanguageModelSession) -> ModelUsage? {
      #if canImport(FoundationModels, _version: 2)
        if #available(iOS 27, macOS 27, visionOS 27, *) {
          // The provider creates a fresh SDK session for one invocation only.
          let usage = session.usage
          return ModelUsage(inputTokens: usage.input.totalTokenCount, outputTokens: usage.output.totalTokenCount,
                            totalTokens: usage.totalTokenCount)
        }
      #endif
      return nil
    }

    @available(iOS 26, macOS 26, visionOS 26, *)
    private static func liveSnapshots(
      model: SystemLanguageModel, conversation: (transcript: Transcript, prompt: String)
    ) -> FoundationSnapshotInvocation {
      let pair = AsyncThrowingStream<String, any Error>.makeStream()
      let continuation = pair.continuation
      let task = Task { @MainActor () -> FoundationSnapshotInvocation.Completion in
        do {
          try Task.checkCancellation()
          // Byte bounds are enforced exactly by the common accumulator. A byte
          // count is not a token count; never invent a byte-to-token conversion.
          let options = GenerationOptions(samplingMode: .greedy)
          let session = LanguageModelSession(
            model: model,
            tools: [],
            transcript: conversation.transcript)
          do {
            let stream = session.streamResponse(to: conversation.prompt, options: options)
            for try await snapshot in stream {
              // A cancelled iterator can leave the native producer responding.
              // Stop delivery, drain it, then join isResponding before completion.
              guard !Task.isCancelled else { continue }
              if case .terminated = continuation.yield(snapshot.content) {
                withUnsafeCurrentTask { $0?.cancel() }
              }
            }
            try Task.checkCancellation()
          } catch {
            await settle(session)
            throw error
          }
          await settle(session)
          try Task.checkCancellation()
          let usage = reportedUsage(session)
          continuation.finish()
          return .init(usage: usage)
        } catch {
          continuation.finish(throwing: error)
          return .init()
        }
      }
      continuation.onTermination = { @Sendable termination in
        if case .cancelled = termination { task.cancel() }
      }
      return FoundationSnapshotInvocation(snapshots: pair.stream, producer: task)
    }

    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    @MainActor
    static func settle(_ session: LanguageModelSession) async {
      // Independent cleanup must not inherit cancellation from the response task.
      let settlement = Task { @MainActor in
        while session.isResponding {
          try await Task.sleep(for: .milliseconds(10))
        }
      }
      _ = await settlement.result
    }

    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    static func conversation(
      for request: ModelRequest
    ) throws -> (transcript: Transcript, prompt: String) {
      let text = try ModelTextRequest(
        request,
        descriptor: ModelDescriptor(
          id: request.modelID ?? Self.systemModelID, providerID: Self.defaultProviderID,
          capabilities: [.textInput, .textOutput, .streaming]))

      return try conversation(from: text)
    }

    @available(iOS 26, macOS 26, visionOS 26, *)
    private static func conversation(from text: ModelTextRequest) throws -> (transcript: Transcript, prompt: String) {
      var entries: [Transcript.Entry] = []
      let instructions = text.instructions
      if !instructions.isEmpty {
        entries.append(
          .instructions(
            Transcript.Instructions(
              segments: [.text(Transcript.TextSegment(content: instructions))],
              toolDefinitions: []
            )
          )
        )
      }

      for message in text.history {
        let segment = Transcript.Segment.text(
          Transcript.TextSegment(id: "\(message.id)-text", content: message.content)
        )
        switch message.role {
        case .user:
          entries.append(
            .prompt(
              Transcript.Prompt(
                id: message.id,
                segments: [segment]
              )
            )
          )
        case .assistant:
          entries.append(
            .response(
              Transcript.Response(
                id: message.id,
                assetIDs: [],
                segments: [segment]
              )
            )
          )
        case .system:
          throw ModelGenerationFailure(
            .invalidRequest, "A system instruction crossed the validated history boundary.")
        case .tool:
          throw ModelGenerationFailure(
            .policyViolation,
            "Apple Foundation Models does not accept tool-result messages in this adapter."
          )
        }
      }

      return (Transcript(entries: entries), text.prompt)
    }

    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    static func availability(
      of model: SystemLanguageModel
    ) -> FoundationModelsAvailability {
      switch model.availability {
      case .available: .available
      case .unavailable(.deviceNotEligible): .deviceNotEligible
      case .unavailable(.appleIntelligenceNotEnabled): .appleIntelligenceNotEnabled
      case .unavailable(.modelNotReady): .modelNotReady
      @unknown default: .modelNotReady
      }
    }

    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    private static func mapGenerationError(_ error: any Error) -> ModelGenerationFailure? {
      #if canImport(FoundationModels, _version: 2)
        guard #unavailable(iOS 27.0, macOS 27.0, visionOS 27.0) else { return nil }
      #endif
      guard let failure = error as? LanguageModelSession.GenerationError else { return nil }
      return switch failure {
      case .exceededContextWindowSize:
        ModelGenerationFailure(.limitExceeded, "Apple model context window was exceeded.")
      case .assetsUnavailable:
        ModelGenerationFailure(.sourceUnavailable, "Apple model assets are unavailable.")
      case .guardrailViolation, .refusal:
        ModelGenerationFailure(.policyViolation, "Apple model policy rejected the request.")
      case .unsupportedGuide:
        ModelGenerationFailure(.invalidRequest, "Apple model does not support the requested guide.")
      case .unsupportedLanguageOrLocale:
        ModelGenerationFailure(
          .sourceUnavailable, "Apple model does not support the active language or locale.")
      case .decodingFailure:
        ModelGenerationFailure(.malformedEvent, "Apple model response decoding failed.")
      case .rateLimited, .concurrentRequests:
        ModelGenerationFailure(.sourceUnavailable, "Apple model is temporarily unavailable.")
      @unknown default:
        ModelGenerationFailure(.transportFailure, "Apple on-device model generation failed.")
      }
    }
  #endif
}
