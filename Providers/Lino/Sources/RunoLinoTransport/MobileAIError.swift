import Foundation

public enum MobileAIError: Error, Sendable, Equatable {
  case emptyPrompt
  case invalidCredential
  case invalidConfiguration
  case signInRequired
  case accessDenied
  case signInBusy
  case invalidCallback
  case invalidIdentity
  case accountMismatch
  case authorizationTimedOut
  case callbackUnavailable
  case keychainFailure(Int32)
  case noAvailableModel
  case rateLimited
  case httpStatus(Int)
  case malformedResponse
  case unexpectedInferenceContentType
  case invalidInferenceCompletion
  case inferenceEventTooLarge
  case incompleteResponse
  case noText
  case revocationUnconfirmed
}

