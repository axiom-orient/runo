#if canImport(Security) && canImport(Network) && canImport(CryptoKit)
import Foundation
import Testing
@testable @_spi(Service) import ChatGPTAccount

private final class SavedRegistration: @unchecked Sendable {
  private let lock = NSLock()
  private var mapping: DirectFlow.Mapping?
  init(_ value: DirectFlow.Mapping? = nil) { mapping = value }
  var flow: DirectFlow {
    DirectFlow(app: "Fixture", read: { self.lock.withLock { self.mapping } },
      write: { value in self.lock.withLock { self.mapping = value } })
  }
}

@Test func issuedClientSurvivesFailedExchangeAndRestart() throws {
  let backing = SavedRegistration()
  let original = backing.flow
  let first = try original.start(previous: nil)
  let redirect = try ChatGPTLocalhostCallbackServer(port: 1455, numericLoopback: true).redirectURI
  let auth = try ChatGPTSignInSession.makeAuthorization(profile: .codexSubscription,
    redirectURI: redirect, registration: first)
  func callback(state: String) -> URL {
    redirect.appending(queryItems: [.init(name: "state", value: state), .init(name: "code", value: "fixture"),
      .init(name: "client_id", value: "oaiapp_fixture")])
  }
  #expect(throws: DirectSignInIssue.self) {
    try original.accept(callback(state: "invalid"), pending: auth, registration: first)
  }
  #expect(try original.read()?.client == nil)
  _ = try original.accept(callback(state: auth.state), pending: auth, registration: first)
  // Stop before exchange. The next process has no tokens, but must never register again.
  let next = try backing.flow.start(previous: nil)
  #expect(next.host == first.host && next.client == "oaiapp_fixture")
  #expect(next.nonce != first.nonce)
  #expect(!next.query.contains { $0.name == "agent_name_hint" || $0.value == "dynamic_agent_client" })
  #expect(try backing.flow.read()?.subject == nil)
}

@Test func directRefreshIsSharedAndLogoutKeepsOnlyTheRegistration() async throws {
  let token = expiredToken()
  let store = MemoryCredentials(token: token)
  let backing = SavedRegistration(.init(host: UUID(), client: "oaiapp_test", subject: token.account.accountID))
  let gate = ReceiptGate()
  let account = ChatGPTAccountSession(direct: backing.flow, store: store, transport: GatedTransport(receipt: gate))
  let body = String(decoding: try backing.flow.rotation(token), as: UTF8.self)
  #expect(body.contains("client_id=oaiapp_test") && body.contains("grant_type=refresh_token"))
  #expect(!body.contains("scope=") && !body.contains("dynamic_agent_client"))
  async let first = account.requestAuthorization()
  await gate.entered.wait()
  async let second = account.requestAuthorization()
  await gate.release.open()
  let (one, two) = try await (first, second)
  #expect(one.identity == two.identity && gate.calls == 1)
  #expect(try store.load()?.refreshToken == "new-refresh")
  var allowed = URLRequest(url: account.responsesURL)
  try one.apply(to: &allowed)
  #expect(allowed.value(forHTTPHeaderField: "Chatgpt-Account-Id") == nil)
  var wrong = URLRequest(url: ChatGPTProtocolProfile.codexSubscription.responsesEndpoint)
  #expect(throws: ChatGPTFailure.self) { try one.apply(to: &wrong) }
  let restart = ChatGPTAccountSession(direct: backing.flow, store: store, transport: GatedTransport(receipt: gate))
  #expect(try await restart.requestAuthorization().identity.scope == one.identity.scope)
  #expect(gate.calls == 1)
  try await account.signOut()
  #expect(try store.load() == nil)
  #expect(gate.calls == 2)
  #expect(try await account.hasRegistration())
  #expect(try backing.flow.start(previous: nil).client == "oaiapp_test")
  await #expect(throws: ChatGPTFailure.self) { try await account.validateIdentity(one.identity) }
}

@Test(arguments: [400, 500])
func rejectedRefreshNeverCreatesAnotherRegistration(status: Int) async throws {
  let token = expiredToken()
  let store = MemoryCredentials(token: token)
  let backing = SavedRegistration(.init(host: UUID(), client: "oaiapp_test", subject: token.account.accountID))
  let gate = ReceiptGate()
  await gate.release.open()
  let account = ChatGPTAccountSession(direct: backing.flow, store: store,
    transport: GatedTransport(receipt: gate, status: status, body: Data(#"{"error":"invalid_grant"}"#.utf8)))
  await #expect(throws: ChatGPTFailure.self) { try await account.requestAuthorization() }
  #expect(gate.calls == 1)
  #expect(try (store.load() == nil) == (status == 400))
  #expect(try await account.hasRegistration())
  #expect(try backing.flow.start(previous: store.load()).client == "oaiapp_test")
}
#endif

#if canImport(Security) && canImport(Network) && canImport(CryptoKit)
@Test func reuseOnlyNeverCreatesAnIdentityOrStartsAnAuthorization() async throws {
  for prior in [nil, DirectFlow.Mapping(host: UUID())] {
    let backing = SavedRegistration(prior)
    let receipt = ReceiptGate()
    let session = ChatGPTAccountSession(direct: backing.flow, store: MemoryCredentials(token: nil),
      transport: GatedTransport(receipt: receipt))
    await #expect(throws: ChatGPTFailure(.signInRequired)) {
      try await session.beginSignIn(allowRegistration: false)
    }
    #expect(try backing.flow.read()?.host == prior?.host)
    #expect(try backing.flow.read()?.client == nil)
    #expect(receipt.calls == 0)
  }
}

@Test func existingRegistrationNeedsTheOriginalHostAndVerifiedSubject() throws {
  let host = UUID()
  let prior = Data(#"{"client":"oaiapp_test","subject":"verified","token":"unused"}"#.utf8)
  let restored = try DirectFlow.priorMapping(prior, host: "urn:uuid:" + host.uuidString)
  #expect(restored.host == host && restored.subject == "verified")
  let attempt = try SavedRegistration(restored).flow.start(previous: nil, allowRegistration: false)
  #expect(attempt.client == "oaiapp_test")
  #expect(!attempt.query.contains { $0.name == "agent_name_hint" || $0.value == DirectRegistration.entry })
  #expect(throws: ChatGPTFailure.self) { try DirectFlow.priorMapping(prior, host: nil) }
  for invalid in [#"{"client":"dynamic_agent_client","subject":"verified"}"#,
    #"{"client":"oaiapp_test","subject":""}"#, #"{"client":"oaiapp_test"}"#] {
    #expect(throws: ChatGPTFailure.self) {
      try DirectFlow.priorMapping(Data(invalid.utf8), host: host.uuidString)
    }
  }
}
#endif
