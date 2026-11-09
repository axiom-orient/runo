import ModelArtifactStore
import CryptoKit
import Foundation
#if os(macOS)
  import Darwin
#endif

guard CommandLine.arguments.count == 3 else { exit(2) }
#if os(macOS)
  if CommandLine.arguments[1] == "--verification-memory" {
    let result = try await verificationMemory(
      root: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
    let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    print(String(decoding: data, as: UTF8.self))
    exit(0)
  }
#endif
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let ready = URL(fileURLWithPath: CommandLine.arguments[2])
let bytes = Data("model".utf8)
let digest = ArtifactDigest(
  rawValue: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())!
let manifest = try ArtifactManifest(
  artifactID: "text",
  files: [try .init(path: "model.bin", byteCount: UInt64(bytes.count), sha256: digest)])
let store = try ModelArtifactStore(rootURL: root, minimumFreeBytes: 0)
let lease = try await store.open(manifest)
try Data("ready".utf8).write(to: ready, options: .atomic)
try await Task.sleep(for: .seconds(30))
lease.close()

#if os(macOS)
  private func verificationMemory(root: URL) async throws -> [String: Int64] {
    var chunk = Data(count: 1_048_576)
    var seed: UInt64 = 0x72AD_3471_F5B9_6C83
    for index in chunk.indices {
      seed ^= seed << 13
      seed ^= seed >> 7
      seed ^= seed << 17
      chunk[index] = UInt8(truncatingIfNeeded: seed >> 32)
    }
    let chunkCount = 128
    var hasher = SHA256()
    for _ in 0..<chunkCount { hasher.update(data: chunk) }
    let digest = ArtifactDigest(
      rawValue: hasher.finalize().map { String(format: "%02x", $0) }.joined())!
    let byteCount = UInt64(chunk.count * chunkCount)
    let manifest = try ArtifactManifest(
      artifactID: "memory", files: [try .init(path: "weights.bin", byteCount: byteCount, sha256: digest)])
    let store = try ModelArtifactStore(rootURL: root, minimumFreeBytes: 0)
    let staging = try await store.beginStaging(for: manifest)
    let file = staging.directoryURL.appending(path: "weights.bin")
    guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let writer = try FileHandle(forWritingTo: file)
    for _ in 0..<chunkCount { try writer.write(contentsOf: chunk) }
    try writer.close()

    let baseline = try maximumResidentBytes()
    let published = try await store.publish(staging)
    let publishGrowth = try maximumResidentBytes() - baseline
    published.close()
    let reopened = try await store.open(manifest)
    let openGrowth = try maximumResidentBytes() - baseline
    reopened.close()
    return ["byteCount": Int64(byteCount), "baselineResidentBytes": baseline,
            "publishResidentGrowthBytes": publishGrowth, "openResidentGrowthBytes": openGrowth]
  }

  private func maximumResidentBytes() throws -> Int64 {
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw CocoaError(.fileReadUnknown) }
    return Int64(usage.ru_maxrss)
  }
#endif
