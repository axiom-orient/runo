import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable @_spi(Service) import ChatGPTAccount

@Test func refreshCannotReplaceAccountClaims() async throws {
  let receipt = ReceiptGate()
  await receipt.release.open()
  let old = expiredToken()
  let store = MemoryCredentials(token: old)
  let session = ChatGPTAccountSession(
    profile: .codexSubscription, store: store,
    transport: GatedTransport(receipt: receipt, body: try signInBody(accountID: "other")))
  await #expect(throws: ChatGPTFailure(.tokenRefreshFailed)) {
    _ = try await session.requestAuthorization()
  }
  #expect(try store.load() == old)
}

@Test func refreshCannotChangeSubjectWithinAccount() throws {
  func token(subject: String) throws -> ChatGPTTokenSet {
    let claims = try JSONSerialization.data(withJSONObject: ["sub": subject]).base64EncodedString()
    return ChatGPTTokenSet(
      accessToken: "fixture", refreshToken: "fixture", idToken: "a.\(claims).b", expiresAt: Date(),
      account: .init(accountID: "account-1", plan: nil, email: nil))
  }
  #expect(throws: ChatGPTFailure(.tokenRefreshFailed)) {
    try ChatGPTClaims.validateRefresh(from: token(subject: "first"), to: token(subject: "other"))
  }
}

@Test func previousLoginIsOnlyUpdatedDuringRefreshAndThenSurvivesRestart() async throws {
  let receipt = ReceiptGate()
  await receipt.release.open()
  let token = ChatGPTTokenSet(
    accessToken: "fixture", refreshToken: "fixture", idToken: "fixture",
    expiresAt: Date(timeIntervalSince1970: 4_000_000_000),
    account: .init(accountID: "account-1", plan: nil, email: nil))
  let store = MemoryCredentials(token: token)
  let session = ChatGPTAccountSession(
    profile: .codexSubscription, store: store, transport: GatedTransport(receipt: receipt))
  let scope = try await session.requestAuthorization().identity.scope
  #expect(try await session.requestAuthorization().identity.scope == scope)
  #expect(try store.load()?.loginID == nil)
  #expect(receipt.calls == 0)
  _ = try await session.requestAuthorization(forceRefresh: true)
  let persisted = try #require(try store.load())
  let data = try JSONEncoder().encode(persisted)
  let saved = try JSONDecoder().decode(ChatGPTTokenSet.self, from: data)
  let restart = ChatGPTAccountSession(
    profile: .codexSubscription, store: MemoryCredentials(token: saved),
    transport: GatedTransport(receipt: receipt))
  #expect(try await restart.requestAuthorization().identity.scope == scope)
  #expect(receipt.calls == 1)
}

@Test func logoutDiscardsTheTemporaryScopeEvenForTheSameAccount() async throws {
  let signIn = SignInPort()
  await signIn.prepare()
  let token = ChatGPTTokenSet(
    accessToken: "fixture", refreshToken: "fixture", idToken: "fixture",
    expiresAt: Date(timeIntervalSince1970: 4_000_000_000),
    account: .init(accountID: "account-1", plan: nil, email: nil))
  let store = MemoryCredentials(token: token)
  let session = ChatGPTAccountSession(
    profile: .codexSubscription, store: store, transport: GatedTransport(receipt: ReceiptGate()),
    startAuthorization: signIn.start)
  let old = try await session.requestAuthorization().identity.scope
  try await session.signOut()
  _ = try await session.beginSignIn()
  try await session.cancelSignIn()
  try store.save(token)
  #expect(try await session.requestAuthorization().identity.scope != old)
  #expect(try store.load()?.loginID == nil)
}

@Test func explicitLoginAlwaysCreatesANewScope() async throws {
  let receipt = ReceiptGate()
  await receipt.release.open()
  let signIn = SignInPort()
  await signIn.prepare()
  let store = MemoryCredentials(token: nil)
  let session = ChatGPTAccountSession(
    profile: .codexSubscription, store: store,
    transport: GatedTransport(receipt: receipt, body: try signInBody()),
    startAuthorization: signIn.start)
  await #expect(throws: ChatGPTFailure(.signInRequired)) {
    _ = try await session.requestAuthorization()
  }
  #expect(receipt.calls == 0)
  _ = try await session.completeSignIn(session.beginSignIn())
  let first = try await session.requestAuthorization().identity
  #expect(try store.load()?.loginID == first.scope)
  try await session.signOut()
  _ = try await session.completeSignIn(session.beginSignIn())
  #expect(try await session.requestAuthorization().identity.scope != first.scope)
  await #expect(throws: ChatGPTFailure(.signInRequired)) {
    try await session.validateIdentity(first)
  }
}

@Test func catalogIdentitySurvivesTokenRotationButNotLogout() async throws {
  let receipt = ReceiptGate()
  await receipt.release.open()
  let store = MemoryCredentials(token: expiredToken())
  let session = ChatGPTAccountSession(
    profile: .codexSubscription, store: store,
    transport: GatedTransport(receipt: receipt))
  let identity = try await session.requestAuthorization().identity
  _ = try await session.requestAuthorization(forceRefresh: true)
  try await session.validateIdentity(identity)
  try await session.signOut()
  await #expect(throws: ChatGPTFailure(.signInRequired)) {
    try await session.validateIdentity(identity)
  }
}

@Test func signOutJoinsRefreshBeforeDeletingCredentials() async throws {
  let receipt = ReceiptGate()
  let store = MemoryCredentials(token: expiredToken())
  let session = ChatGPTAccountSession(profile: .codexSubscription, store: store,
    transport: GatedTransport(receipt: receipt))
  let refresh = Task { try await session.access(forceRefresh: true) }
  await receipt.entered.wait()
  let logout = Task { try await session.signOut() }
  await receipt.cancelled.wait()
  _ = try await session.status() // actor barrier: cancellation admission has run
  #expect(store.deletions == 0, "Credential deletion must follow the owned producer receipt")
  await receipt.release.open()
  try await logout.value
  _ = await refresh.result
  #expect(store.deletions == 1)
  #expect(try store.load() == nil)
}

@Test func concurrentSignOutsShareCleanup() async throws {
  let receipt = ReceiptGate()
  let store = MemoryCredentials(token: expiredToken())
  let session = ChatGPTAccountSession(profile: .codexSubscription, store: store,
    transport: GatedTransport(receipt: receipt))
  let refresh = Task { try await session.access(forceRefresh: true) }
  await receipt.entered.wait()
  let first = Task { try await session.signOut() }
  await receipt.cancelled.wait()
  let second = Task { try await session.signOut() }
  await receipt.release.open()
  try await first.value
  try await second.value
  _ = await refresh.result
  #expect(store.deletions == 1, "Repeated sign-out must not repeat a completed deletion")
}

@Test func cancelledAccessDoesNotStartRefresh() async throws {
  let receipt = ReceiptGate()
  let gate = Signal()
  let store = MemoryCredentials(token: expiredToken())
  let session = ChatGPTAccountSession(profile: .codexSubscription, store: store,
    transport: GatedTransport(receipt: receipt))
  let task = Task {
    await gate.wait()
    return try await session.access(forceRefresh: true)
  }
  task.cancel()
  await gate.open()
  await receipt.release.open()
  _ = await task.result
  #expect(receipt.calls == 0)
}

@Test func connectionFailuresRemainTransportFailuresWithoutRequestDetails() {
  for code in [NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed, NSURLErrorCannotConnectToHost,
               NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut] {
    let failure = chatGPTTaskFailure(NSError(domain: NSURLErrorDomain, code: code,
                                            userInfo: [NSLocalizedDescriptionKey: "private request"]))
    #expect(failure as? ChatGPTFailure == ChatGPTFailure(.transportFailure))
  }
  #expect(chatGPTTaskFailure(URLError(.cancelled)) is CancellationError)
  #expect(chatGPTTaskFailure(URLError(.badServerResponse)) as? ChatGPTTransportError == .invalidResponse)
}
