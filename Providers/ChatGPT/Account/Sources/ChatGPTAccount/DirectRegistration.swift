import Foundation

/// Registration for an open-source client. Never uses the Codex client's identity.
struct DirectRegistration: Sendable {
  static let resource = "https://api.openai.com/v1"
  static let tokenEndpoint = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
  static let modelsEndpoint = URL(string: resource + "/models")!
  static let responsesEndpoint = URL(string: resource + "/responses")!
  static let entry = "dynamic_agent_client"
  let host: UUID
  let app: String
  let client: String?
  var hint: String? = nil
  let nonce = UUID().uuidString
  var hostURI: String { "urn:uuid:" + host.uuidString.lowercased() }

  var query: [URLQueryItem] {
    var fields = [
      "client_id": client ?? Self.entry, "ext_agent_host_id": hostURI,
      "nonce": nonce, "resource": Self.resource,
      "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
    ]
    if client == nil { fields["agent_name_hint"] = app }
    if client != nil, let hint { fields["id_token_hint"] = hint }
    return fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
  }

  func exchange(_ callback: URL, pending: ChatGPTWebAuthorization) throws -> (String, Data) {
    let failure = ChatGPTFailure(.authorizationFailed)
    guard var url = URLComponents(url: callback, resolvingAgainstBaseURL: false),
      let query = url.queryItems, Date() < pending.expiresAt else { throw failure }
    url.query = nil
    guard url.url == pending.redirectURI, Set(query.map(\.name)).count == query.count else { throw failure }
    let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
    guard fields["state"] == pending.state, fields["error"] == nil,
      let code = fields["code"], !code.isEmpty,
      let issued = fields["client_id"] ?? client, ChatGPTValidation.tokenLike(issued, maxBytes: 512), issued != Self.entry,
      client == nil || client == issued else { throw failure }
    let values = ["client_id": issued, "code": code, "code_verifier": pending.verifier,
      "grant_type": "authorization_code", "redirect_uri": pending.redirectURI.absoluteString,
      "resource": Self.resource]
    let body = try values.sorted { $0.key < $1.key }.map { try $0.key + "=" + $0.value.formEncoded() }
    return (issued, Data(body.joined(separator: "&").utf8))
  }
}

#if canImport(Security) && canImport(Network) && canImport(CryptoKit)
import Security

/// Stable diagnostics only. Never include the redirect, codes, tokens or returned payload.
public enum DirectSignInIssue: String, LocalizedError, Sendable {
  case callback, grant, permission, credential, identity, changedAccount
  public var errorDescription: String? {
    switch self {
    case .callback: "callback: 로그인 응답을 확인할 수 없습니다. 이 앱에서 다시 로그인해 주세요."
    case .grant: "grant: 구독 인증 응답의 형식을 확인할 수 없습니다."
    case .permission: "permission: ChatGPT 구독 사용 권한이 필요합니다."
    case .credential: "credential: 구독 인증의 유효 기간이나 형식을 확인할 수 없습니다."
    case .identity: "identity: 로그인 서명 또는 이 앱에 발급된 계정 정보를 확인할 수 없습니다."
    case .changedAccount: "changedAccount: 연결된 계정과 다릅니다. 기존 연결을 해제한 뒤 다시 시도하세요."
    }
  }
}

#endif

/// One protected registration per host-selected account slot. Signing out clears
/// renewable credentials but preserves the host, issued client and verified subject.
#if canImport(Security) && canImport(Network) && canImport(CryptoKit)
struct DirectFlow: Sendable {
  struct Mapping: Codable {
    let host: UUID
    var client: String?
    var subject: String?
  }

  let app: String
  let read: @Sendable () throws -> Mapping?
  let write: @Sendable (Mapping) throws -> Void

  init(app: String, namespace: String) throws {
    let store = try ChatGPTKeychainStore(localNamespace: namespace, account: "direct.registration")
    self.init(app: app, read: {
      if let data = try store.read() { return try JSONDecoder().decode(Mapping.self, from: data) }
      guard Bundle.main.bundleIdentifier == namespace,
        let data = try ChatGPTKeychainStore.priorRegistration(app: app) else { return nil }
      return try Self.priorMapping(data, host: UserDefaults.standard.string(forKey: app + ".ChatGPT.host"))
    },
      write: { try store.write(JSONEncoder().encode($0)) })
  }

  init(app: String, read: @escaping @Sendable () throws -> Mapping?,
    write: @escaping @Sendable (Mapping) throws -> Void) {
    self.app = app
    self.read = read
    self.write = write
  }

  static func priorMapping(_ data: Data, host: String?) throws -> Mapping {
    struct Prior: Decodable { let client, subject: String }
    guard let host, let id = UUID(uuidString: String(host.trimmingPrefix("urn:uuid:"))),
      let prior = try? JSONDecoder().decode(Prior.self, from: data),
      prior.client != DirectRegistration.entry, ChatGPTValidation.tokenLike(prior.client, maxBytes: 512),
      ChatGPTClaims.validAccountID(prior.subject) else { throw ChatGPTFailure(.credentialStorageFailed) }
    return Mapping(host: id, client: prior.client, subject: prior.subject)
  }

  func start(previous: ChatGPTTokenSet?, allowRegistration: Bool = true) throws -> DirectRegistration {
    var saved = try read()
    if !allowRegistration && saved?.client == nil { throw ChatGPTFailure(.signInRequired) }
    if saved == nil {
      guard previous == nil else { throw ChatGPTFailure(.credentialStorageFailed) }
      let prior = UserDefaults.standard.string(forKey: app + ".ChatGPT.host")
        .flatMap { UUID(uuidString: String($0.trimmingPrefix("urn:uuid:"))) }
      let initial = Mapping(host: prior ?? UUID())
      try write(initial)
      saved = initial
    }
    guard let saved, previous == nil || (saved.client != nil && saved.subject == previous?.account.accountID)
    else { throw ChatGPTFailure(.credentialStorageFailed) }
    return DirectRegistration(host: saved.host, app: app, client: saved.client, hint: previous?.idToken)
  }

  func accept(_ callback: URL, pending: ChatGPTWebAuthorization, registration: DirectRegistration) throws -> Data {
    guard let (client, data) = try? registration.exchange(callback, pending: pending),
      var saved = try read(), saved.host == registration.host, saved.client == registration.client
    else { throw DirectSignInIssue.callback }
    saved.client = client
    try write(saved)
    return data
  }

  private func form(_ fields: [String: String]) throws -> Data {
    let pairs = try fields.sorted { $0.key < $1.key }.map { try $0.key + "=" + $0.value.formEncoded() }
    return Data(pairs.joined(separator: "&").utf8)
  }

  func rotation(_ previous: ChatGPTTokenSet, revoke: Bool = false) throws -> Data {
    guard let saved = try read(), let client = saved.client, saved.subject == previous.account.accountID
    else { throw ChatGPTFailure(.credentialStorageFailed) }
    if revoke {
      return try form(["client_id": client, "token": previous.refreshToken, "token_type_hint": "refresh_token"])
    }
    return try form(["client_id": client, "grant_type": "refresh_token",
      "refresh_token": previous.refreshToken, "resource": DirectRegistration.resource])
  }

  func credentials(_ data: Data, previous: ChatGPTTokenSet?, loginID: UUID, nonce: String?,
    transport: any ChatGPTTransport) async throws -> ChatGPTTokenSet {
    struct Grant: Decodable {
      let access_token: String
      let id_token, refresh_token, scope: String?
      let expires_in: Int
    }
    guard let grant = try? JSONDecoder().decode(Grant.self, from: data), var saved = try read(),
      let client = saved.client, let refresh = grant.refresh_token ?? previous?.refreshToken,
      let id = grant.id_token ?? previous?.idToken else { throw DirectSignInIssue.grant }
    guard grant.scope?.split(separator: " ").contains("chatgpt.tokens.use.direct") ?? (previous != nil)
    else { throw DirectSignInIssue.permission }
    guard (ChatGPTCredentialLimits.minimumExpiresInSeconds...ChatGPTCredentialLimits.maximumExpiresInSeconds)
      .contains(Double(grant.expires_in)) else { throw DirectSignInIssue.credential }
    let account: ChatGPTAccount
    if let previous, grant.id_token == nil {
      account = previous.account
    } else {
      let keys = try await ChatGPTAccountSession.send(
        URLRequest(url: URL(string: "https://auth.openai.com/.well-known/jwks.json")!), transport: transport)
      guard keys.statusCode == 200, let identity = try? DirectIdentity.verify(id, keys: keys.body,
        client: client, nonce: nonce) else { throw DirectSignInIssue.identity }
      guard saved.subject == nil || saved.subject == identity.sub else { throw DirectSignInIssue.changedAccount }
      account = ChatGPTAccount(accountID: identity.sub, plan: nil, email: identity.email)
    }
    let token = ChatGPTTokenSet(accessToken: grant.access_token, refreshToken: refresh, idToken: id,
      expiresAt: Date().addingTimeInterval(Double(grant.expires_in)), account: account, loginID: loginID)
    try token.validate()
    try Task.checkCancellation()
    guard let current = try read(), current.host == saved.host, current.client == client,
      current.subject == saved.subject else { throw DirectSignInIssue.changedAccount }
    if saved.subject == nil {
      saved.subject = account.accountID
      try write(saved)
    }
    return token
  }
}
#endif
