import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import ChatGPTAccount
import ChatGPTImage
@testable import ChatGPTImageCapability
import RunoDomain
import LanguageModelCore
#if canImport(ImageIO)
import ImageIO
import CoreGraphics
#endif

@Suite("Image model and animation wiring")
struct ImageAnimationWiringTests {
  @Test(arguments: ["images.generate", "images.edit"])
  func sunburstGIFReachesHTTPAndReturnsOriginalArtifact(_ name: String) async throws {
    let transport = AnimationWireTransport(reportedModel: "gpt-image")
    let tool = try executor(name, transport: transport)
    let result = try await tool.execute(call: .init(id: "gif", name: name,
      arguments: parameters(name)), context: PNGTestFixture.context())
    let requests = await transport.requests
    let request = try #require(requests.first)
    #expect(requests.count == 1)
    #expect(request.url?.path == (name == "images.edit"
      ? "/backend-api/codex/images/edits" : "/backend-api/codex/images/generations"))
    let body = try object(request)
    #expect(body["model"] as? String == "gpt-image-2.6-sunburst")
    #expect(body["output_format"] as? String == "gif")
    #expect(body["frame_count"] as? Int == 2 && body["frame_duration_ms"] as? Int == 200)
    #expect(body["gif"] == nil && body["background"] as? String == "auto")
    if name == "images.edit" { #expect((body["images"] as? [[String: String]])?.count == 1) }
    let artifact = try #require(result.artifacts.first)
    #expect(!result.isError && result.artifacts.count == 1)
    #expect(artifact.data == animationFixture() && artifact.mimeType == "image/gif")
    #expect(artifact.preferredFilename == "story.gif")
    #expect(result.metadata["requestedModelID"] == .string("gpt-image-2.6-sunburst"))
    #expect(result.metadata["model"] == .string("gpt-image-2.6-sunburst"))
    #expect(result.metadata["observedModelID"] == .string("gpt-image"))
    #expect(result.metadata["frameCount"] == .integer(2))
    #expect(result.metadata["frameDurationsMilliseconds"] == .array([.integer(200), .integer(200)]))
    #expect(result.metadata["motionVerification"] == .string("not_run"))
    #expect(result.output["verification"]?["contentSHA256"] == .string(SHA256HexDigest.digest(artifact.data)))
    #expect(result.output["verificationScope"] == .string("gif_structure_frames_dimensions_alpha_only"))
  }

  @Test func invalidAnimationOptionsFailBeforeDispatch() async throws {
    let transport = AnimationWireTransport()
    let tool = try executor("images.generate", transport: transport)
    var invalid: [[String: JSONValue]] = [
      ["model": .string("gpt-image-2.6-sunbusets")],
      ["model": .null], ["output_format": .string("webp")],
      ["frame_count": .integer(2)],
      ["output_format": .string("gif"), "background": .string("transparent")],
      ["output_format": .string("gif"), "output_filename": .string("story.png")],
    ]
    for value in [JSONValue.integer(1), .integer(17), .number(2.5), .bool(true), .null] {
      invalid.append(["output_format": .string("gif"), "frame_count": value])
    }
    for value in [JSONValue.integer(19), .integer(2001), .number(200.5), .bool(false), .null] {
      invalid.append(["output_format": .string("gif"), "frame_duration_ms": value])
    }
    for values in invalid {
      let arguments = ["prompt": JSONValue.string("subject")].merging(values) { _, value in value }
      do {
        _ = try await tool.execute(call: .init(id: "invalid", name: "images.generate", arguments: .object(arguments)),
          context: PNGTestFixture.context())
        Issue.record("Invalid options reached image dispatch")
      } catch let failure as EffectFailure {
        #expect(failure.effectFailureCertainty == .definiteFailure)
      }
    }
    #expect(await transport.requests.isEmpty)
  }

  @Test func gifDefaultsAndSchemasAgree() throws {
    let arguments = try ChatGPTGenerateImageToolArguments([
      "prompt": "subject", "output_format": "gif", "output_filename": "story",
    ])
    #expect(arguments.animation == .init(frameCount: 9, frameDurationMilliseconds: 200))
    #expect(arguments.outputFilename == "story.gif" && arguments.model == nil)
    for definition in [ChatGPTImagesToolPack.generateDefinition, ChatGPTImagesToolPack.editDefinition] {
      let properties = try #require(definition.inputSchema["properties"]?.objectValue)
      #expect(properties["model"]?["enum"]?.arrayValue?.contains(.string("gpt-image-2.6-sunburst")) == true)
      #expect(properties["output_format"]?["enum"] == .array([.string("png"), .string("gif")]))
      #expect(properties["frame_count"]?["minimum"] == .integer(2))
      #expect(properties["frame_count"]?["maximum"] == .integer(16))
      #expect(definition.effect == .mutation && definition.approvalPolicy == .requireApproval)
    }
  }

  @Test func inheritedSunburstPNGRemainsPNGAndUnknownVersionStaysUnknown() async throws {
    let transport = AnimationWireTransport(reply: .png)
    let tool = try executor("images.generate", transport: transport, defaultModel: .gptImage26Sunburst)
    let result = try await tool.execute(call: .init(id: "png", name: "images.generate",
      arguments: ["prompt": "subject"]), context: PNGTestFixture.context())
    let captured = try #require(await transport.requests.first)
    let body = try object(captured)
    #expect(body["model"] as? String == "gpt-image-2.6-sunburst")
    #expect(body["output_format"] == nil && body["frame_count"] == nil && body["frame_duration_ms"] == nil)
    #expect(result.artifacts.first?.mimeType == "image/png")
    #expect(result.artifacts.first?.data == PNGTestFixture.png())
    #expect(result.metadata["requestedModelID"] == .string("gpt-image-2.6-sunburst"))
    #expect(result.metadata["observedModelID"] == .null)
    #expect(result.output["verificationScope"] == .string("png_structure_dimensions_alpha_only"))
  }

  @Test func serviceRejectionIsNotRetriedOrChangedToPNG() async throws {
    let transport = AnimationWireTransport(reply: .rejection)
    let tool = try executor("images.generate", transport: transport)
    do {
      _ = try await tool.execute(call: .init(id: "rejected", name: "images.generate",
        arguments: parameters("images.generate")), context: PNGTestFixture.context())
      Issue.record("Service rejection became success")
    } catch let failure as EffectFailure {
      #expect(failure.effectFailureCertainty == .definiteFailure)
      #expect(failure.cause.contains("GIF output is not enabled"))
    }
    #expect(await transport.requests.count == 1)
  }

  @Test func returnedPNGDoesNotSatisfyGIFRequest() async throws {
    let transport = AnimationWireTransport(reply: .png)
    let tool = try executor("images.generate", transport: transport)
    do {
      _ = try await tool.execute(call: .init(id: "wrong-format", name: "images.generate",
        arguments: parameters("images.generate")), context: PNGTestFixture.context())
      Issue.record("PNG was accepted as an animation")
    } catch let failure as EffectFailure {
      #expect(failure.effectFailureCertainty == .outcomeUnknown)
    }
    #expect(await transport.requests.count == 1)
  }

  @Test func customClientCannotChangeAnExplicitModelUnnoticed() throws {
    let changed = ChatGPTImageResult(image: .init(mimeType: "image/png", data: PNGTestFixture.png()),
      createdAt: .init(timeIntervalSince1970: 123), requestedModelID: "gpt-image-2.6-flare")
    #expect(throws: AgentError.self) {
      _ = try ChatGPTImageToolResultBuilder.makeResult(callID: "changed", toolName: "images.generate",
        requestPrompt: "subject", requestedBackground: .auto, requestedSize: "auto",
        result: changed, preferredFilename: nil, requestedModelID: "gpt-image-2.6-sunburst")
    }
  }

  @Test func malformedGIFPixelsCannotBecomeAVerifiedArtifact() throws {
    var data = animationFixture()
    data[39] = 0xFF
    data[40] = 0xFF
    #expect(throws: ChatGPTImageFailure.self) { try ChatGPTImageGIFMetadata.inspect(data) }
    let malformed = ChatGPTImageResult(image: .init(mimeType: "image/gif", data: data),
      createdAt: .init(timeIntervalSince1970: 123))
    #expect(throws: ChatGPTImageFailure.self) {
      _ = try ChatGPTImageToolResultBuilder.makeResult(callID: "bad-pixels", toolName: "images.generate",
        requestPrompt: "subject", requestedBackground: .auto, requestedSize: "auto",
        result: malformed, preferredFilename: nil, requestedOutputFormat: .gif)
    }
  }

  #if canImport(ImageIO)
  @Test func nativeEncodedGIFSurvivesDictionaryGrowthAndFrameInspection() throws {
    let encoded = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(encoded, "com.compuserve.gif" as CFString, 2, nil))
    for frame in 0..<2 {
      let pixels = (0..<(32 * 32)).flatMap { index -> [UInt8] in
        [UInt8(truncatingIfNeeded: index * 71 + frame), UInt8(truncatingIfNeeded: index * 37 + frame * 17),
          UInt8(truncatingIfNeeded: index * 13 + frame * 41), 255]
      }
      let source = try #require(CGImageSourceCreateWithData(PNGTestFixture.png(width: 32, height: 32, rgba: pixels) as CFData, nil))
      let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
      CGImageDestinationAddImage(destination, image,
        [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] as CFDictionary)
    }
    try #require(CGImageDestinationFinalize(destination))
    let data = encoded as Data
    let result = try ChatGPTImageToolResultBuilder.makeResult(callID: "native", toolName: "images.generate",
      requestPrompt: "subject", requestedBackground: .auto, requestedSize: "32x32",
      result: .init(image: .init(mimeType: "image/gif", data: data), createdAt: .init(timeIntervalSince1970: 123)),
      preferredFilename: nil, requestedOutputFormat: .gif)
    #expect(!result.isError)
    #expect(result.artifacts.first?.data == data && result.metadata["frameCount"] == .integer(2))
  }
  #endif

  private func executor(_ name: String, transport: AnimationWireTransport,
    defaultModel: ChatGPTImageModel = .gptImage26Flare) throws -> any ToolExecutor {
    let account = ChatGPTAccountSession(profile: .codexSubscription,
      store: AnimationCredentials(), transport: transport)
    let client = try ChatGPTImageClient(account: account, transport: transport, model: defaultModel)
    return try #require(ChatGPTImagesToolPack(client: client).executors().first { $0.definition.name == name })
  }

  private func parameters(_ name: String) -> JSONValue {
    var fields: [String: JSONValue] = ["prompt": .string("subject"),
      "model": .string("gpt-image-2.6-sunburst"), "output_format": .string("gif"),
      "frame_count": .integer(2), "output_filename": .string("story.gif")]
    if name == "images.edit" { fields["images"] = .array([PNGTestFixture.inline()]) }
    return .object(fields)
  }

  private func object(_ request: URLRequest) throws -> [String: Any] {
    let data = try #require(request.httpBody)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }
}

private struct AnimationCredentials: ChatGPTCredentialStoring {
  func load() throws -> ChatGPTTokenSet? {
    .init(accessToken: "fixture-access", refreshToken: "fixture-refresh", idToken: "fixture-id",
      expiresAt: .init(timeIntervalSince1970: 4_000_000_000),
      account: .init(accountID: "fixture-account", plan: nil, email: nil))
  }
  func save(_ value: ChatGPTTokenSet) throws { throw ChatGPTFailure(.credentialStorageFailed) }
  func delete() throws { throw ChatGPTFailure(.credentialStorageFailed) }
}

private actor AnimationWireTransport: ChatGPTTransport {
  enum Reply: Sendable { case gif, png, rejection }
  let reply: Reply
  let reportedModel: String?
  private(set) var requests: [URLRequest] = []
  init(reply: Reply = .gif, reportedModel: String? = nil) {
    self.reply = reply
    self.reportedModel = reportedModel
  }
  func stream(_ request: URLRequest, maxResponseBytes: Int) async throws
    -> AsyncThrowingStream<ChatGPTTransportElement, any Error> {
    try await invocation(request, maxResponseBytes: maxResponseBytes).events
  }
  func invocation(_ request: URLRequest, maxResponseBytes: Int) async throws -> ChatGPTTransportInvocation {
    requests.append(request)
    var response: [String: Any] = ["created": 123,
      "data": [["b64_json": (reply == .png ? PNGTestFixture.png() : animationFixture()).base64EncodedString()]]]
    if let reportedModel { response["model"] = reportedModel }
    if reply == .rejection { response = ["detail": "GIF output is not enabled for this request."] }
    let body = try JSONSerialization.data(withJSONObject: response)
    let status = reply == .rejection ? 400 : 200
    let events = AsyncThrowingStream<ChatGPTTransportElement, any Error> { continuation in
      continuation.yield(.response(statusCode: status, headers: [:]))
      continuation.yield(.body(body))
      continuation.finish()
    }
    return .init(events: events, cancel: {}, waitForCompletion: {})
  }
}

private func animationFixture() -> Data {
  var data = Data("GIF89a".utf8)
  data.append(contentsOf: [1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255])
  for code: UInt8 in [0x44, 0x4C] {
    data.append(contentsOf: [0x21, 0xF9, 4, 0, 20, 0, 0, 0,
      0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, code, 1, 0])
  }
  data.append(0x3B)
  return data
}
