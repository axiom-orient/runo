import Foundation

public enum ChatGPTImageModel: String, Codable, Hashable, Sendable {
  case gptImage26Flare = "gpt-image-2.6-flare"
  case gptImage26Sunburst = "gpt-image-2.6-sunburst"
}

public enum ChatGPTImageOutputFormat: String, Codable, Hashable, Sendable {
  case png
  case gif
}

public struct ChatGPTImageAnimation: Hashable, Sendable {
  public let frameCount: Int
  public let frameDurationMilliseconds: Int

  public init(frameCount: Int = 9, frameDurationMilliseconds: Int = 200) {
    self.frameCount = frameCount
    self.frameDurationMilliseconds = frameDurationMilliseconds
  }
}

/// Observed container metadata, not a guarantee of visual motion or identity preservation.
public struct ChatGPTImageGIFMetadata: Hashable, Sendable {
  public let width: Int
  public let height: Int
  public let frameDurationsMilliseconds: [Int]
  public let loopCount: Int?
  public var frameCount: Int { frameDurationsMilliseconds.count }
  public var durationMilliseconds: Int { frameDurationsMilliseconds.reduce(0, +) }

  public static func inspect(_ data: Data) throws -> ChatGPTImageGIFMetadata {
    guard data.count <= ChatGPTImageLimits.maximumImageBytes else {
      throw ChatGPTImageFailure(.limitExceeded)
    }
    return try ChatGPTImageGIF.inspect(data, maximumDecodedBytes: ChatGPTImageLimits.maximumPNGDecodedBytes)
  }

  init(width: Int, height: Int, frameDurationsMilliseconds: [Int], loopCount: Int?) {
    self.width = width
    self.height = height
    self.frameDurationsMilliseconds = frameDurationsMilliseconds
    self.loopCount = loopCount
  }
}
