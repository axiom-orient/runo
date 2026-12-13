import Foundation
import LanguageModelCore
import RunoLinoTransport

public struct LinoModelClient: ModelClientWithOwnedInvocation {
  public let providerID: String
  public let modelDescriptor: ModelDescriptor?
  private let wireModel: String
  private let catalogFingerprint: String
  private let supportsTokenLimit: Bool
  private let configuration: LinoProviderConfiguration
  private let client: AIInferenceClient
  private let authorize: @Sendable () async throws -> Void

  init(descriptor: ModelDescriptor, wireModel: String, configuration: LinoProviderConfiguration,
       client: AIInferenceClient, catalogFingerprint: String, supportsTokenLimit: Bool,
       authorize: @escaping @Sendable () async throws -> Void) {
    providerID = descriptor.providerID; modelDescriptor = descriptor; self.wireModel = wireModel
    self.configuration = configuration; self.client = client; self.catalogFingerprint = catalogFingerprint
    self.supportsTokenLimit = supportsTokenLimit; self.authorize = authorize
  }

  public func generate(request: ModelRequest) async throws -> ModelTurn {
    try Task.checkCancellation()
    let operation = invocation(request: request, onStarted: {})
    return try await withTaskCancellationHandler {
      do {
        let turn = try await ModelStreamContract.completedTurn(
          from: operation.events, request: request)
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
  public func invocation(request: ModelRequest, onStarted: @escaping @Sendable () -> Void) -> ModelClientInvocation {
    let (events, continuation) = AsyncThrowingStream<ModelEvent, any Error>.makeStream()
    // Request failure belongs to events; this nonthrowing Task still joins actual I/O and timeout children.
    let producer = Task {
      do {
        let input = try makeRequest(request)
        try await authorize()
        try Task.checkCancellation()
        onStarted()
        if case .terminated = continuation.yield(.started(descriptor: modelDescriptor)) {
          throw CancellationError()
        }
        let reply = try await client.complete(input, endpoint: configuration.endpoint)
        try await authorize()
        try Task.checkCancellation()
        let calls = try reply.toolCalls.map { call in
          ToolCall(id: call.id, name: call.function.name,
            arguments: try JSONDecoder().decode(JSONValue.self, from: Data(call.function.arguments.utf8)))
        }
        guard calls.allSatisfy({ call in request.tools.contains { $0.name == call.name } }) else {
          throw ModelGenerationFailure(.malformedEvent, "Server requested an unregistered tool.")
        }
        let turn = ModelTurn(content: reply.text, toolCalls: calls,
          metadata: ["routeID": .string(configuration.routeID),
            "routingRevision": .integer(Int64(configuration.revision)),
            "routingFingerprint": .string(configuration.fingerprint),
            "origin": .string(configuration.recipient), "requestedModel": .string(wireModel),
            "actualModel": .string(reply.model), "catalogFingerprint": .string(catalogFingerprint),
            "wireContract": .string("lino.stateless/1"),
            "wireUpstreamRevision": .string("c42848cf50b1ab84ec386bc0338117492d652d9b")],
          usage: ModelUsage(inputTokens: reply.inputTokens, outputTokens: reply.outputTokens, totalTokens: reply.totalTokens),
          responseID: reply.responseID, stopReason: calls.isEmpty ? .stop : .toolUse)
        continuation.yield(.completed(turn)); continuation.finish()
      } catch {
        continuation.finish(throwing: LinoProviderFailure.wrapping(error, configuration: configuration, modelID: modelDescriptor?.id))
      }
    }
    continuation.onTermination = { if case .cancelled = $0 { producer.cancel() } }
    return ModelClientInvocation(events: events, cancel: { producer.cancel() }, waitForCompletion: { await producer.value })
  }

  private func makeRequest(_ request: ModelRequest) throws -> AIInferenceRequest {
    try request.validateGenerationContract()
    guard let descriptor = modelDescriptor,
      request.modelID.map({ $0.utf8.elementsEqual(descriptor.id.utf8) }) ?? true,
      descriptor.capabilities.isSuperset(of: request.effectiveRequiredCapabilities),
      request.messages.allSatisfy({ $0.contentParts.allSatisfy { $0.modality == .text } }) else {
      throw ModelGenerationFailure(.invalidRequest, "This server model does not support the request.")
    }
    let messages = try request.messages.map { message in
      AIInferenceMessage(role: AIInferenceMessage.Role(rawValue: message.role.rawValue)!,
        content: try message.modelVisibleContent(),
        toolCalls: message.toolCalls.isEmpty ? nil : try message.toolCalls.map {
          AIFunctionCall(id: $0.id, name: $0.name, arguments: try $0.arguments.canonicalString())
        }, toolCallID: message.toolCallID, name: message.toolName)
    }
    let tools = try request.tools.map {
      AIInferenceTool(name: $0.name, description: $0.description,
        parameters: try JSONDecoder().decode(AIJSON.self, from: JSONEncoder().encode($0.inputSchema)))
    }
    let schema: AIJSON?
    if case .jsonObject(let value) = request.outputFormat {
      schema = try JSONDecoder().decode(AIJSON.self, from: JSONEncoder().encode(value))
    } else { schema = nil }
    let tokens: Int?
    if let value = request.metadata["lino.maxOutputTokens"] {
      guard supportsTokenLimit, case .integer(let count) = value, count > 0, count <= 262_144 else {
        throw ModelGenerationFailure(.invalidRequest, "Invalid or unsupported caller token limit.")
      }
      tokens = Int(count)
    } else { tokens = nil }
    return AIInferenceRequest(model: wireModel, messages: messages, tools: tools, outputSchema: schema,
      maxOutputTokens: tokens, maxOutputBytes: request.maxOutputBytes, deadline: request.deadline)
  }
}
