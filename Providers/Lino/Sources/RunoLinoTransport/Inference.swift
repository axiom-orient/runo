import Foundation

/// Provider-neutral JSON carried by the stateless inference boundary.
public enum AIJSON: Codable, Sendable, Equatable {
  case object([String: AIJSON]), array([AIJSON]), string(String), integer(Int64), number(Double), bool(Bool), null

  public init(from decoder: any Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() { self = .null }
    else if let x = try? c.decode(Bool.self) { self = .bool(x) }
    else if let x = try? c.decode(Int64.self) { self = .integer(x) }
    else if let x = try? c.decode(Double.self), x.isFinite { self = .number(x) }
    else if let x = try? c.decode(String.self) { self = .string(x) }
    else if let x = try? c.decode([AIJSON].self) { self = .array(x) }
    else { self = .object(try c.decode([String: AIJSON].self)) }
  }

  public func encode(to encoder: any Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .object(let x): try c.encode(x)
    case .array(let x): try c.encode(x)
    case .string(let x): try c.encode(x)
    case .integer(let x): try c.encode(x)
    case .number(let x): try c.encode(x)
    case .bool(let x): try c.encode(x)
    case .null: try c.encodeNil()
    }
  }
}

public struct AIFunctionCall: Codable, Sendable, Equatable {
  public let id: String
  public let type: String
  public let function: Function
  public struct Function: Codable, Sendable, Equatable {
    public let name: String
    /// JSON text, as required by the Chat Completions wire format.
    public let arguments: String
  }
  public init(id: String, name: String, arguments: String) {
    self.id = id; type = "function"; function = Function(name: name, arguments: arguments)
  }
}

public struct AIInferenceMessage: Codable, Sendable, Equatable {
  public enum Role: String, Codable, Sendable { case system, developer, user, assistant, tool }
  public let role: Role
  public let content: String?
  public let toolCalls: [AIFunctionCall]?
  public let toolCallID: String?
  public let name: String?

  public init(role: Role, content: String?, toolCalls: [AIFunctionCall]? = nil,
              toolCallID: String? = nil, name: String? = nil) {
    self.role = role; self.content = content; self.toolCalls = toolCalls
    self.toolCallID = toolCallID; self.name = name
  }
  enum CodingKeys: String, CodingKey {
    case role, content, name
    case toolCalls = "tool_calls", toolCallID = "tool_call_id"
  }
}

public struct AIInferenceTool: Codable, Sendable, Equatable {
  public let type: String
  public let function: Function
  public struct Function: Codable, Sendable, Equatable {
    public let name: String
    public let description: String
    public let parameters: AIJSON
  }
  public init(name: String, description: String, parameters: AIJSON) {
    type = "function"; function = Function(name: name, description: description, parameters: parameters)
  }
}

/// A complete call supplied by its owner. No history, routing, prompt augmentation or fallback.
public struct AIInferenceRequest: Sendable {
  public let model: String
  public let messages: [AIInferenceMessage]
  public let tools: [AIInferenceTool]
  public let outputSchema: AIJSON?
  public let maxOutputTokens: Int?
  public let maxOutputBytes: Int
  public let deadline: Duration

  public init(model: String, messages: [AIInferenceMessage], tools: [AIInferenceTool] = [],
              outputSchema: AIJSON? = nil, maxOutputTokens: Int? = nil,
              maxOutputBytes: Int = 16_384, deadline: Duration = .seconds(30)) {
    self.model = model; self.messages = messages; self.tools = tools
    self.outputSchema = outputSchema; self.maxOutputTokens = maxOutputTokens
    self.maxOutputBytes = maxOutputBytes; self.deadline = deadline
  }
}

public struct AIInferenceReply: Sendable, Equatable {
  public let model: String
  public let responseID: String?
  public let text: String
  public let toolCalls: [AIFunctionCall]
  public let inputTokens: Int?
  public let outputTokens: Int?
  public let totalTokens: Int?
  public let cost: Decimal?
}

public struct AIInferenceModel: Codable, Sendable, Equatable {
  public let id: String
  public let name: String?
  public let contextLength: Int?
  public let supportedParameters: [String]?
  public let pricing: Pricing?
  public struct Pricing: Codable, Sendable, Equatable {
    public let prompt: String
    public let completion: String
    public var isFree: Bool {
      Self.isZero(prompt) && Self.isZero(completion)
    }
    private static func isZero(_ value: String) -> Bool {
      value.range(of: #"\A-?0(?:\.0+)?(?:[eE][+-]?[0-9]+)?\z"#, options: .regularExpression) != nil
    }
  }
  enum CodingKeys: String, CodingKey {
    case id, name, pricing
    case contextLength = "context_length", supportedParameters = "supported_parameters"
  }
}

/// One explicit HTTPS route. Cancellation joins the structured URLSession operation.
/// The shared transport lifetime is independent of any one request.
public struct AIInferenceClient: Sendable {
  private let session: URLSession
  public init() { session = ProviderHTTP.session }
  public init(session: URLSession) { self.session = session }

  public func models(at url: URL) async throws -> [AIInferenceModel] {
    guard ProviderHTTP.isSecureEndpoint(url) else { throw MobileAIError.invalidConfiguration }
    var request = URLRequest(url: url)
    request.httpShouldHandleCookies = false
    request.timeoutInterval = 20
    let (data, _) = try await ProviderHTTP.receive(request, using: session)
    struct Catalog: Decodable { let data: [AIInferenceModel] }
    return try JSONDecoder().decode(Catalog.self, from: data).data
  }

  public func complete(_ input: AIInferenceRequest, endpoint: URL,
                       bearerToken: String? = nil) async throws -> AIInferenceReply {
    guard ProviderHTTP.isSecureEndpoint(endpoint), !input.model.isEmpty,
      !input.messages.isEmpty, input.messages.count <= 64,
      input.maxOutputBytes > 0, input.maxOutputBytes <= 65_536,
      input.maxOutputTokens.map({ $0 > 0 && $0 <= 262_144 }) ?? true,
      input.deadline > .zero, input.deadline <= .seconds(120)
    else { throw MobileAIError.invalidConfiguration }
    for m in input.messages {
      guard m.content != nil || (m.role == .assistant && m.toolCalls?.isEmpty == false),
        (m.role == .tool) == (m.toolCallID != nil),
        m.toolCalls == nil || m.role == .assistant else { throw MobileAIError.invalidConfiguration }
    }
    struct Wire: Encodable {
      let model: String
      let messages: [AIInferenceMessage]
      let tools: [AIInferenceTool]?
      let responseFormat: Format?
      let maxTokens: Int?
      let stream = false
      struct Format: Encodable {
        let type = "json_schema"
        let jsonSchema: Schema
        struct Schema: Encodable { let name = "response"; let strict = true; let schema: AIJSON }
        enum CodingKeys: String, CodingKey { case type; case jsonSchema = "json_schema" }
      }
      enum CodingKeys: String, CodingKey {
        case model, messages, tools, stream
        case responseFormat = "response_format", maxTokens = "max_tokens"
      }
    }
    var request = if let bearerToken {
      try ProviderHTTP.request(endpoint, token: bearerToken)
    } else { URLRequest(url: endpoint) }
    request.httpMethod = "POST"
    request.httpShouldHandleCookies = false
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let d = input.deadline.components
    request.timeoutInterval = Double(d.seconds) + Double(d.attoseconds) / 1e18
    request.httpBody = try JSONEncoder().encode(Wire(model: input.model, messages: input.messages,
      tools: input.tools.isEmpty ? nil : input.tools,
      responseFormat: input.outputSchema.map { .init(jsonSchema: .init(schema: $0)) },
      maxTokens: input.maxOutputTokens))
    guard (request.httpBody?.count ?? 0) <= 1_048_576 else { throw MobileAIError.invalidConfiguration }
    return try await withThrowingTaskGroup(of: AIInferenceReply.self) { group in
      group.addTask { [request] in try await perform(request, input: input) }
      group.addTask {
        try await Task.sleep(for: input.deadline)
        throw URLError(.timedOut)
      }
      defer { group.cancelAll() }
      return try await group.next()!
    }
  }

  private func perform(_ request: URLRequest, input: AIInferenceRequest) async throws
    -> AIInferenceReply
  {
    let (data, response) = try await ProviderHTTP.receive(request, using: session)
    struct Reply: Decodable {
      let id: String?
      let model: String
      let choices: [Choice]
      let usage: Usage?
      struct Usage: Decodable {
        let prompt_tokens: Int?; let completion_tokens: Int?; let total_tokens: Int?; let cost: Decimal?
      }
      struct Choice: Decodable {
        let finish_reason: String?
        let message: Message
        struct Message: Decodable {
          let content: String?
          let refusal: String?
          let tool_calls: [AIFunctionCall]?

          enum CodingKeys: CodingKey { case role, content, refusal, tool_calls }

          init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            if fields.contains(.role),
              (try? fields.decode(String.self, forKey: .role)) != "assistant"
            {
              throw MobileAIError.malformedResponse
            }
            content = try fields.decodeIfPresent(String.self, forKey: .content)
            refusal = try fields.decodeIfPresent(String.self, forKey: .refusal)
            tool_calls = try fields.decodeIfPresent([AIFunctionCall].self, forKey: .tool_calls)
          }
        }
      }
    }
    let result = try JSONDecoder().decode(Reply.self, from: data)
    guard result.choices.count == 1, let choice = result.choices.first,
      result.model.utf8.elementsEqual(input.model.utf8)
    else {
      throw MobileAIError.malformedResponse
    }
    if choice.message.refusal != nil || choice.finish_reason == "content_filter" {
      throw AIServiceError(response: response,
        error: .init(code: "content_filter"), reason: .accessDenied, responseID: result.id)
    }
    let calls = choice.message.tool_calls ?? []
    guard (choice.finish_reason == "stop" && calls.isEmpty)
      || (choice.finish_reason == "tool_calls" && !calls.isEmpty) else {
      throw AIServiceError(response: response,
        error: .init(code: choice.finish_reason ?? "missing_finish_reason", param: "max_tokens"),
        reason: .incompleteResponse, responseID: result.id)
    }
    let text = choice.message.content ?? ""
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !calls.isEmpty else {
      throw MobileAIError.noText
    }
    var outputBytes = text.utf8.count
    for call in calls {
      outputBytes += call.function.arguments.utf8.count + call.function.name.utf8.count + call.id.utf8.count
      guard !call.id.isEmpty, !call.function.name.isEmpty, call.type == "function" else {
        throw MobileAIError.malformedResponse
      }
      _ = try JSONDecoder().decode(AIJSON.self, from: Data(call.function.arguments.utf8))
    }
    guard outputBytes <= input.maxOutputBytes else { throw MobileAIError.inferenceEventTooLarge }
    return AIInferenceReply(model: result.model, responseID: result.id, text: text, toolCalls: calls,
      inputTokens: result.usage?.prompt_tokens, outputTokens: result.usage?.completion_tokens,
      totalTokens: result.usage?.total_tokens, cost: result.usage?.cost)
  }
}
