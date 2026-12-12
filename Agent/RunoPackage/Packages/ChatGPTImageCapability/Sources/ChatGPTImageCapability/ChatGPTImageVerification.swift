import Foundation
import ChatGPTAccount
import ChatGPTImage
import RunoDomain
import LanguageModelCore

#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

public enum ChatGPTImageTransparencyObservation: String, Codable, Hashable, Sendable {
  case transparentPixelsPresent = "transparent_pixels_present"
  case fullyOpaque = "fully_opaque"
  case unknown
}

public enum ChatGPTImageVerificationStatus: String, Codable, Hashable, Sendable {
  case verified
  case structuralOnly = "structural_only"
  case needsRepair = "needs_repair"
}

public struct ChatGPTImageVerification: Codable, Hashable, Sendable {
  public let width: Int
  public let height: Int
  public let contentSHA256: String
  public let transparency: ChatGPTImageTransparencyObservation
  public let status: ChatGPTImageVerificationStatus
  public let mismatches: [String]

  public init(
    width: Int,
    height: Int,
    contentSHA256: String,
    transparency: ChatGPTImageTransparencyObservation,
    status: ChatGPTImageVerificationStatus,
    mismatches: [String]
  ) {
    self.width = width
    self.height = height
    self.contentSHA256 = contentSHA256
    self.transparency = transparency
    self.status = status
    self.mismatches = mismatches
  }

  public var jsonValue: JSONValue {
    .object([
      "width": .integer(Int64(width)),
      "height": .integer(Int64(height)),
      "contentSHA256": .string(contentSHA256),
      "transparency": .string(transparency.rawValue),
      "status": .string(status.rawValue),
      "mismatches": .array(mismatches.map(JSONValue.string)),
    ])
  }
}

enum ChatGPTImageArtifactInspector {
  static func inspect(
    _ data: Data,
    requestedBackground: ChatGPTImageBackground,
    requestedSize: String
  ) throws -> ChatGPTImageVerification {
    let header = try ChatGPTPNGStructure.parse(data)
    guard !header.isAnimated else { throw AgentError.invalidToolCall("One static PNG is required") }
    let transparency: ChatGPTImageTransparencyObservation
    #if canImport(CoreGraphics) && canImport(ImageIO)
    // A down-converted 16-bit alpha plane cannot prove that all original samples were opaque.
    if header.bitDepth > 8 {
      transparency = .unknown
    } else {
      let raster = try ChatGPTImageRasterCodec.decode(data)
      transparency = raster.hasTransparentPixels ? .transparentPixelsPresent : .fullyOpaque
    }
    #else
    transparency = .unknown
    #endif
    return try verification(data, width: header.width, height: header.height, transparency: transparency,
      requestedBackground: requestedBackground, requestedSize: requestedSize)
  }

  static func inspectGIF(
    _ data: Data,
    requestedBackground: ChatGPTImageBackground,
    requestedSize: String
  ) throws -> (verification: ChatGPTImageVerification, metadata: ChatGPTImageGIFMetadata) {
    let metadata = try ChatGPTImageGIFMetadata.inspect(data)
    let transparency: ChatGPTImageTransparencyObservation
    #if canImport(CoreGraphics) && canImport(ImageIO)
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    let decodeOptions = [kCGImageSourceShouldCache: true,
      kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, options),
      CGImageSourceGetStatus(source) == .statusComplete,
      CGImageSourceGetCount(source) == metadata.frameCount,
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
      throw AgentError.invalidToolCall("GIF frames could not be completely decoded")
    }
    var hasTransparentPixels = false
    for index in 0..<metadata.frameCount {
      try autoreleasepool {
        guard let image = CGImageSourceCreateImageAtIndex(source, index, decodeOptions),
          image.width == metadata.width, image.height == metadata.height,
          CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else {
          throw AgentError.invalidToolCall("GIF frame could not be completely decoded")
        }
        var pixels = [UInt8](repeating: 0, count: metadata.width * metadata.height * 4)
        let decoded = pixels.withUnsafeMutableBytes { storage -> Bool in
          guard let context = CGContext(data: storage.baseAddress, width: metadata.width, height: metadata.height,
            bitsPerComponent: 8, bytesPerRow: metadata.width * 4, space: colorSpace,
            bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
          context.setBlendMode(.copy)
          context.draw(image, in: CGRect(x: 0, y: 0, width: metadata.width, height: metadata.height))
          return true
        }
        guard decoded, CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else {
          throw AgentError.invalidToolCall("GIF pixels could not be completely decoded")
        }
        hasTransparentPixels = hasTransparentPixels || stride(from: 3, to: pixels.count, by: 4).contains { pixels[$0] < 255 }
      }
    }
    transparency = hasTransparentPixels ? .transparentPixelsPresent : .fullyOpaque
    #else
    transparency = .unknown
    #endif
    return (try verification(data, width: metadata.width, height: metadata.height, transparency: transparency,
      requestedBackground: requestedBackground, requestedSize: requestedSize), metadata)
  }

  private static func verification(_ data: Data, width: Int, height: Int,
    transparency: ChatGPTImageTransparencyObservation, requestedBackground: ChatGPTImageBackground,
    requestedSize: String) throws -> ChatGPTImageVerification {
    let normalizedSize = try ChatGPTImageInputPolicy.size(requestedSize)
    var mismatches: [String] = []
    if normalizedSize != "auto", normalizedSize != "\(width)x\(height)" {
      mismatches.append("size requested \(normalizedSize), observed \(width)x\(height)")
    }
    switch (requestedBackground, transparency) {
    case (.transparent, .fullyOpaque):
      mismatches.append("transparent background requested, but decoded output is fully opaque")
    case (.opaque, .transparentPixelsPresent):
      mismatches.append("opaque background requested, but decoded output contains transparent pixels")
    default: break
    }
    let status: ChatGPTImageVerificationStatus
    if !mismatches.isEmpty { status = .needsRepair }
    else if transparency == .unknown { status = .structuralOnly }
    else { status = .verified }
    return ChatGPTImageVerification(
      width: width, height: height, contentSHA256: SHA256HexDigest.digest(data),
      transparency: transparency, status: status, mismatches: mismatches)
  }
}
