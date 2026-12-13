import Foundation
import LanguageModelCore

/// Each binding owns one transport identity. Copies share that identity in ModelExecutorStore.
package struct RemoteTextModel: LanguageModel {
  package let descriptor: ModelDescriptor
  package let executorConfiguration = UUID()
  private let send: @Sendable (Data) async throws -> (status: Int, contentType: String, body: Data)
  private let encode: @Sendable (String, ModelTextRequest) throws -> Data
  private let decode: @Sendable (Data, String, ModelTextRequest) throws -> String

  package init(
    id: String, providerID: String,
    send: @escaping @Sendable (Data) async throws -> (status: Int, contentType: String, body: Data),
    encode: @escaping @Sendable (String, ModelTextRequest) throws -> Data,
    decode: @escaping @Sendable (Data, String, ModelTextRequest) throws -> String
  ) throws {
    let descriptor = ModelDescriptor(id: id, providerID: providerID, capabilities: .textOnly)
    try descriptor.validateGenerationContract()
    let segments = id.split(separator: "-", omittingEmptySubsequences: false).dropFirst()
    guard segments.contains(where: { $0.first?.isNumber == true }),
      segments.allSatisfy({
        !["auto", "default", "latest", "recommended"].contains($0)
          && $0.wholeMatch(of: /[a-z0-9]+(?:\.[0-9]+)*/) != nil
      })
    else { throw ModelGenerationFailure(.invalidRequest, "An explicit model version is required.") }
    self.descriptor = descriptor
    self.send = send
    self.encode = encode
    self.decode = decode
  }

  package struct Executor: LanguageModelExecutor {
    private let binding: UUID
    private static let bodyLimit = 128 * 1024

    package init(configuration: UUID) { binding = configuration }

    package func respond(
      to request: ModelRequest, model: RemoteTextModel,
      streamingInto channel: ModelGenerationChannel
    ) async throws {
      try Task.checkCancellation()
      guard binding == model.executorConfiguration else {
        throw ModelGenerationFailure(.invalidRequest, "The model binding changed.")
      }
      let input = try ModelTextRequest(request, descriptor: model.descriptor)
      try request.validateSupportedCapabilities(model.descriptor.capabilities)
      // ModelTextRequest preserves an optional leading system instruction and the final user.
      guard input.history.count.isMultiple(of: 2),
        input.history.enumerated().allSatisfy({ index, message in
          message.role == (index.isMultiple(of: 2) ? .user : .assistant)
        }),
        request.messages.allSatisfy({
          !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        })
      else {
        throw ModelGenerationFailure(
          .invalidRequest, "Expected alternating user and assistant text.")
      }

      let id = model.descriptor.id
      guard let body = try? model.encode(id, input) else {
        throw ModelGenerationFailure(.invalidRequest, "Cannot encode the remote text request.")
      }
      guard body.count <= Self.bodyLimit else {
        throw ModelGenerationFailure(.limitExceeded, "The request exceeds the body limit.")
      }

      try Task.checkCancellation()
      try channel.send(.started(descriptor: model.descriptor))
      let response: (status: Int, contentType: String, body: Data)
      do {
        try Task.checkCancellation()
        response = try await model.send(body)
      } catch let failure as ModelExecutorDrainFailure {
        throw ModelExecutorDrainFailure(
          "The transport did not prove completion.", retaining: failure)
      } catch {
        try Task.checkCancellation()
        throw ModelGenerationFailure(.transportFailure, "The remote request failed.")
      }
      try Task.checkCancellation()
      switch response.status {
      case 200: break
      case 401: throw ModelGenerationFailure(.authenticationRequired, "Sign-in is required.")
      case 403: throw ModelGenerationFailure(.policyViolation, "Model access was denied.")
      case 429:
        throw ModelGenerationFailure(.sourceUnavailable, "The service usage limit was reached.")
      default: throw ModelGenerationFailure(.transportFailure, "Unexpected service response.")
      }
      let data = response.body
      guard data.count <= Self.bodyLimit else {
        throw ModelGenerationFailure(.limitExceeded, "The response exceeds the body limit.")
      }
      guard Self.acceptsJSON(response.contentType), !data.isEmpty, !data.contains(0),
        String(data: data, encoding: .utf8) != nil,
        let text = try? model.decode(data, id, input),
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else {
        throw ModelGenerationFailure(.malformedEvent, "Expected a complete text response.")
      }
      try input.validateOutput(text)
      try Task.checkCancellation()
      try channel.send(.completed(ModelTurn(content: text, stopReason: .stop)))
    }

    private static func acceptsJSON(_ value: String) -> Bool {
      guard value.utf8.count <= 128, value.utf8.allSatisfy({ $0 == 9 || (32...126).contains($0) })
      else { return false }
      let parts = value.lowercased().components(separatedBy: ";")
        .map { $0.trimmingCharacters(in: .whitespaces) }
      guard parts.first == "application/json" else { return false }
      if parts.count == 1 { return true }
      guard parts.count == 2 else { return false }
      let parameter = parts[1].components(separatedBy: "=")
        .map { $0.trimmingCharacters(in: .whitespaces) }
      return parameter.count == 2 && parameter[0] == "charset"
        && ["utf-8", "\"utf-8\""].contains(parameter[1])
    }
  }
}
