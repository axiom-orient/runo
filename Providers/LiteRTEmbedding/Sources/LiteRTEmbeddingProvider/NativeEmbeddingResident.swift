#if os(iOS) || os(macOS)
import CryptoKit
import Dispatch
import EmbeddingCore
import Foundation
import CLiteRTLM

/// C I/O storage only. All pointer access occurs on this private serial queue;
/// LiteRTEmbeddingModel alone decides admission, cancellation and shutdown.
/// Queue closures retain this object until every native call has returned.
final class NativeEmbeddingResident: @unchecked Sendable {
  private let queue = DispatchQueue(label: "Runo.LiteRTEmbedding.native", qos: .userInitiated)
  private var handle: OpaquePointer?

  deinit {
    // No queued work can remain: every submitted closure retains self.
    if let handle { litert_lm_embedding_engine_delete(handle) }
  }

  func load(modelURL: URL, cacheDirectory: URL) async throws {
    try await perform {
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: cacheDirectory.path, isDirectory: &isDirectory),
        isDirectory.boolValue else { throw EmbeddingFailure.invalidInput }
      let file = try FileHandle(forReadingFrom: modelURL)
      let digest: String
      do {
        guard try file.seekToEnd() == EmbeddingGemma2.artifactByteCount else {
          throw EmbeddingFailure.artifactMismatch
        }
        try file.seek(toOffset: 0)
        var sha = SHA256()
        while let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty {
          sha.update(data: chunk)
        }
        digest = sha.finalize().map { String(format: "%02x", $0) }.joined()
      } catch {
        let readFailure = error
        try file.close()
        throw readFailure
      }
      try file.close()
      guard digest == EmbeddingGemma2.artifactSHA256 else { throw EmbeddingFailure.artifactMismatch }
      let metadata = try Self.create { litert_lm_loaded_file_create(modelURL.path, $0) }
      defer { litert_lm_loaded_file_delete(metadata) }
      // Family modality flags include vision/audio even in this text-only
      // file. The locked digest identifies its actual text/embedder sections.
      var modelType = kLiteRtLmModelTypeUnknown
      var dimension: Int32 = 0
      var supportsText = false
      try Self.check(litert_lm_loaded_file_model_type(metadata, &modelType))
      try Self.check(litert_lm_loaded_file_embedding_dimension(metadata, &dimension))
      try Self.check(litert_lm_loaded_file_supports_input_modality(metadata, kLiteRtLmModalityText, &supportsText))
      guard modelType == kLiteRtLmModelTypeEmbedding, dimension == 768, supportsText
      else { throw EmbeddingFailure.artifactMismatch }
      let settings = try Self.create {
        litert_lm_embedding_engine_settings_create(modelURL.path, "cpu", nil, nil, $0)
      }
      defer { litert_lm_embedding_engine_settings_delete(settings) }
      try Self.check(litert_lm_embedding_engine_settings_set_cache_dir(settings, cacheDirectory.path))
      try Self.check(litert_lm_embedding_engine_settings_set_num_threads(settings, 2))
      try Self.check(litert_lm_embedding_engine_settings_set_max_input_length(settings, Int32(EmbeddingGemma2.maximumInputTokens)))
      try Self.check(litert_lm_embedding_engine_settings_set_activation_data_type(settings, kLiteRtLmActivationDataTypeFloat32))
      let engine = try Self.create { litert_lm_embedding_engine_create(settings, $0) }
      self.handle = engine
    }
  }

  func compute(_ text: String) async throws -> [Float] {
    try await perform {
      guard let engine = self.handle else { throw EmbeddingFailure.closed }
      let input = try text.withCString { textPointer in
        try Self.create { litert_lm_input_data_create(kLiteRtLmInputDataTypeText, textPointer, text.utf8.count, $0) }
      }
      defer { litert_lm_input_data_delete(input) }
      let options = try Self.create { litert_lm_embedding_options_create($0) }
      defer { litert_lm_embedding_options_delete(options) }
      try Self.check(litert_lm_embedding_options_set_normalize(options, false))
      try Self.check(litert_lm_embedding_options_set_insert_special_tokens(options, true))
      try Self.check(litert_lm_embedding_options_set_input_overflow_strategy(options, kLiteRtLmInputOverflowStrategyError))
      try Self.check(litert_lm_embedding_options_set_output_size(options, 768))
      let inputs: [OpaquePointer?] = [input]
      let response = try inputs.withUnsafeBufferPointer { inputs in
        try Self.create {
          litert_lm_embedding_engine_compute_embedding(engine, inputs.baseAddress, inputs.count, options, $0)
        }
      }
      defer { litert_lm_embedding_response_delete(response) }
      var size = 0
      try Self.check(litert_lm_embedding_response_get_size(response, &size))
      guard size == 768 else {
        throw EmbeddingFailure.invalidDimension
      }
      var values: UnsafePointer<Float>?
      try Self.check(litert_lm_embedding_response_get_values(response, &values))
      guard let values else {
        throw EmbeddingFailure.invalidVector
      }
      return Array(UnsafeBufferPointer(start: values, count: 768))
    }
  }

  func close() async {
    await withCheckedContinuation { continuation in
      queue.async {
        if let handle = self.handle {
          self.handle = nil
          litert_lm_embedding_engine_delete(handle)
        }
        continuation.resume()
      }
    }
  }

  private func perform<T: Sendable>(
    _ operation: @escaping @Sendable () throws -> T
  ) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
      queue.async {
        do { continuation.resume(returning: try operation()) }
        catch { continuation.resume(throwing: error) }
      }
    }
  }

  private static func check(_ status: LiteRtLmStatusCode) throws {
    // Native diagnostics can include input text or paths. Keep only the
    // status returned by this call, without consulting stale thread-local state.
    guard status == kLiteRtLmStatusOk else {
      throw EmbeddingFailure.nativeFailure(code: Int(status.rawValue))
    }
  }

  private static func create(
    _ operation: (UnsafeMutablePointer<OpaquePointer?>) -> LiteRtLmStatusCode
  ) throws -> OpaquePointer {
    var handle: OpaquePointer?
    try check(operation(&handle))
    guard let handle else {
      throw EmbeddingFailure.nativeFailure(code: Int(kLiteRtLmStatusInternal.rawValue))
    }
    return handle
  }
}
#endif
