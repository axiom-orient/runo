import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import ChatGPTAccount
@testable import ChatGPTImage

@Test func subscriptionGIFCarries26RequestAndRetainsActualFormat() async throws {
  let probe = GIFResultTransport()
  let account = ChatGPTAccountSession(profile: .codexSubscription, store: FormatCredentials(), transport: probe)
  let client = try ChatGPTImageClient(account: account, transport: probe)
  let result = try await client.generate(.init(prompt: "fixture animation", outputFormat: .gif,
    animation: .init(frameCount: 2)))
  #expect(client.requestedModelID == "gpt-image-2.6-flare")
  let request = try #require(await probe.requests.first)
  #expect(request.url?.absoluteString == "https://chatgpt.com/backend-api/codex/images/generations")
  let bytes = try #require(request.httpBody)
  let body = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
  #expect(body["model"] as? String == "gpt-image-2.6-flare")
  #expect(body["output_format"] as? String == "gif")
  #expect(body["frame_count"] as? Int == 2 && body["frame_duration_ms"] as? Int == 200)
  #expect(body["gif"] == nil)
  #expect(result.image.mimeType == "image/gif" && result.image.filename == "generated.gif")
  #expect(result.gifMetadata?.frameCount == 2 && result.gifMetadata?.durationMilliseconds == 400)
  #expect(result.imageGenerationRequestID == "observed-fixture-id")
  #expect(result.requestedModelID == "gpt-image-2.6-flare" && result.observedModelID == "gpt-image-2.6-flare")
}

@Test func malformedGIFAndPNGFormatConfusionAreRejected() throws {
  let gif = formatGIF()
  let truncated = gif.dropLast()
  #expect(throws: ChatGPTImageFailure.self) {
    try ChatGPTImageGIF.inspect(Data(truncated), maximumDecodedBytes: 64 * 1024 * 1024)
  }
  let body = try JSONSerialization.data(withJSONObject: ["created": 123, "data": [["b64_json": gif.base64EncodedString()]]])
  #expect(throws: ChatGPTImageFailure.self) {
    try ChatGPTImageWireCodec.decodeResponse(body, maximumImageBytes: 1024,
      maximumPNGPixelCount: 1024, maximumPNGDecodedBytes: 4096)
  }
}

@Test func sunburstOverrideDoesNotChangeTheClientDefault() async throws {
  let probe = GIFResultTransport()
  let account = ChatGPTAccountSession(profile: .codexSubscription, store: FormatCredentials(), transport: probe)
  let client = try ChatGPTImageClient(account: account, transport: probe)
  let sunburst = try await client.generate(.init(prompt: "fixture", outputFormat: .gif, model: .gptImage26Sunburst))
  let inherited = try await client.generate(.init(prompt: "fixture", outputFormat: .gif))
  let requests = await probe.requests
  let models = try requests.map { request in
    let data = try #require(request.httpBody)
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    return object["model"] as? String
  }
  #expect(models == ["gpt-image-2.6-sunburst", "gpt-image-2.6-flare"])
  #expect(client.requestedModelID == "gpt-image-2.6-flare")
  #expect(sunburst.requestedModelID == "gpt-image-2.6-sunburst")
  #expect(sunburst.observedModelID == "gpt-image-2.6-flare")
  #expect(inherited.requestedModelID == client.requestedModelID)
}

@Test func invalidGIFControlsNeverDispatch() async throws {
  let probe = GIFResultTransport()
  let account = ChatGPTAccountSession(profile: .codexSubscription, store: FormatCredentials(), transport: probe)
  let client = try ChatGPTImageClient(account: account, transport: probe)
  let requests: [ChatGPTImageGenerationRequest] = [
    .init(prompt: "fixture", outputFormat: .gif, animation: .init(frameCount: 17)),
    .init(prompt: "fixture", outputFormat: .gif, animation: .init(frameDurationMilliseconds: 0)),
    .init(prompt: "fixture", background: .transparent, outputFormat: .gif),
    .init(prompt: "fixture", animation: .init()),
  ]
  for request in requests {
    await #expect(throws: ChatGPTImageFailure(.invalidRequest)) { try await client.generate(request) }
  }
  #expect(await probe.requests.isEmpty)
}

@Test func reportedModelPreservesGenericNamesWithoutExposingArbitraryText() throws {
  for (model, expected) in [("gpt-image", "gpt-image" as String?),
    ("gpt-image-2-codex", "gpt-image-2-codex"), ("private request text", nil),
    ("gpt-image-" + String(repeating: "a", count: 81), nil)] {
    let body = try JSONSerialization.data(withJSONObject: ["created": 123, "model": model,
      "data": [["b64_json": formatGIF().base64EncodedString()]]])
    let result = try ChatGPTImageWireCodec.decodeResponse(body, maximumImageBytes: 1024,
      maximumPNGPixelCount: 1024, maximumPNGDecodedBytes: 4096,
      outputFormat: .gif, requestedModelID: "gpt-image-2.6-sunburst")
    #expect(result.observedModelID == expected)
    #expect(result.requestedModelID == "gpt-image-2.6-sunburst")
  }
}

@Test func structuredServiceRejectionKeepsReasonWithoutInput() throws {
  let body = try JSONSerialization.data(withJSONObject: ["detail": [
    "code": "unsupported_model", "message": "Unsupported image model.", "input": "private material"]])
  let failure = ChatGPTImageWireCodec.rejection(status: 400, headers: [:], body: body)
  #expect(failure.responseCode == "unsupported_model" && failure.responseReason == "The subscription image service rejected the requested model.")
  #expect(failure.diagnosticDescription?.contains("private material") == false)
  let privateError = Data(#"{"error":{"code":"invalid_request","message":"private request text"}}"#.utf8)
  #expect(ChatGPTImageWireCodec.rejection(status: 400, headers: [:], body: privateError).responseReason == nil)
}

@Test func gifUnavailableIsAServiceRejectionWithoutPrivateInput() throws {
  let body = Data(#"{"detail":"GIF output is not enabled for this request.","input":"private material"}"#.utf8)
  let failure = ChatGPTImageWireCodec.rejection(status: 400, headers: [:], body: body)
  #expect(failure.code == .serviceRejected && failure.httpStatusCode == 400)
  #expect(failure.responseReason == "GIF output is not enabled for this subscription request.")
  #expect(failure.diagnosticDescription?.contains("private material") == false)
}

private struct FormatCredentials: ChatGPTCredentialStoring {
  func load() throws -> ChatGPTTokenSet? {
    .init(accessToken: "test-access", refreshToken: "test-refresh", idToken: "id",
      expiresAt: .init(timeIntervalSince1970: 4_000_000_000),
      account: .init(accountID: "test-account", plan: nil, email: nil))
  }
  func save(_ token: ChatGPTTokenSet) throws { throw ChatGPTFailure(.credentialStorageFailed) }
  func delete() throws { throw ChatGPTFailure(.credentialStorageFailed) }
}

private actor GIFResultTransport: ChatGPTTransport {
  var requests: [URLRequest] = []
  func stream(_ request: URLRequest, maxResponseBytes: Int) async throws
    -> AsyncThrowingStream<ChatGPTTransportElement, any Error> {
    try await invocation(request, maxResponseBytes: maxResponseBytes).events
  }
  func invocation(_ request: URLRequest, maxResponseBytes: Int) async throws -> ChatGPTTransportInvocation {
    requests.append(request)
    let body = try JSONSerialization.data(withJSONObject: ["created": 123,
      "model": "gpt-image-2.6-flare", "data": [["b64_json": formatGIF().base64EncodedString()]]])
    let events = AsyncThrowingStream<ChatGPTTransportElement, any Error> { continuation in
      continuation.yield(.response(statusCode: 200, headers: ["x-request-id": "observed-fixture-id"]))
      continuation.yield(.body(body)); continuation.finish()
    }
    return .init(events: events, cancel: {}, waitForCompletion: {})
  }
}

private func formatGIF() -> Data {
  var data = Data("GIF89a".utf8)
  data.append(contentsOf: [1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255])
  for code: UInt8 in [0x44, 0x4C] {
    data.append(contentsOf: [0x21, 0xF9, 4, 0, 20, 0, 0, 0,
      0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, code, 1, 0])
  }
  data.append(0x3B)
  return data
}
