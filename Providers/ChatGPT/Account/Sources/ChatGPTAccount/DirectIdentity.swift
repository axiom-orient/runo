#if canImport(Security)
import Foundation
import Security

/// Accept only the advertised RSA signing key from the pinned issuer's JWKS.
/// Security.framework performs the signature verification before claims are used.
struct DirectIdentity: Decodable {
  // OIDC permits either a string or an array. This client trusts only its own issued ID.
  struct Audience: Decodable {
    let value: String
    init(from decoder: any Decoder) throws {
      let container = try decoder.singleValueContainer()
      if let one = try? container.decode(String.self) { value = one; return }
      let many = try container.decode([String].self)
      guard many.count == 1 else { throw ChatGPTFailure(.authorizationFailed) }
      value = many[0]
    }
  }

  let sub, iss: String
  let email, nonce: String?
  let aud: Audience
  let exp, iat: Double
  let nbf: Double?
  let azp: String?

  static func verify(_ token: String, keys: Data, client: String, nonce: String?) throws -> Self {
    struct Header: Decodable { let alg, kid: String; let crit: [String]? }
    struct Key: Decodable { let kty: String; let kid, alg, use, n, e: String? }
    struct Set: Decodable { let keys: [Key] }
    let invalid = ChatGPTFailure(.authorizationFailed)
    let parts = token.split(separator: ".", omittingEmptySubsequences: false)
    let decoder = JSONDecoder()
    guard parts.count == 3, token.utf8.count <= 65_536,
      let header = try? decoder.decode(Header.self, from: decode(parts[0])),
      header.alg == "RS256", !header.kid.isEmpty, header.crit == nil,
      let jwks = try? decoder.decode(Set.self, from: keys) else { throw invalid }
    let matching = jwks.keys.filter { $0.kid == header.kid }
    guard matching.count == 1, let key = matching.first, key.kty == "RSA",
      key.alg == nil || key.alg == "RS256", key.use == nil || key.use == "sig",
      let modulus = key.n, let exponent = key.e else { throw invalid }
    let n = try decode(modulus[...]), e = try decode(exponent[...])
    guard (256...1024).contains(n.count), n.first! >= 128, (1...8).contains(e.count) else { throw invalid }
    // SecKey's RSA external representation is a PKCS#1 sequence of unsigned integers.
    func field(_ tag: UInt8, _ value: Data) -> Data {
      let count = value.count
      var data = Data([tag])
      if count < 128 { data.append(UInt8(count)) }
      else { data.append(contentsOf: [0x82, UInt8(count >> 8), UInt8(count & 255)]) }
      data.append(value)
      return data
    }
    let der = field(0x30, field(2, Data([0]) + n) + field(2, (e.first! >= 128 ? Data([0]) : Data()) + e))
    let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
    let message = Data(parts.prefix(2).joined(separator: ".").utf8)
    guard let publicKey = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil),
      SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, message as CFData,
        try decode(parts[2]) as CFData, nil),
      let claims = try? decoder.decode(Self.self, from: decode(parts[1])) else { throw invalid }
    let now = Date().timeIntervalSince1970
    guard claims.iss == "https://auth.openai.com", claims.aud.value == client, nonce == nil || claims.nonce == nonce,
      claims.azp == nil || claims.azp == client, claims.exp > now, claims.iat <= now + 60,
      (claims.nbf ?? 0) <= now, ChatGPTClaims.validAccountID(claims.sub) else { throw invalid }
    return claims
  }

  private static func decode(_ value: Substring) throws -> Data {
    let base = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    guard let data = Data(base64Encoded: base + String(repeating: "=", count: (4 - base.utf8.count % 4) % 4))
    else { throw ChatGPTFailure(.authorizationFailed) }
    return data
  }
}
#endif
