import LanguageModelCore

/// Request-local projection. The Agent transcript remains the only history owner.
struct FoundationToolRequest: Sendable {
  let instructions: String
  let history: [AgentMessage]
  let prompt: String
  let resumesTool: Bool

  init(_ request: ModelRequest, descriptor: ModelDescriptor) throws {
    try request.validateGenerationContract()
    try descriptor.validateGenerationContract()
    try request.validateSupportedCapabilities(descriptor.capabilities)
    guard request.modelID == nil || request.modelID == descriptor.id else {
      throw ModelGenerationFailure(.invalidRequest, "The request selects a different model.")
    }
    guard !request.containsNonTextContent, request.outputFormat == .text,
      request.effectiveRequiredCapabilities.isSubset(of: [
        .textInput, .textOutput, .streaming, .toolCalls,
      ])
    else {
      throw ModelGenerationFailure(
        .policyViolation, "Apple tools admit text and tool history only.")
    }
    var pending: [String: String] = [:]
    var seen = Set<String>()
    for (index, message) in request.messages.enumerated() {
      guard message.reasoningSummary == nil,
        message.role != .system || index == 0
      else {
        throw ModelGenerationFailure(
          .policyViolation, "Only leading instructions and text/tool history are supported.")
      }
      if message.role == .tool {
        guard message.toolCalls.isEmpty, let id = message.toolCallID,
          let name = message.toolName, pending.removeValue(forKey: id) == name
        else {
          throw ModelGenerationFailure(
            .invalidRequest, "A tool result must match one unresolved call ID and name.")
        }
      } else {
        guard pending.isEmpty, message.toolCallID == nil, message.toolName == nil,
          message.toolCalls.isEmpty || message.role == .assistant
        else {
          throw ModelGenerationFailure(
            .invalidRequest, "Tool calls must be answered before the next message.")
        }
        for call in message.toolCalls {
          guard seen.insert(call.id).inserted, call.arguments.objectValue != nil else {
            throw ModelGenerationFailure(
              .invalidRequest, "Historical tool calls require unique IDs and object arguments.")
          }
          pending[call.id] = call.name
        }
      }
    }
    guard pending.isEmpty, let last = request.messages.last,
      (last.role == .user && !last.content.isEmpty) || last.role == .tool
    else {
      throw ModelGenerationFailure(
        .invalidRequest, "A final user prompt or complete tool result group is required.")
    }
    instructions = request.messages.first?.role == .system ? request.messages[0].content : ""
    resumesTool = last.role == .tool
    prompt = resumesTool ? "" : last.content
    history = Array(
      (resumesTool ? request.messages[...] : request.messages.dropLast()).drop(while: {
        $0.role == .system
      }))
  }
}
