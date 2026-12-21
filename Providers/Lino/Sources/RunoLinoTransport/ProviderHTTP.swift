import Foundation

public struct AIServiceError: Error, Sendable, Equatable {
  public let reason: MobileAIError
  public let statusCode: Int?
  public let code: String?
  public let parameter: String?
  public let requestID: String?
  public let responseID: String?
  public let retryAt: Date?

  init(
    response: HTTPURLResponse?, error: ProviderErrorBody? = nil,
    reason: MobileAIError? = nil, responseID: String? = nil, now: Date = Date()
  ) {
    let safeCode = Self.identifier(error?.code)
    self.reason = reason ?? Self.classify(status: response?.statusCode, code: safeCode)
    statusCode = response?.statusCode
    code = safeCode
    parameter = Self.identifier(error?.param)
    requestID = Self.identifier(response?.value(forHTTPHeaderField: "x-request-id"))
    self.responseID = Self.identifier(responseID)
    retryAt = HTTPRetryAfter.date(response?.value(forHTTPHeaderField: "Retry-After"), now: now)
  }

  // Failure metadata can reach the host's durable ledger. Never include diagnostic prose.
  private static func identifier(_ value: String?) -> String? {
    guard let value, (1...128).contains(value.utf8.count),
      value.utf8.allSatisfy({ byte in
        switch byte {
        case 45, 46, 48...57, 65...90, 95, 97...122: true
        default: false
        }
      })
    else { return nil }
    return value
  }

  private static func classify(status: Int?, code: String?) -> MobileAIError {
    if let numericStatus = code.flatMap(Int.init), (400..<600).contains(numericStatus) {
      return classify(status: numericStatus, code: nil)
    }
    if code == "rate_limit_exceeded" { return .rateLimited }
    switch status {
    case 401: return .invalidCredential
    case 403: return .accessDenied
    case 429: return .rateLimited
    case let status? where !(200..<300).contains(status): return .httpStatus(status)
    default: return .incompleteResponse
    }
  }
}

struct ProviderErrorBody {
  let code: String?
  let param: String?

  init(code: String?, param: String? = nil) {
    self.code = code
    self.param = param
  }
}

struct ProviderErrorEnvelope {
  let error: ProviderErrorBody?

  init?(_ data: Data) {
    guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
      return nil
    }
    let choices = object["choices"] as? [[String: Any]] ?? []
    let rawError = ([object] + choices).compactMap { $0["error"] }.first { !($0 is NSNull) }
    error = rawError.map { value in
      let body = value as? [String: Any]
      let code =
        (body?["code"] as? String) ?? (body?["code"] as? Int).map(String.init)
      return ProviderErrorBody(
        code: code,
        param: body?["param"] as? String)
    }
  }
}

enum ProviderHTTP {
  static let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false
    config.timeoutIntervalForRequest = 60
    config.timeoutIntervalForResource = 120
    return URLSession(configuration: config)
  }()

  static func request(_ url: URL, token: String) throws -> URLRequest {
    guard isCredential(token) else { throw MobileAIError.invalidCredential }
    var request = URLRequest(url: url)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return request
  }

  static func isCredential(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.allSatisfy { $0 > 32 && $0 < 127 }
  }

  static func isSecureEndpoint(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" && url.host?.isEmpty == false
      && url.user == nil && url.password == nil && url.query == nil && url.fragment == nil
      && (url.port.map { (1...65_535).contains($0) } ?? true)
      && !url.path.isEmpty && url.path != "/"
  }

  static func check(_ response: URLResponse, data: Data? = nil) throws {
    guard let response = response as? HTTPURLResponse else {
      throw MobileAIError.malformedResponse
    }
    let error = data.flatMap(ProviderErrorEnvelope.init)?.error
    if !(200..<300).contains(response.statusCode) || error != nil {
      throw AIServiceError(response: response, error: error)
    }
  }

  static func receive(_ request: URLRequest, using session: URLSession) async throws -> (
    Data, HTTPURLResponse
  ) {
    try Task.checkCancellation()
    // Background sessions do not support task-specific delegates.
    guard session.configuration.identifier == nil else { throw MobileAIError.invalidConfiguration }
    var uncached = request
    uncached.cachePolicy = .reloadIgnoringLocalCacheData
    let task = session.dataTask(with: uncached)
    let receiver = LimitedResponse()
    task.delegate = receiver
    let data = try await withTaskCancellationHandler {
      try await receiver.read(task)
    } onCancel: {
      receiver.cancel(task)
    }
    try Task.checkCancellation()
    guard let response = task.response as? HTTPURLResponse, response.url == request.url else {
      throw MobileAIError.malformedResponse
    }
    try check(response, data: data)
    guard response.statusCode == 200, response.mimeType?.lowercased() == "application/json" else {
      throw MobileAIError.malformedResponse
    }
    return (data, response)
  }
}

/// The task retains its delegate. Only its native completion callback releases the caller.
private final class LimitedResponse: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let limit = 4 * 1024 * 1024
  private let lock = NSLock()
  private var waiter: CheckedContinuation<Data, any Error>?
  private var body = Data()
  private var rejection: (any Error)?

  func read(_ task: URLSessionDataTask) async throws -> Data {
    do {
      return try await withCheckedThrowingContinuation { continuation in
        lock.withLock { waiter = continuation }
        // Covers cancellation before the waiter was registered.
        if Task.isCancelled { task.cancel() } else { task.resume() }
      }
    } catch {
      try Task.checkCancellation()
      throw error
    }
  }

  func cancel(_ task: URLSessionTask) {
    if lock.withLock({ waiter != nil }) { task.cancel() }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    lock.withLock { rejection = AIServiceError(response: response) }
    task.cancel()
    return nil
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask,
    willCacheResponse proposedResponse: CachedURLResponse
  ) async -> CachedURLResponse? { nil }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse
  ) async -> URLSession.ResponseDisposition {
    guard response.expectedContentLength <= limit else {
      lock.withLock { rejection = MobileAIError.inferenceEventTooLarge }
      return .cancel
    }
    return .allow
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    let stop = lock.withLock {
      guard rejection == nil else { return false }
      guard data.count <= limit - body.count else {
        rejection = MobileAIError.inferenceEventTooLarge
        return true
      }
      body.append(data)
      return false
    }
    if stop { dataTask.cancel() }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    let (completion, bytes, failure) = lock.withLock {
      defer { waiter = nil }
      return (waiter, body, rejection ?? error)
    }
    if let failure {
      completion?.resume(throwing: failure)
    } else {
      completion?.resume(returning: bytes)
    }
  }
}

enum HTTPRetryAfter {
  static func date(_ value: String?, now: Date) -> Date? {
    guard let value else { return nil }
    if let seconds = TimeInterval(value), seconds.isFinite, seconds >= 0 {
      return now.addingTimeInterval(seconds)
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
    return formatter.date(from: value)
  }
}
