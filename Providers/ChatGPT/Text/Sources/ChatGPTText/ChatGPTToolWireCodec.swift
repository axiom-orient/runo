import Foundation
import LanguageModelCore

enum ChatGPTToolWireCodec {
  // Reserve the prefix so an authored identifier cannot impersonate an encoded one.
  // Stable hashing also keeps long and Unicode canonical names within the wire limit.
  static func wireName(_ name: String) -> String {
    if !name.hasPrefix("na_"), (1...64).contains(name.utf8.count),
      name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
        || (48...57).contains($0) || $0 == 45 || $0 == 95 }) { return name }
    return "na_" + SHA256HexDigest.digest(name).prefix(61)
  }

  static func canonicalCall(_ call: ToolCall, tools: [ModelTool]) throws -> ToolCall {
    let matches = tools.filter { wireName($0.name) == call.name }
    guard matches.count == 1, let tool = matches.first else {
      throw ModelGenerationFailure(.malformedEvent, "Provider returned an unknown function name.")
    }
    return ToolCall(id: call.id, name: tool.name, arguments: call.arguments, metadata: call.metadata)
  }

  static func validateImages(in messages: [AgentMessage]) throws {
    var imageCount = 0
    var imageBytes = 0
    for message in messages {
      for part in message.contentParts {
        guard case .image(let image) = part else { continue }
        guard message.role == .user, imageCount < 16,
          image.data.count <= 8 * 1024 * 1024,
          image.data.count <= 64 * 1024 * 1024 - imageBytes,
          matchesFormat(image)
        else {
          throw ModelGenerationFailure(
            .invalidRequest, "Expected bounded user images matching their PNG, JPEG or WebP type.")
        }
        imageCount += 1
        imageBytes += image.data.count
      }
    }
  }

  // Validate framing only. Pixel decoding is not part of the subscription transport.
  private static func matchesFormat(_ image: ModelBinaryContent) -> Bool {
    let bytes = image.data
    switch image.mimeType {
    case "image/png":
      return bytes.count > 57
        && bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82])
        && bytes.dropFirst(16).prefix(4).contains(where: { $0 != 0 })
        && bytes.dropFirst(20).prefix(4).contains(where: { $0 != 0 })
        && bytes.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130])
    case "image/jpeg":
      return bytes.count > 5 && bytes.starts(with: [255, 216, 255])
        && bytes.suffix(2).elementsEqual([255, 217])
    case "image/webp":
      guard bytes.count > 20, bytes.starts(with: "RIFF".utf8),
        bytes.dropFirst(8).starts(with: "WEBP".utf8)
      else { return false }
      let length = bytes.dropFirst(4).prefix(4).reversed().reduce(0) { ($0 << 8) | Int($1) }
      let chunk = bytes.dropFirst(12).prefix(4)
      return length == bytes.count - 8
        && ["VP8 ", "VP8L", "VP8X"].contains { chunk.elementsEqual($0.utf8) }
    default: return false
    }
  }

  static func inputItems(for messages: [AgentMessage]) throws -> [[String: Any]] {
    try validateImages(in: messages)
    var items: [[String: Any]] = []
    for message in messages {
      switch message.role {
      case .system, .user:
        guard message.toolCalls.isEmpty, message.toolCallID == nil else {
          throw ModelGenerationFailure(
            .invalidRequest, "Tool state is invalid for a non-tool message.")
        }
        if message.contentParts.allSatisfy({ if case .text = $0 { true } else { false } }) {
          items.append(["role": role(message.role), "content": message.content])
        } else {
          guard message.role == .user else {
            throw ModelGenerationFailure(.invalidRequest, "Images require a user message.")
          }
          let content: [[String: Any]] = try message.contentParts.map { part in
            switch part {
            case .text(let text): return ["type": "input_text", "text": text]
            case .image(let image):
              return ["type": "input_image", "image_url": "data:\(image.mimeType);base64,\(image.data.base64EncodedString())", "detail": "auto"]
            default: throw ModelGenerationFailure(.invalidRequest, "Unsupported message media.")
            }
          }
          items.append(["role": "user", "content": content])
        }

      case .assistant:
        if !message.content.isEmpty {
          items.append(["role": "assistant", "content": message.content])
        }
        for call in message.toolCalls {
          items.append(try functionCallItem(call))
        }

      case .tool:
        guard let callID = message.toolCallID, !callID.isEmpty, message.toolCalls.isEmpty else {
          throw ModelGenerationFailure(.invalidRequest, "Tool messages require exactly one tool call identifier.")
        }
        items.append([
          "type": "function_call_output",
          "call_id": callID,
          "output": try message.modelVisibleContent(),
        ])
      }
    }
    return items
  }

  static func tools(_ tools: [ModelTool]) throws -> [[String: Any]] {
    guard Set(tools.map { wireName($0.name) }).count == tools.count else {
      throw ModelGenerationFailure(.invalidRequest, "Function tool wire names must be unique.")
    }
    return try tools.map { tool in
      [
        "type": "function",
        "name": wireName(tool.name),
        "description": tool.description,
        "strict": false,
        "parameters": try foundationObject(tool.inputSchema),
      ]
    }
  }

  static func functionCall(from item: [String: Any]) throws -> ToolCall {
    guard chatGPTString(item, "type") == "function_call",
      let callID = chatGPTString(item, "call_id"), !callID.isEmpty,
      let name = chatGPTString(item, "name"), !name.isEmpty,
      let argumentsString = chatGPTString(item, "arguments")
    else {
      throw ChatGPTWireError.malformedSSE
    }
    guard argumentsString.utf8.count <= 1_048_576 else {
      throw ChatGPTWireError.responseTooLarge
    }
    let data = Data(argumentsString.utf8)
    let any: Any
    do {
      any = try JSONSerialization.jsonObject(with: data)
    } catch {
      throw ChatGPTWireError.malformedSSE
    }
    guard let object = any as? [String: Any], let arguments = JSONValue.from(any: object) else {
      throw ChatGPTWireError.malformedSSE
    }
    return ToolCall(id: callID, name: name, arguments: arguments)
  }

  private static func functionCallItem(_ call: ToolCall) throws -> [String: Any] {
    let arguments = try foundationObject(call.arguments)
    let data = try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys])
    guard let string = String(data: data, encoding: .utf8) else {
      throw ModelGenerationFailure(.invalidRequest, "Tool call arguments are not valid UTF-8 JSON.")
    }
    return [
      "type": "function_call",
      "call_id": call.id,
      "name": wireName(call.name),
      "arguments": string,
    ]
  }

  private static func foundationObject(_ value: JSONValue) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw ModelGenerationFailure(.invalidRequest, "Function tool schema and arguments must be JSON objects.")
    }
    return object
  }

  private static func role(_ role: AgentMessage.Role) -> String {
    switch role {
    case .system: "system"
    case .user: "user"
    case .assistant: "assistant"
    case .tool: "tool"
    }
  }
}
