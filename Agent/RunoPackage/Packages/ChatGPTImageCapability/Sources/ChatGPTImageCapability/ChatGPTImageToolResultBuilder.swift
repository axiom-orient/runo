import Foundation
import ChatGPTAccount
import ChatGPTImage
import RunoDomain
import LanguageModelCore

enum ChatGPTImageToolResultBuilder {
  static func makeResult(
    callID: String,
    toolName: String,
    requestPrompt: String,
    requestedBackground: ChatGPTImageBackground,
    requestedSize: String,
    result: ChatGPTImageResult,
    preferredFilename: String?,
    requestedOutputFormat: ChatGPTImageOutputFormat = .png,
    requestedModelID: String? = nil
  ) throws -> ToolResult {
    if let requestedModelID, let clientModel = result.requestedModelID, requestedModelID != clientModel {
      throw AgentError.invalidToolCall("Image client changed the requested model")
    }
    guard result.image.mimeType.lowercased() == "image/\(requestedOutputFormat.rawValue)" else {
      throw AgentError.invalidToolCall("Image provider returned a different output format")
    }
    let verification: ChatGPTImageVerification
    let gif: ChatGPTImageGIFMetadata?
    let scope: String
    switch requestedOutputFormat {
    case .png:
      verification = try ChatGPTImageArtifactInspector.inspect(result.image.data,
        requestedBackground: requestedBackground, requestedSize: requestedSize)
      gif = nil
      scope = "png_structure_dimensions_alpha_only"
    case .gif:
      let observed = try ChatGPTImageArtifactInspector.inspectGIF(result.image.data,
        requestedBackground: requestedBackground, requestedSize: requestedSize)
      verification = observed.verification
      gif = observed.metadata
      scope = "gif_structure_frames_dimensions_alpha_only"
    }
    let filename = try sanitizedFilename(
      preferredFilename ?? result.image.filename ?? defaultFilename(for: toolName, format: requestedOutputFormat),
      format: requestedOutputFormat
    )
    let promptSHA256 = SHA256HexDigest.digest(requestPrompt)

    let requestedModel = result.requestedModelID ?? requestedModelID
    var metadata: [String: JSONValue] = [
      "providerID": .string(ChatGPTImagesCapability.providerID),
      "model": requestedModel.map(JSONValue.string) ?? .null,
      "requestedModelID": requestedModel.map(JSONValue.string) ?? .null,
      "observedModelID": result.observedModelID.map(JSONValue.string) ?? .null,
      "modelMeaning": .string("requested_model_alias"),
      "outputFormat": .string(requestedOutputFormat.rawValue),
      "mimeType": .string(result.image.mimeType),
      "providerBackground": result.background.map { .string($0.rawValue) } ?? .null,
      "requestedBackground": .string(requestedBackground.rawValue),
      "quality": result.quality.map { .string($0.rawValue) } ?? .null,
      "providerSize": result.size.map(JSONValue.string) ?? .null,
      "requestedSize": .string(requestedSize),
      "promptSHA256": .string(promptSHA256),
      "imageGenerationRequestID": result.imageGenerationRequestID.map(JSONValue.string) ?? .null,
      "verification": verification.jsonValue,
      "semanticVerification": .string("not_run"),
      "verificationScope": .string(scope),
    ]
    if let gif {
      metadata["frameCount"] = .integer(Int64(gif.frameCount))
      metadata["frameDurationsMilliseconds"] = .array(gif.frameDurationsMilliseconds.map { .integer(Int64($0)) })
      metadata["loopCount"] = gif.loopCount.map { .integer(Int64($0)) } ?? .null
      metadata["motionVerification"] = .string("not_run")
    }

    let content: String
    switch verification.status {
    case .verified:
      content = "Image artifact created; \(requestedOutputFormat.rawValue.uppercased()) structure, size and alpha observations accepted: \(filename)"
    case .structuralOnly:
      content = "Image artifact created with structural verification only: \(filename)"
    case .needsRepair:
      content = "Image artifact created, but requested output constraints need repair/review: \(filename)"
    }

    return ToolResult(
      callID: callID,
      toolName: toolName,
      output: .object([
        "content": .string(content),
        "filename": .string(filename),
        "mime_type": .string(result.image.mimeType),
        "verification": verification.jsonValue,
        "semanticVerification": .string("not_run"),
        "verificationScope": .string(scope),
      ]),
      isError: verification.status != .verified,
      artifacts: [
        ArtifactWriteRequest(
          preferredFilename: filename,
          mimeType: result.image.mimeType,
          data: result.image.data,
          metadata: metadata
        )
      ],
      metadata: metadata
    )
  }

  private static func defaultFilename(for toolName: String, format: ChatGPTImageOutputFormat) -> String {
    "\(toolName.replacingOccurrences(of: ".", with: "-")).\(format.rawValue)"
  }

  private static func sanitizedFilename(_ filename: String, format: ChatGPTImageOutputFormat) throws -> String {
    let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
    let plain = trimmed.isEmpty ? "image.\(format.rawValue)" : trimmed
    let noPath = plain.components(separatedBy: CharacterSet(charactersIn: "/\\")).last ?? plain
    let output = noPath.lowercased().hasSuffix(".\(format.rawValue)") ? noPath : noPath + ".\(format.rawValue)"
    return try ChatGPTImageInputPolicy.filename(output, maximumCharacters: 255)
  }
}
