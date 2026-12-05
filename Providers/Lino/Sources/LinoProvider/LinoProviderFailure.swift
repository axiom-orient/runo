import Foundation
import LanguageModelCore
import RunoLinoTransport

public struct LinoProviderFailure: ModelClientFailure, Sendable {
  public let modelFailureOutcome: ModelRequestFailureOutcome
  public let modelFailureCode: String
  public let errorDescription: String?
  public let modelFailureDetails: [String: JSONValue]

  init(_ code: String, _ message: String, details: [String: JSONValue] = [:], outcome: ModelRequestFailureOutcome = .unknown) {
    modelFailureOutcome = outcome
    modelFailureCode = code; errorDescription = message; modelFailureDetails = details
  }

  static func wrapping(_ error: any Error, configuration: LinoProviderConfiguration, modelID: String? = nil) -> any Error {
    if error is CancellationError { return error }
    if let known = error as? any ModelClientFailure { return known }
    var details: [String: JSONValue] = ["routeID": .string(configuration.routeID),
      "routingRevision": .integer(Int64(configuration.revision)), "origin": .string(configuration.recipient),
      "providerID": .string("lino." + configuration.routeID), "rateLimitScope": .string("provider")]
    if let modelID { details["modelID"] = .string(modelID) }
    if let e = error as? AIServiceError {
      if let x = e.statusCode { details["status"] = .integer(Int64(x)) }
      if let x = e.code { details["code"] = .string(x) }
      if let x = e.parameter { details["parameter"] = .string(x) }
      if let x = e.requestID { details["requestID"] = .string(x) }
      if let x = e.responseID { details["responseID"] = .string(x) }
      if let x = e.retryAt { details["retryAt"] = .string(ISO8601DateFormatter().string(from: x)) }
      let known = (e.statusCode == 429 && e.reason == .rateLimited)
        || e.code == "length" || e.code == "content_filter"
      let code = e.code == "content_filter" ? "policyViolation" : String(describing: e.reason)
      return Self(code, "Server AI request failed.", details: details, outcome: known ? .failed : .unknown)
    }
    if let e = error as? MobileAIError {
      return Self(String(describing: e), "Server AI could not complete the request.", details: details)
    }
    if let e = error as? URLError {
      if e.code == .cancelled { return CancellationError() }
      return Self(e.code == .timedOut ? "deadlineExceeded" : "transportFailure",
        "Server AI could not be reached.", details: details)
    }
    return Self("malformedResponse", "Server AI returned an invalid response.", details: details)
  }
}
