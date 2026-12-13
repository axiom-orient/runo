import Foundation
import Testing
import LanguageModelCore
@testable import ChatGPTText

@Test func imageContentPreservesOrderAndExactBytes() throws {
  let bytes = try #require(
    Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
    ))
  let input = try ChatGPTToolWireCodec.inputItems(for: [.init(role: .user,
    contentParts: [.text("source-a"), .image(.init(mimeType: "image/png", data: bytes)), .text("source-b")])])
  let content = try #require(input.first?["content"] as? [[String: Any]])
  #expect(content.count == 3 && content[0]["text"] as? String == "source-a")
  #expect(content[1]["type"] as? String == "input_image")
  #expect(content[1]["image_url"] as? String == "data:image/png;base64," + bytes.base64EncodedString())
  #expect(content[2]["text"] as? String == "source-b")
}

@Test func textRequestsKeepTheirExistingWireShape() throws {
  let input = try ChatGPTToolWireCodec.inputItems(for: [.init(role: .user, content: "original text")])
  #expect(input.first?["content"] as? String == "original text")
}

@Test func unsupportedImagesAndRolesAreRejected() {
  for image in [
    ModelBinaryContent(mimeType: "image/png", data: Data()),
    .init(mimeType: "image/png", data: Data([137, 80, 78, 71, 13, 10, 26, 10])),
    .init(mimeType: "image/jpeg", data: Data([1, 2, 3])),
    .init(mimeType: "image/webp", data: Data("RIFF".utf8)),
    .init(mimeType: "image/gif", data: Data([1])),
    .init(mimeType: "image/png", data: Data(repeating: 0, count: 8 * 1024 * 1024 + 1)),
  ] {
    #expect(throws: ModelGenerationFailure.self) {
      try ChatGPTToolWireCodec.inputItems(for: [.init(role: .user, contentParts: [.image(image)])])
    }
  }
  #expect(throws: ModelGenerationFailure.self) {
    try ChatGPTToolWireCodec.inputItems(for: [.init(role: .system,
      contentParts: [.image(.init(mimeType: "image/png", data: Data([1])))])])
  }
}
