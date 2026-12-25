#if canImport(Security)
import Foundation
import Security
import Testing
@testable import ChatGPTAccount

@Test func directSignInValidatesSignatureAndBindsClaimsToAttempt() throws {
  func encoded(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "=", with: "")
  }
  let parameters: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
  let signing = try #require(SecKeyCreateRandomKey(parameters as CFDictionary, nil))
  let publicKey = try #require(SecKeyCopyPublicKey(signing))
  let bytes = try #require(SecKeyCopyExternalRepresentation(publicKey, nil)) as Data
  // The ephemeral 2048-bit PKCS#1 fixture ends in a 256-byte modulus and INTEGER 65537.
  #expect(bytes.suffix(5) == Data([2, 3, 1, 0, 1]))
  let n = encoded(bytes.dropLast(5).suffix(256))
  let keys = Data(#"{"keys":[{"kty":"RSA","kid":"k","n":"\#(n)","e":"AQAB"}]}"#.utf8)
  let header = encoded(Data(#"{"alg":"RS256","kid":"k"}"#.utf8))
  func issue(issuer: String = "https://auth.openai.com", lifetime: Double = 300, audience: Any = "issued") throws -> String {
    let now = Date().timeIntervalSince1970
    let claims = try JSONSerialization.data(withJSONObject: [
      "iss": issuer, "sub": "subject", "email": "example@example.com", "aud": audience, "nonce": "attempt",
      "exp": now + lifetime, "iat": now - 60,
    ])
    let message = header + "." + encoded(claims)
    let signature = try #require(SecKeyCreateSignature(signing, .rsaSignatureMessagePKCS1v15SHA256,
      Data(message.utf8) as CFData, nil))
    return message + "." + encoded(signature as Data)
  }
  let token = try issue()
  #expect(try DirectIdentity.verify(token, keys: keys, client: "issued", nonce: "attempt").sub == "subject")
  let array = try issue(audience: ["issued"])
  #expect(try DirectIdentity.verify(array, keys: keys, client: "issued", nonce: "attempt").sub == "subject")
  for audience in [[], ["other"], ["issued", "other"]] as [[String]] {
    let untrusted = try issue(audience: audience)
    #expect(throws: ChatGPTFailure.self) { try DirectIdentity.verify(untrusted, keys: keys, client: "issued", nonce: "attempt") }
  }
  let other = try issue(issuer: "https://example.com")
  let expired = try issue(lifetime: -10)
  for (input, client, nonce) in [(other, "issued", "attempt"), (expired, "issued", "attempt"),
    (token, "changed", "attempt"), (token, "issued", "changed"), (token + "AA", "issued", "attempt")] {
    #expect(throws: ChatGPTFailure.self) { try DirectIdentity.verify(input, keys: keys, client: client, nonce: nonce) }
  }
}
#endif
