import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(ImageIO)
import ImageIO
import CoreGraphics
import CryptoKit
#endif
import Testing
@testable import ChatGPTAccount
@testable import ChatGPTImage

/// One explicit real request. Credentials use the existing read-only qualification contract.
@Test(.enabled(if: ProcessInfo.processInfo.environment["RUNO_LIVE_GIF"] == "1"))
func subscriptionGIF26RealEndpoint() async throws {
  let env = ProcessInfo.processInfo.environment
  let authPath = try #require(env["RUNO_LIVE_AUTH_FILE"])
  let output = URL(fileURLWithPath: try #require(env["RUNO_GIF_OUTPUT"]), isDirectory: true)
  let modelName = env["RUNO_LIVE_IMAGE_MODEL"] ?? ChatGPTImageModel.gptImage26Flare.rawValue
  let model = try #require(ChatGPTImageModel(rawValue: modelName))
  let account = try gifLiveAccount(path: authPath)
  try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
  let dispatch = output.appendingPathComponent("dispatch.json")
  let gif = output.appendingPathComponent("generated.gif")
  guard !FileManager.default.fileExists(atPath: dispatch.path), !FileManager.default.fileExists(atPath: gif.path) else {
    throw ChatGPTImageFailure(.invalidRequest, responseCode: "existing_dispatch_do_not_repeat")
  }
  let client = try ChatGPTImageClient(account: account, model: model)
  let request = ChatGPTImageGenerationRequest(
    prompt: "A small orange paper kite gently swaying left and right above a blue hill, clearly changing position across frames. Minimal flat illustration, fixed camera, seamless loop, opaque ivory background, no text.",
    background: .opaque, quality: .low,
    turnID: env["RUNO_GIF_TURN_ID"].flatMap(UUID.init(uuidString:)) ?? UUID(),
    outputFormat: .gif, animation: .init())
  let attempt: [String: Any] = ["state": "dispatching", "authentication": "existing ChatGPT subscription",
    "requestedModel": client.requestedModelID, "outputFormat": "gif", "frameCount": 9,
    "frameDurationMS": 200, "turnID": request.turnID.uuidString, "automaticRetry": false]
  try JSONSerialization.data(withJSONObject: attempt, options: [.prettyPrinted, .sortedKeys])
    .write(to: dispatch, options: .withoutOverwriting)
  do {
    let result = try await client.generate(request)
    try result.image.data.write(to: gif, options: .withoutOverwriting)
    let metadata = try #require(result.gifMetadata)
    var report: [String: Any] = ["state": "received", "mime": result.image.mimeType,
      "requestedModel": client.requestedModelID, "observedModel": result.observedModelID as Any? ?? NSNull(),
      "providerRequestID": result.imageGenerationRequestID as Any? ?? NSNull(), "bytes": result.image.data.count,
      "width": metadata.width, "height": metadata.height, "frames": metadata.frameCount,
      "durationMS": metadata.durationMilliseconds]
    #if canImport(ImageIO)
    let source = try #require(CGImageSourceCreateWithData(result.image.data as CFData, nil))
    let count = CGImageSourceGetCount(source)
    var hashes = Set<String>()
    for index in 0..<count {
      let image = try #require(CGImageSourceCreateImageAtIndex(source, index, nil))
      var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
      try pixels.withUnsafeMutableBytes { buffer in
        let context = try #require(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
          bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      }
      hashes.insert(SHA256.hash(data: Data(pixels)).map { String(format: "%02x", $0) }.joined())
    }
    report["nativeDecodedFrames"] = count
    report["distinctDecodedFrames"] = hashes.count
    report["gifSHA256"] = SHA256.hash(data: result.image.data).map { String(format: "%02x", $0) }.joined()
    report["animated"] = count == metadata.frameCount && hashes.count > 1
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      .write(to: output.appendingPathComponent("result.json"), options: .atomic)
    try #require(count == metadata.frameCount && hashes.count > 1)
    #else
    throw ChatGPTImageFailure(.invalidRequest, responseCode: "native_decoder_required")
    #endif
  } catch {
    let failure = error as? ChatGPTImageFailure
    let report: [String: Any] = ["state": "failed_no_success_claim", "requestedModel": client.requestedModelID,
      "code": failure?.code.rawValue ?? "native_validation_failed", "httpStatus": failure?.httpStatusCode as Any? ?? NSNull(),
      "responseCode": failure?.responseCode as Any? ?? NSNull(), "reason": failure?.responseReason as Any? ?? NSNull(),
      "providerRequestID": failure?.requestID as Any? ?? NSNull(), "automaticRetry": false]
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
      .write(to: output.appendingPathComponent("failure.json"), options: .atomic)
    throw error
  }
}

private func gifLiveAccount(path: String) throws -> ChatGPTAccountSession {
  let attributes = try FileManager.default.attributesOfItem(atPath: path)
  guard attributes[.type] as? FileAttributeType == .typeRegular,
    let size = attributes[.size] as? NSNumber, size.intValue <= 256 * 1024 else {
    throw ChatGPTFailure(.invalidConfiguration)
  }
  struct Auth: Decodable { let tokens: Tokens }
  struct Tokens: Decodable { let access_token: String; let refresh_token: String; let id_token: String }
  let value = try JSONDecoder().decode(Auth.self, from: Data(contentsOf: URL(fileURLWithPath: path))).tokens
  let expiration = try ChatGPTClaims.expiration(accessToken: value.access_token, expiresIn: nil)
  guard expiration.timeIntervalSinceNow > 600 else { throw ChatGPTFailure(.signInRequired) }
  let token = ChatGPTTokenSet(accessToken: value.access_token, refreshToken: value.refresh_token,
    idToken: value.id_token, expiresAt: expiration, account: try ChatGPTClaims.account(idToken: value.id_token))
  try token.validate()
  return ChatGPTAccountSession(profile: .codexSubscription, store: GIFReadOnlyCredentials(token: token), transport: GIFNoRefreshTransport())
}

private struct GIFReadOnlyCredentials: ChatGPTCredentialStoring {
  let token: ChatGPTTokenSet
  func load() throws -> ChatGPTTokenSet? { token }
  func save(_ value: ChatGPTTokenSet) throws { throw ChatGPTFailure(.credentialStorageFailed) }
  func delete() throws { throw ChatGPTFailure(.credentialStorageFailed) }
}

private struct GIFNoRefreshTransport: ChatGPTTransport {
  func invocation(_ request: URLRequest, maxResponseBytes: Int) async throws -> ChatGPTTransportInvocation {
    guard request.url?.path != "/oauth/token" else { throw ChatGPTFailure(.tokenRefreshUnavailable) }
    return try await URLSessionChatGPTTransport().invocation(request, maxResponseBytes: maxResponseBytes)
  }
  func stream(_ request: URLRequest, maxResponseBytes: Int) async throws -> AsyncThrowingStream<ChatGPTTransportElement, any Error> {
    try await invocation(request, maxResponseBytes: maxResponseBytes).events
  }
}
