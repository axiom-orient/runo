import Foundation
import ChatGPTAccount
import ChatGPTImage
import RunoDomain
import LanguageModelCore

struct ChatGPTGenerateImageToolArguments: Sendable {
  let prompt: String
  let background: ChatGPTImageBackground
  let quality: ChatGPTImageQuality
  let size: String
  let outputFilename: String?
  let model: ChatGPTImageModel?
  let outputFormat: ChatGPTImageOutputFormat
  let animation: ChatGPTImageAnimation?

  init(
    _ arguments: JSONValue,
    defaultBackground: ChatGPTImageBackground = .auto,
    defaultQuality: ChatGPTImageQuality = .auto,
    defaultSize: String = "auto",
    additionalKeys: Set<String> = []
  ) throws {
    let object = try ChatGPTImageInputPolicy.object(
      arguments, allowing: ChatGPTImageInputPolicy.commonKeys.union(additionalKeys))
    let rawPrompt = try ChatGPTImageInputPolicy.string("prompt", in: object, required: true) ?? ""
    prompt = try ChatGPTImageInputPolicy.prompt(rawPrompt)
    if let text = try ChatGPTImageInputPolicy.string("background", in: object) {
      guard let value = ChatGPTImageBackground(rawValue: text) else {
        throw AgentError.invalidToolCall("Unsupported image background: \(text)")
      }
      background = value
    } else { background = defaultBackground }
    if let text = try ChatGPTImageInputPolicy.string("quality", in: object) {
      guard let value = ChatGPTImageQuality(rawValue: text) else {
        throw AgentError.invalidToolCall("Unsupported image quality: \(text)")
      }
      quality = value
    } else { quality = defaultQuality }
    size = try ChatGPTImageInputPolicy.size(
      ChatGPTImageInputPolicy.string("size", in: object) ?? defaultSize)
    if let name = try ChatGPTImageInputPolicy.string("model", in: object) {
      guard let value = ChatGPTImageModel(rawValue: name) else {
        throw AgentError.invalidToolCall("Unsupported image model: \(name)")
      }
      model = value
    } else { model = nil }
    let formatName = try ChatGPTImageInputPolicy.string("output_format", in: object) ?? "png"
    guard let format = ChatGPTImageOutputFormat(rawValue: formatName) else {
      throw AgentError.invalidToolCall("Unsupported image output format: \(formatName)")
    }
    outputFormat = format
    if format == .gif {
      guard background != .transparent else {
        throw AgentError.invalidToolCall("Transparent GIF output is not supported")
      }
      animation = ChatGPTImageAnimation(
        frameCount: try ChatGPTImageInputPolicy.integer("frame_count", in: object, range: 2...16, default: 9),
        frameDurationMilliseconds: try ChatGPTImageInputPolicy.integer(
          "frame_duration_ms", in: object, range: 20...2000, default: 200))
    } else {
      guard object["frame_count"] == nil, object["frame_duration_ms"] == nil else {
        throw AgentError.invalidToolCall("Frame controls require output_format=gif")
      }
      animation = nil
    }
    outputFilename = try ChatGPTImageInputPolicy.string("output_filename", in: object).map {
      let name = try ChatGPTImageInputPolicy.filename($0, maximumCharacters: 128)
      if format == .gif, name.lowercased().hasSuffix(".png") {
        throw AgentError.invalidToolCall("GIF output requires a GIF filename")
      }
      let output = name.lowercased().hasSuffix(".\(format.rawValue)") ? name : name + ".\(format.rawValue)"
      return try ChatGPTImageInputPolicy.filename(output, maximumCharacters: 255)
    }
  }
}

struct ChatGPTEditImageToolArguments: Sendable {
  let images: [ModelBinaryContent]
  let prompt: String
  let background: ChatGPTImageBackground
  let quality: ChatGPTImageQuality
  let size: String
  let outputFilename: String?
  let model: ChatGPTImageModel?
  let outputFormat: ChatGPTImageOutputFormat
  let animation: ChatGPTImageAnimation?

  init(_ arguments: JSONValue, context: ToolExecutionContext) throws {
    let common = try ChatGPTGenerateImageToolArguments(arguments, additionalKeys: ["images"])
    guard let payloads = arguments["images"]?.arrayValue,
      (1...ChatGPTImageClient.maximumEditImages).contains(payloads.count) else {
      throw AgentError.invalidToolCall("images.edit requires 1...\(ChatGPTImageClient.maximumEditImages) input images")
    }
    images = try payloads.map { try Self.decodeImage($0, context: context) }
    prompt = common.prompt
    background = common.background
    quality = common.quality
    size = common.size
    outputFilename = common.outputFilename
    model = common.model
    outputFormat = common.outputFormat
    animation = common.animation
  }

  static func decodeImage(_ payload: JSONValue, context: ToolExecutionContext) throws -> ModelBinaryContent {
    let object = try ChatGPTImageInputPolicy.object(payload, allowing: [
      "mime_type", "base64", "artifact_relative_path", "sha256", "filename",
    ])
    guard let mimeType = try ChatGPTImageInputPolicy.string("mime_type", in: object, required: true),
      mimeType.lowercased() == "image/png" else {
      throw AgentError.invalidToolCall("Each images.edit input must be image/png")
    }
    let base64 = try ChatGPTImageInputPolicy.string("base64", in: object)
    let relativePath = try ChatGPTImageInputPolicy.string("artifact_relative_path", in: object)
    let digest = try ChatGPTImageInputPolicy.string("sha256", in: object)
    guard (base64 == nil) != (relativePath == nil) else {
      throw AgentError.invalidToolCall("Each image needs exactly one of base64 or artifact_relative_path")
    }
    let data: Data
    if let base64 {
      guard digest == nil else {
        throw AgentError.invalidToolCall("sha256 is only accepted with an artifact_relative_path")
      }
      let maximumEncodedBytes = ((ChatGPTImageClient.maximumInputImageBytes + 2) / 3) * 4
      guard base64.utf8.count <= maximumEncodedBytes,
        let decoded = Data(base64Encoded: base64), !decoded.isEmpty,
        decoded.count <= ChatGPTImageClient.maximumInputImageBytes else {
        throw AgentError.invalidToolCall("Inline image input must contain valid bounded base64")
      }
      data = decoded
    } else if let relativePath, let digest {
      data = try ChatGPTSessionArtifactInputResolver.read(
        relativePath: relativePath, expectedSHA256: digest, context: context)
    } else {
      throw AgentError.invalidToolCall("Artifact-backed image inputs require sha256")
    }
    _ = try ChatGPTImageRasterCodec.decode(data, maximumBytes: ChatGPTImageClient.maximumInputImageBytes)
    let filename = try ChatGPTImageInputPolicy.string("filename", in: object).map {
      try ChatGPTImageInputPolicy.filename($0, maximumCharacters: 255)
    }
    return ModelBinaryContent(mimeType: "image/png", data: data, filename: filename)
  }
}
