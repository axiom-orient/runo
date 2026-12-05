import Foundation

/// Bounded GIF container inspection. Native decoding and visual motion are separate checks.
enum ChatGPTImageGIF {
  static func inspect(_ data: Data, maximumDecodedBytes: Int) throws -> ChatGPTImageGIFMetadata {
    var reader = Reader(data: data)
    let signature = try reader.bytes(6)
    guard signature == Data("GIF89a".utf8) || signature == Data("GIF87a".utf8) else {
      throw ChatGPTImageFailure(.malformedResponse)
    }
    let width = try reader.word(), height = try reader.word()
    guard width > 0, height > 0, width <= 32_768, height <= 32_768,
      width * height <= maximumDecodedBytes / 4 else {
      throw ChatGPTImageFailure(.limitExceeded)
    }
    let packed = try reader.byte()
    try reader.skip(2)
    let globalTable = packed & 0x80 != 0
    let globalColors = globalTable ? (1 << Int((packed & 7) + 1)) : 0
    if globalTable { try reader.skip(3 * globalColors) }
    var delays: [Int] = []
    var delay = 0
    var loopCount: Int?
    while true {
      switch try reader.byte() {
      case 0x3B:
        guard reader.isAtEnd, delays.count >= 2 else { throw ChatGPTImageFailure(.malformedResponse) }
        return .init(width: width, height: height, frameDurationsMilliseconds: delays, loopCount: loopCount)
      case 0x2C:
        let left = try reader.word(), top = try reader.word()
        let frameWidth = try reader.word(), frameHeight = try reader.word()
        guard frameWidth > 0, frameHeight > 0,
          left + frameWidth <= width, top + frameHeight <= height else {
          throw ChatGPTImageFailure(.malformedResponse)
        }
        let flags = try reader.byte()
        let localTable = flags & 0x80 != 0
        guard globalTable || localTable else { throw ChatGPTImageFailure(.malformedResponse) }
        let colors = localTable ? (1 << Int((flags & 7) + 1)) : globalColors
        if localTable { try reader.skip(3 * colors) }
        let minimumCodeSize = try reader.byte()
        guard (2...8).contains(minimumCodeSize) else { throw ChatGPTImageFailure(.malformedResponse) }
        guard delays.count < 16, width * height <= maximumDecodedBytes / 4 / (delays.count + 1) else {
          throw ChatGPTImageFailure(.limitExceeded)
        }
        try validateLZW(reader.blocks(), minimumCodeSize: minimumCodeSize,
          pixelCount: frameWidth * frameHeight, colors: colors)
        delays.append(delay); delay = 0
      case 0x21:
        switch try reader.byte() {
        case 0xF9:
          guard try reader.byte() == 4 else { throw ChatGPTImageFailure(.malformedResponse) }
          let flags = try reader.byte()
          guard flags & 0xE2 == 0, (flags >> 2) & 7 <= 3 else {
            throw ChatGPTImageFailure(.malformedResponse)
          }
          delay = try reader.word() * 10
          try reader.skip(1)
          guard try reader.byte() == 0 else { throw ChatGPTImageFailure(.malformedResponse) }
        case 0xFF:
          guard try reader.byte() == 11 else { throw ChatGPTImageFailure(.malformedResponse) }
          let identifier = try reader.bytes(11)
          let isLoop = identifier == Data("NETSCAPE2.0".utf8) || identifier == Data("ANIMEXTS1.0".utf8)
          if isLoop {
            guard try reader.byte() == 3, try reader.byte() == 1 else {
              throw ChatGPTImageFailure(.malformedResponse)
            }
            loopCount = try reader.word()
            guard try reader.byte() == 0 else { throw ChatGPTImageFailure(.malformedResponse) }
          } else { _ = try reader.skipBlocks() }
        case 0xFE: _ = try reader.skipBlocks()
        default: throw ChatGPTImageFailure(.malformedResponse)
        }
      default: throw ChatGPTImageFailure(.malformedResponse)
      }
    }
  }

  private static func validateLZW(_ data: Data, minimumCodeSize: Int, pixelCount: Int, colors: Int) throws {
    let clear = 1 << minimumCodeSize
    let end = clear + 1
    var lengths = [Int](repeating: 0, count: 4096)
    for code in 0..<clear { lengths[code] = 1 }
    var codes = Codes(data: data)
    var width = minimumCodeSize + 1
    var next = clear + 2
    var previous: Int?
    var decoded = 0
    while true {
      let code = try codes.read(width)
      if code == clear {
        width = minimumCodeSize + 1
        next = clear + 2
        previous = nil
        continue
      }
      if code == end {
        guard decoded == pixelCount else { throw ChatGPTImageFailure(.malformedResponse) }
        return
      }
      let count: Int
      if code < clear {
        guard code < colors else { throw ChatGPTImageFailure(.malformedResponse) }
        count = 1
      } else if code < next, lengths[code] > 0 {
        count = lengths[code]
      } else if code == next, let previous {
        count = lengths[previous] + 1
      } else { throw ChatGPTImageFailure(.malformedResponse) }
      guard count <= pixelCount - decoded else { throw ChatGPTImageFailure(.malformedResponse) }
      decoded += count
      if let previous, next < 4096 {
        lengths[next] = lengths[previous] + 1
        next += 1
        if next == (1 << width), width < 12 { width += 1 }
      }
      previous = code
    }
  }

  private struct Codes {
    let data: Data
    var offset = 0
    var bits: UInt32 = 0
    var count = 0

    mutating func read(_ width: Int) throws -> Int {
      while count < width {
        guard offset < data.count else { throw ChatGPTImageFailure(.malformedResponse) }
        bits |= UInt32(data[data.startIndex + offset]) << count
        count += 8
        offset += 1
      }
      let code = Int(bits & ((1 << width) - 1))
      bits >>= width
      count -= width
      return code
    }
  }

  private struct Reader {
    let data: Data
    var offset = 0
    var isAtEnd: Bool { offset == data.count }

    mutating func byte() throws -> Int {
      guard offset < data.count else { throw ChatGPTImageFailure(.malformedResponse) }
      defer { offset += 1 }
      return Int(data[data.startIndex + offset])
    }

    mutating func word() throws -> Int {
      let low = try byte()
      return try low | (byte() << 8)
    }

    mutating func skip(_ count: Int) throws {
      guard count >= 0, count <= data.count - offset else { throw ChatGPTImageFailure(.malformedResponse) }
      offset += count
    }

    mutating func bytes(_ count: Int) throws -> Data {
      let start = offset
      try skip(count)
      return data.subdata(in: (data.startIndex + start)..<(data.startIndex + offset))
    }

    mutating func skipBlocks() throws -> Bool {
      var hasData = false
      while true {
        let count = try byte()
        if count == 0 { return hasData }
        hasData = true
        try skip(count)
      }
    }

    mutating func blocks() throws -> Data {
      var output = Data()
      while true {
        let count = try byte()
        if count == 0 { return output }
        output.append(try bytes(count))
      }
    }
  }
}
