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
    let detail = error
    self.reason = reason ?? Self.classify(status: response?.statusCode, code: detail?.code)
    statusCode = response?.statusCode
    code = detail?.code
    parameter = detail?.param
    requestID = response?.value(forHTTPHeaderField: "x-request-id")
    self.responseID = responseID
    retryAt = HTTPRetryAfter.date(response?.value(forHTTPHeaderField: "Retry-After"), now: now)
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
        ?? (value as? String)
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
    return URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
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

  private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest
    ) async -> URLRequest? { nil }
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
