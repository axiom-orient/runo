@_spi(Service) import ChatGPTAccount
import LanguageModelCore
import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// ChatGPT-account subscription adapter for Responses streams.
///
/// It never reads an API key, environment variable, or alternate provider. Authentication and
/// credential refresh are owned by `ChatGPTAccountSession`; model discovery by `ChatGPTTextSession`; failure never selects a fallback.
public struct ChatGPTModelClient: ModelClientWithOwnedInvocation, Sendable {
  public static let minimumResponseBytes = 64 * 1_024
  public static let defaultMaximumResponseBytes = 8 * 1_024 * 1_024
  public static let supportedMaximumResponseBytes = 16 * 1_024 * 1_024
  public static let maximumResponseIDUTF8Bytes = 4_096

  public let providerID: String
  public let modelDescriptor: ModelDescriptor?
  private let text: ChatGPTTextSession
  private let model: ChatGPTModelSelection
  private let transport: any ChatGPTTransport
  private let maxResponseBytes: Int
  private let retryAfterUnauthorized: Bool

  // Value copies are still the same client. Only one account epoch can win first use.
  private actor Binding {
    private var identity: ChatGPTRequestAuthorization.Identity?

    func bind(_ candidate: ChatGPTRequestAuthorization.Identity) throws {
      if let identity {
        guard identity == candidate else { throw ChatGPTFailure(.signInRequired) }
      } else {
        identity = candidate
      }
    }
  }

  private let binding = Binding()

  @_spi(Service) public func bind(to identity: ChatGPTRequestAuthorization.Identity) async throws {
    try await text.account.validateIdentity(identity)
    try await binding.bind(identity)
  }

  public init(
    account: ChatGPTAccountSession,
    model: ChatGPTModelSelection = .recommended,
    transport: any ChatGPTTransport = URLSessionChatGPTTransport(),
    maxResponseBytes: Int = Self.defaultMaximumResponseBytes,
    providerID: String = "chatgpt.subscription",
    modelDescriptor: ModelDescriptor? = nil
  ) throws {
    try self.init(
      text: ChatGPTTextSession(account: account), model: model, transport: transport,
      maxResponseBytes: maxResponseBytes, providerID: providerID,
      modelDescriptor: modelDescriptor)
  }

  public init(
    text: ChatGPTTextSession,
    model: ChatGPTModelSelection = .recommended,
    transport: any ChatGPTTransport = URLSessionChatGPTTransport(),
    maxResponseBytes: Int = Self.defaultMaximumResponseBytes,
    providerID: String = "chatgpt.subscription",
    modelDescriptor: ModelDescriptor? = nil,
    retryAfterUnauthorized: Bool = true
  ) throws {
    guard (Self.minimumResponseBytes...Self.supportedMaximumResponseBytes).contains(maxResponseBytes) else {
      throw ModelGenerationFailure(
        .limitExceeded, "Provider response limit is outside the supported bounds.")
    }
    if case .exact(let identifier) = model { try chatGPTValidateModel(identifier) }
    self.text = text
    self.retryAfterUnauthorized = retryAfterUnauthorized && !text.account.usesDirectSubscription
    self.model = model
    self.transport = transport
    self.maxResponseBytes = maxResponseBytes
    self.providerID = providerID
    self.modelDescriptor = modelDescriptor
  }

  @_spi(Service) public static func visibleModels(_ data: Data) throws -> [ChatGPTModelInfo] {
    guard let models = try ChatGPTTextPayload.object(data)["models"] as? [[String: Any]] else {
      throw ChatGPTFailure(.malformedResponse)
    }
    return models.filter { $0["visibility"] as? String == "list" }.compactMap(ChatGPTModelInfo.init)
  }

  public func generate(request: ModelRequest) async throws -> ModelTurn {
    try Task.checkCancellation()
    let operation = invocation(request: request, onStarted: {})
    return try await withTaskCancellationHandler {
      do {
        let turn = try await ModelStreamContract.completedTurn(from: operation.events, request: request)
        try await operation.waitForCompletion()
        try Task.checkCancellation()
        return turn
      } catch {
        try await operation.cancelAndDrain()
        throw error
      }
    } onCancel: {
      operation.cancel()
    }
  }

  public func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
    invocation(request: request, onStarted: {}).events
  }

  public func invocation(
    request: ModelRequest,
    onStarted: @escaping @Sendable () -> Void
  ) -> ModelClientInvocation {
    let (events, continuation) = AsyncThrowingStream<ModelEvent, any Error>.makeStream()
    let cancelled = Task.isCancelled
    let producer = Task {
      do {
        if cancelled { throw CancellationError() }
        try Self.validate(request)
        if case .exact(let id) = model { try validateSelection(id, for: request) }
        try Task.checkCancellation()
        // Independent of the buffered event: cancelled consumers cannot erase the
        // provider-effect boundary after credential/catalog/network work begins.
        onStarted()
        if case .terminated = continuation.yield(.started(descriptor: modelDescriptor)) {
          throw CancellationError()
        }
        let account = text.account
        var authorization = try await account.requestAuthorization()
        let identity = authorization.identity
        try await binding.bind(identity)
        let modelID = try await text.modelID(for: model)
        if case .recommended = model { try validateSelection(modelID, for: request) }
        try Task.checkCancellation()
        let direct = account.usesDirectSubscription
        let profile = await account.protocolProfile()
        let body: Data
        if direct {
          guard request.tools.isEmpty, request.outputFormat == .text,
            request.messages.allSatisfy({ $0.role == .system || $0.role == .user })
          else { throw ChatGPTFailure(.invalidConfiguration) }
          body = try JSONSerialization.data(withJSONObject: [
            "model": modelID, "input": try ChatGPTToolWireCodec.inputItems(for: request.messages),
            "stream": true, "store": false,
          ] as [String: Any])
        } else { body = try Self.body(model: modelID, request: request) }
        for attempt in 0..<(retryAfterUnauthorized ? ChatGPTSubscriptionRetryPolicy.authenticationAttemptCount : 1) {
          var urlRequest = URLRequest(url: account.responsesURL)
          urlRequest.httpMethod = "POST"
          urlRequest.httpBody = body
          try Task.checkCancellation()
          try await account.validateIdentity(identity)
          try authorization.apply(to: &urlRequest)
          if !direct {
            urlRequest.setValue(profile.clientVersion, forHTTPHeaderField: "Version")
            urlRequest.setValue(chatGPTUserAgent(profile: profile), forHTTPHeaderField: "User-Agent")
            urlRequest.setValue(profile.originator, forHTTPHeaderField: "Originator")
          }
          do {
            try await consume(urlRequest, request: request, modelID: modelID, continuation: continuation) {
              try await account.validateIdentity(identity)
            }
            continuation.finish()
            return
          } catch ChatGPTWireError.httpStatus(401)
            where retryAfterUnauthorized && ChatGPTSubscriptionRetryPolicy.permitsAuthenticationRefresh(after: attempt) {
            try Task.checkCancellation()
            try await account.validateIdentity(identity)
            authorization = try await account.requestAuthorization(forceRefresh: true)
            try await binding.bind(authorization.identity)
          }
        }
        throw ChatGPTFailure(.signInRequired)
      } catch let error as ChatGPTTransportDrainFailure {
        // Auth/catalog work is owned by Account; its failed receipt is still a
        // producer drain failure, not an ordinary failed generation event.
        let failure = ModelExecutorDrainFailure(
          "ChatGPT account transport did not prove local completion.", retaining: error)
        continuation.finish(throwing: failure)
        throw failure
      } catch let failure as ModelExecutorDrainFailure {
        continuation.finish(throwing: failure)
        throw failure
      } catch {
        continuation.finish(throwing: Self.failure(error))
      }
    }
    continuation.onTermination = { termination in
      if case .cancelled = termination { producer.cancel() }
    }
    return ModelClientInvocation(
      events: events, cancel: { producer.cancel() },
      waitForCompletion: { try await producer.value })
  }

  private func consume(_ wire: URLRequest, request: ModelRequest, modelID: String,
    continuation: AsyncThrowingStream<ModelEvent, any Error>.Continuation,
    validate: @Sendable () async throws -> Void) async throws {
    var urlRequest = wire
    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    urlRequest.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    try Task.checkCancellation()
    let operation = chatGPTSSE(
      transport: transport, request: urlRequest,
      maxResponseBytes: maxResponseBytes, maxFrameBytes: request.limits.maxFrameBytes)
    try await withTaskCancellationHandler {
      var decoder = Decoder(request: request, modelID: modelID)
      do {
        for try await event in operation.events {
          try Task.checkCancellation()
          for output in try decoder.consume(event) {
            if case .terminated = continuation.yield(output) { throw CancellationError() }
          }
        }
      } catch {
        operation.cancel()
        try await operation.waitForCompletion()
        throw error
      }
      try await operation.waitForCompletion()
      try Task.checkCancellation()
      let turn = try decoder.finish()
      try await validate()
      try Task.checkCancellation()
      if case .terminated = continuation.yield(.completed(turn)) {
        throw CancellationError()
      }
    } onCancel: {
      operation.cancel()
    }
  }

  private func validateSelection(_ id: String, for request: ModelRequest) throws {
    for declared in [request.modelID, modelDescriptor?.id].compactMap({ $0 }) {
      guard declared.utf8.elementsEqual(id.utf8) else {
        throw ModelGenerationFailure(
          .invalidRequest, "The requested model and subscription selection differ.")
      }
    }
  }

  static func body(model: String, request: ModelRequest) throws -> Data {
    var input = try ChatGPTToolWireCodec.inputItems(for: request.messages)
    var instructions: String?
    if input.count > 1, input.first?["role"] as? String == "system",
      let text = input.first?["content"] as? String {
      instructions = text
      input.removeFirst()
    }
    var object: [String: Any] = [
      "model": model,
      "input": input,
      "stream": true,
      "store": false,
      "parallel_tool_calls": false,
      "include": ["reasoning.encrypted_content"],
      "reasoning": ["effort": "low"],
    ]
    if let instructions { object["instructions"] = instructions }
    if !request.tools.isEmpty {
      object["tools"] = try ChatGPTToolWireCodec.tools(request.tools)
      object["tool_choice"] = "auto"
    }
    if let schema = try chatGPTOutputFields(request.outputFormat) {
      object["text"] = [
        "format": [
          "type": "json_schema",
          "name": "runo_output",
          "strict": true,
          "schema": schema,
        ]
      ]
    }
    return try chatGPTJSON(object)
  }

  private static func failure(_ error: any Error) -> ModelGenerationFailure {
    if let failure = error as? ChatGPTFailure {
      switch failure.code {
      case .signInRequired, .authorizationExpired, .tokenRefreshFailed:
        return ModelGenerationFailure(.authenticationRequired, "Sign in with ChatGPT is required.")
      case .rateLimited:
        return ModelGenerationFailure(
          .sourceUnavailable, "The ChatGPT subscription usage limit was reached.")
      case .invalidConfiguration, .modelUnavailable:
        return ModelGenerationFailure(.invalidRequest, failure.message)
      case .signInCancelled:
        return ModelGenerationFailure(.cancelled, "ChatGPT sign-in was cancelled.")
      case .authorizationFailed, .credentialStorageFailed, .tokenRefreshUnavailable,
        .transportFailure,
        .malformedResponse, .serviceRejected:
        return ModelGenerationFailure(.sourceUnavailable, "ChatGPT subscription transport failed.")
      }
    }
    if case ChatGPTWireError.httpStatus(let status) = error {
      if status == 429 {
        return ModelGenerationFailure(
          .sourceUnavailable, "The ChatGPT subscription usage limit was reached.")
      }
      if status == 401 || status == 403 {
        return ModelGenerationFailure(.authenticationRequired, "Sign in with ChatGPT is required.")
      }
    }
    return chatGPTFailure(error)
  }

  private struct Decoder: Sendable {
    let request: ModelRequest
    let modelID: String
    var responseID: String?
    var outputBytes = 0
    var emittedBytes = Data()
    var terminal: ModelTurn?
    var sawDone = false
    var refused = false
    var hasIncompleteItem = false
    var activeMessageID: String?
    var activeMessageStart = 0
    var addedMessageIDs: Set<String> = []
    var completedMessages: Set<String> = []
    var completedCalls: Set<String> = []
    var items: [Output] = []

    enum Output: Equatable, Sendable {
      case message(id: String, text: Data, refused: Bool)
      case function(id: String?, call: ToolCall)
      case incompleteFunction(id: String?)
    }

    mutating func consume(_ event: ChatGPTSSEEvent) throws -> [ModelEvent] {
      if event.data == "[DONE]", !sawDone {
        guard terminal != nil else { throw ChatGPTWireError.terminalMissing }
        sawDone = true
        return []
      }
      guard terminal == nil else { throw ChatGPTWireError.duplicateTerminal }
      guard !event.data.isEmpty else { return [] }
      let root = try chatGPTJSONObject(Data(event.data.utf8))
      guard let type = chatGPTString(root, "type") else {
        throw ChatGPTWireError.malformedSSE
      }
      if let id = root["response_id"] { try observeResponseID(id) }
      if let response = chatGPTObject(root, "response") {
        if let id = response["id"] { try observeResponseID(id) }
        if let model = response["model"] {
          guard let model = model as? String, model.utf8.elementsEqual(modelID.utf8) else {
            throw ChatGPTWireError.invalidResponse
          }
        }
      }
      switch type {
      case "response.output_text.delta":
        guard let delta = chatGPTString(root, "delta") else {
          throw ChatGPTWireError.malformedSSE
        }
        try beginImplicitMessageIfNeeded(itemID: chatGPTString(root, "item_id"))
        return try textDelta(delta)
      case "response.refusal.delta", "response.refusal.done":
        refused = true
        return []
      case "response.completed":
        let response = try responseObject(root, status: "completed")
        guard response["incomplete_details"] == nil || response["incomplete_details"] is NSNull
        else {
          throw ChatGPTWireError.invalidResponse
        }
        let (terminalEvents, terminalRefusal) = try reconcileTerminalOutput(response)
        guard !hasIncompleteItem else { throw ChatGPTWireError.invalidResponse }
        let usage = try parseUsage(chatGPTObject(response, "usage"))
        let reason: ModelStopReason =
          refused || terminalRefusal
          ? .contentFilter
          : (completedCalls.isEmpty ? .stop : .toolUse)
        return terminalEvents + completionEvents(reason: reason, usage: usage)
      case "response.incomplete":
        let response = try responseObject(root, status: "incomplete")
        let (terminalEvents, terminalRefusal) = try reconcileTerminalOutput(response)
        let reason = chatGPTObject(response, "incomplete_details").flatMap {
          chatGPTString($0, "reason")
        }
        let stop: ModelStopReason
        switch reason {
        case "max_output_tokens", "max_tokens": stop = .maxTokens
        case "content_filter": stop = .contentFilter
        case nil: stop = .other
        default: stop = .other
        }
        return terminalEvents
          + completionEvents(
            reason: refused || terminalRefusal ? .contentFilter : stop,
            usage: try parseUsage(chatGPTObject(response, "usage")))
      case "response.failed", "error":
        throw ChatGPTWireError.serviceFailure
      case "response.cancelled":
        throw CancellationError()
      case "response.output_item.added", "response.output_item.done":
        guard let item = chatGPTObject(root, "item") else {
          throw ChatGPTWireError.malformedSSE
        }
        let (events, itemRefused) = try processOutputItem(
          item, phase: type == "response.output_item.done" ? .done : .added)
        if itemRefused { refused = true }
        return events
      case "response.function_call_arguments.delta", "response.function_call_arguments.done":
        // Canonical function calls are admitted only from authoritative output_item.done/terminal items.
        return []
      case "response.custom_tool_call_input.delta", "response.custom_tool_call_input.done":
        throw ChatGPTWireError.policyViolation
      case "response.queued", "response.created", "response.in_progress",
        "response.metadata", "codex.response.metadata", "responsesapi.websocket_timing",
        "response.output_text.done", "response.output_text.annotation.added",
        "response.content_part.added", "response.content_part.done",
        "response.reasoning_text.delta", "response.reasoning_text.done",
        "response.reasoning_summary_text.delta", "response.reasoning_summary_text.done",
        "response.reasoning_summary_part.added", "response.reasoning_summary_part.done":
        // Reasoning and lifecycle observations never become model output.
        return []
      default:
        throw ChatGPTWireError.unsupportedEvent
      }
    }

    func finish() throws -> ModelTurn {
      guard let terminal else { throw ChatGPTWireError.terminalMissing }
      if terminal.stopReason == .stop, !terminal.content.contains(where: { !$0.isWhitespace }) {
        throw ChatGPTWireError.invalidResponse
      }
      return terminal
    }

    private mutating func observeResponseID(_ raw: Any) throws {
      guard let id = raw as? String, !id.isEmpty,
        id.utf8.count <= ChatGPTModelClient.maximumResponseIDUTF8Bytes,
        responseID?.utf8.elementsEqual(id.utf8) ?? true
      else { throw ChatGPTWireError.malformedSSE }
      responseID = id
    }

    private func responseObject(_ root: [String: Any], status: String) throws -> [String: Any] {
      guard let response = chatGPTObject(root, "response"), response["id"] != nil,
        response["status"] == nil || chatGPTString(response, "status") == status,
        response["error"] == nil || response["error"] is NSNull,
        root["error"] == nil || root["error"] is NSNull
      else { throw ChatGPTWireError.malformedSSE }
      return response
    }

    private mutating func reconcileTerminalOutput(_ response: [String: Any]) throws -> (
      [ModelEvent], Bool
    ) {
      guard let rawOutput = response["output"] else { return ([], false) }
      guard let output = rawOutput as? [Any] else { throw ChatGPTWireError.malformedSSE }
      var events: [ModelEvent] = []
      var refusal = false
      var index = 0
      for rawItem in output {
        guard let item = rawItem as? [String: Any] else { throw ChatGPTWireError.malformedSSE }
        if chatGPTString(item, "type") == "reasoning" { continue }
        let (itemEvents, itemRefused) = try processOutputItem(item, phase: .terminal(index))
        index += 1
        events.append(contentsOf: itemEvents)
        if itemRefused { refusal = true }
      }
      // Sparse completions can omit output or send []. A populated array must
      // account for every previously completed message/call in the same order.
      guard output.isEmpty || (index == items.count && activeMessageID == nil) else {
        throw ChatGPTWireError.invalidResponse
      }
      return (events, refusal)
    }

    private enum ItemPhase: Equatable {
      case added, done
      case terminal(Int)
    }

    private func isReplay(_ output: Output, phase: ItemPhase) throws -> Bool {
      guard case .terminal(let index) = phase, index < items.count else { return false }
      guard items[index] == output else { throw ChatGPTWireError.invalidResponse }
      return true
    }

    private mutating func processOutputItem(
      _ item: [String: Any], phase: ItemPhase
    ) throws -> ([ModelEvent], Bool) {
      guard let itemType = chatGPTString(item, "type"),
        item["error"] == nil || item["error"] is NSNull
      else {
        throw ChatGPTWireError.malformedSSE
      }
      if itemType == "reasoning" { return ([], false) }
      if phase != .added, item["status"] != nil {
        switch chatGPTString(item, "status") {
        case "completed": break
        case "incomplete":
          hasIncompleteItem = true
          // Truncated arguments are not a function proposal.
          if itemType == "function_call" {
            let output = Output.incompleteFunction(id: chatGPTString(item, "id"))
            if try !isReplay(output, phase: phase) { items.append(output) }
            return ([], false)
          }
        default: throw ChatGPTWireError.invalidResponse
        }
      }
      if itemType == "function_call" {
        if phase == .added { return ([], false) }
        let call = try ChatGPTToolWireCodec.canonicalCall(
          ChatGPTToolWireCodec.functionCall(from: item), tools: request.tools)
        let output = Output.function(id: chatGPTString(item, "id"), call: call)
        if try isReplay(output, phase: phase) { return ([], false) }
        guard completedCalls.insert(call.id).inserted else {
          throw ChatGPTWireError.duplicateResponse
        }
        items.append(output)
        return ([], false)
      }
      guard itemType == "message" else { throw ChatGPTWireError.policyViolation }
      if item["role"] != nil, chatGPTString(item, "role") != "assistant" {
        throw ChatGPTWireError.policyViolation
      }
      guard let itemID = chatGPTString(item, "id"), !itemID.isEmpty else {
        throw ChatGPTWireError.malformedSSE
      }
      if phase == .added {
        guard activeMessageID == nil, !completedMessages.contains(itemID),
          addedMessageIDs.insert(itemID).inserted
        else { throw ChatGPTWireError.duplicateResponse }
      }
      guard let rawContent = item["content"], let content = rawContent as? [Any] else {
        throw ChatGPTWireError.malformedSSE
      }
      var refusal = false
      var finalText = Data()
      for rawPart in content {
        guard let part = rawPart as? [String: Any], let partType = chatGPTString(part, "type")
        else {
          throw ChatGPTWireError.malformedSSE
        }
        switch partType {
        case "output_text":
          guard let text = part["text"] as? String else { throw ChatGPTWireError.malformedSSE }
          finalText.append(contentsOf: text.utf8)
        case "refusal":
          guard part["refusal"] is String else { throw ChatGPTWireError.malformedSSE }
          refusal = true
        default:
          throw ChatGPTWireError.policyViolation
        }
      }
      let output = Output.message(id: itemID, text: finalText, refused: refusal)
      if try isReplay(output, phase: phase) { return ([], refusal) }
      guard !completedMessages.contains(itemID) else { throw ChatGPTWireError.duplicateResponse }
      if activeMessageID == nil {
        activeMessageID = itemID
        activeMessageStart = emittedBytes.count
      }
      guard activeMessageID == itemID else { throw ChatGPTWireError.invalidResponse }
      let current = Data(emittedBytes.dropFirst(activeMessageStart))
      let authoritative = phase != .added
      let compatible =
        finalText.starts(with: current)
        || (!authoritative && current.starts(with: finalText))
      guard compatible else {
        throw ChatGPTWireError.malformedSSE
      }
      var events: [ModelEvent] = []
      if finalText.count > current.count {
        let suffix = String(decoding: finalText.dropFirst(current.count), as: UTF8.self)
        events = try textDelta(suffix)
      }
      if authoritative {
        completedMessages.insert(itemID)
        items.append(output)
        activeMessageID = nil
        activeMessageStart = emittedBytes.count
      }
      return (events, refusal)
    }

    private mutating func beginImplicitMessageIfNeeded(itemID: String?) throws {
      let identifier = itemID ?? activeMessageID ?? "__implicit_message__"
      if activeMessageID == nil {
        guard !completedMessages.contains(identifier) else {
          throw ChatGPTWireError.duplicateResponse
        }
        activeMessageID = identifier
        activeMessageStart = emittedBytes.count
      }
      guard activeMessageID == identifier else { throw ChatGPTWireError.invalidResponse }
    }

    private mutating func textDelta(_ text: String) throws -> [ModelEvent] {
      let bytes = text.utf8.count
      let (next, overflow) = outputBytes.addingReportingOverflow(bytes)
      guard !overflow, next <= request.maxOutputBytes else {
        throw ModelGenerationFailure(.limitExceeded, "Provider text output exceeds the byte limit.")
      }
      outputBytes = next
      emittedBytes.append(contentsOf: text.utf8)
      var result: [ModelEvent] = []
      for delta in try request.limits.boundedDeltas(for: text) {
        result.append(.textDelta(delta))
      }
      return result
    }

    private func parseUsage(_ object: [String: Any]?) throws -> ModelUsage? {
      guard let object else { return nil }
      guard let input = chatGPTInteger(object, "input_tokens"),
        let output = chatGPTInteger(object, "output_tokens")
      else { throw ChatGPTWireError.malformedSSE }
      if let total = chatGPTInteger(object, "total_tokens") {
        let (sum, overflow) = input.addingReportingOverflow(output)
        guard !overflow, total == sum else { throw ChatGPTWireError.malformedSSE }
      }
      let (total, overflow) = input.addingReportingOverflow(output)
      guard !overflow else { throw ChatGPTWireError.malformedSSE }
      return ModelUsage(
        inputTokens: Int(input), outputTokens: Int(output), totalTokens: Int(total))
    }

    private mutating func completionEvents(reason: ModelStopReason, usage: ModelUsage?)
      -> [ModelEvent]
    {
      let toolCalls = items.compactMap { item -> ToolCall? in
        guard reason == .toolUse, case .function(_, let call) = item else { return nil }
        return call
      }
      terminal = ModelTurn(
        content: String(decoding: emittedBytes, as: UTF8.self),
        toolCalls: toolCalls,
        usage: usage,
        stopReason: reason)
      return usage.map { [.usage($0)] } ?? []
    }
  }
  private static func validate(_ request: ModelRequest) throws {
    try request.validateGenerationContract()
    try ChatGPTToolWireCodec.validateImages(in: request.messages)
    guard request.effectiveRequiredCapabilities.isSubset(
      of: [.textInput, .imageInput, .textOutput, .streaming, .structuredOutput, .toolCalls]
    ) else {
      throw ModelGenerationFailure(.invalidRequest, "ChatGPT subscription request uses unsupported capabilities.")
    }
    for message in request.messages {
      switch message.role {
      case .system, .user, .assistant: break
      case .tool:
        guard let callID = message.toolCallID, !callID.isEmpty else {
          throw ModelGenerationFailure(
            .invalidRequest, "ChatGPT subscription tool messages require a tool call identifier.")
        }
      }
      guard message.contentParts.allSatisfy({ part in
        switch part {
        case .text: true
        case .image: message.role == .user
        default: false
        }
      }) else {
        throw ModelGenerationFailure(.invalidRequest, "Unsupported ChatGPT message media or role.")
      }
    }
  }
}
