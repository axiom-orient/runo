import Foundation
import CryptoKit

/// An immutable route admitted by the host. Remote configuration cannot expand this origin allowlist.
public struct LinoProviderConfiguration: Sendable, Equatable {
  public let routeID: String
  public let revision: Int
  public let endpoint: URL
  public let catalogURL: URL
  public let allowedOrigins: Set<String>
  public let preferredModels: [String]

  public init(routeID: String, revision: Int, endpoint: URL, catalogURL: URL,
              allowedOrigins: Set<String>, preferredModels: [String] = ["liquid/lfm-3-1.7b:free"]) throws {
    guard !routeID.isEmpty, routeID.utf8.count <= 64, revision >= 0,
      Self.valid(endpoint), Self.valid(catalogURL),
      allowedOrigins.contains(Self.origin(endpoint)), allowedOrigins.contains(Self.origin(catalogURL)),
      Self.origin(endpoint) == Self.origin(catalogURL),
      preferredModels.allSatisfy({ $0.hasSuffix(":free") && !$0.hasPrefix("nvidia/") }) else {
      throw LinoProviderFailure("invalidConfiguration", "Server AI route is not allowed by the host.")
    }
    self.routeID = routeID; self.revision = revision; self.endpoint = endpoint; self.catalogURL = catalogURL
    self.allowedOrigins = allowedOrigins; self.preferredModels = preferredModels
  }

  public static let kilo = try! Self(routeID: "kilo", revision: 0,
    endpoint: URL(string: "https://ai-gateway.kilo.ai/api/v1/chat/completions")!,
    catalogURL: URL(string: "https://ai-gateway.kilo.ai/api/v1/models")!,
    allowedOrigins: ["https://ai-gateway.kilo.ai"])

  public var recipient: String { Self.origin(endpoint) }
  var fingerprint: String {
    SHA256.hash(data: Data("\(routeID)\n\(revision)\n\(endpoint.absoluteString)\n\(catalogURL.absoluteString)".utf8))
      .map { String(format: "%02x", $0) }.joined()
  }
  static func origin(_ url: URL) -> String {
    "https://\(url.host?.lowercased() ?? "")" + ((url.port ?? 443) == 443 ? "" : ":\(url.port!)")
  }
  private static func valid(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "https" && url.host?.isEmpty == false && url.user == nil
      && url.password == nil && url.query == nil && url.fragment == nil
      && (url.port.map({ (1...65_535).contains($0) }) ?? true)
  }
}
