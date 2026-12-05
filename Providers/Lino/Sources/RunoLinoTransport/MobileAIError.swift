public enum MobileAIError: Error, Sendable, Equatable {
  case invalidCredential
  case invalidConfiguration
  case accessDenied
  case rateLimited
  case httpStatus(Int)
  case malformedResponse
  case inferenceEventTooLarge
  case incompleteResponse
  case noText
}

