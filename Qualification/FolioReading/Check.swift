#if os(iOS) && !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
import FolioKnowledge
import FolioKnowledgeApple
import FolioReadingAgent
import Foundation
import SafariServices
import SwiftUI

@main
struct CheckApp: App {
  var body: some Scene { WindowGroup { Check() } }
}

private struct Browser: UIViewControllerRepresentable {
  let url: URL
  func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
  func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}

struct Check: View {
  struct Login: Identifiable { let id: URL }
  @State private var browser: Login?
  @State private var pending: Task<Void, Never>?
  @State private var status = "합성 자료 확인 중"
  @State private var evidence: WikiKnowledgeEvidence?
  @State private var workspace: WikiWorkspace?
  @State private var models: [(id: String, name: String)] = []
  @State private var selected = ""
  @State private var known = false
  @State private var offeredLogin = false
  @State private var reply: ReadingProposal?
  @AppStorage("poolSubmissionStarted") private var sent = false
  @State private var agent = FolioReadingAgent()
  private let question = "토요일 비회원의 13시와 15시 입장 가능 여부를 순서대로 판정해 줘. 각 시각 뒤에 가능 또는 불가를 표시하고 이유를 한 문장으로 써 줘."
  private let root = URL.documentsDirectory.appendingPathComponent("Synthetic")
  private let state = URL.applicationSupportDirectory.appendingPathComponent("SyntheticState")

  var body: some View {
    NavigationStack {
      List {
        Section("검증 상태") {
          Text(status)
          if pending != nil { ProgressView() }
        }
        if let evidence, let workspace {
          Section("합성 원문 · 1개") { Text(verbatim: evidence.text) }
          Section("질문") { Text(question) }
          if let reply {
            Section("답변 · 원문과 대조하세요") { Text(verbatim: reply.statement) }
          } else if !sent {
            Section {
              if selected.isEmpty {
                Button("기존 ChatGPT 연결 사용") {
                  run {
                    try await connect()
                  }
                }.disabled(!known)
              } else {
                Picker("구독 모델", selection: $selected) {
                  ForEach(models, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
                }
                Button("합성 질문 1회 전송") {
                  run { try await submit(evidence, workspace) }
                }
              }
            } footer: {
              Text("전송할 때만 위 구절과 질문을 OpenAI에 보냅니다. 구독 한도가 사용될 수 있습니다. 자동 재전송과 답변 저장은 없습니다.")
            }
          }
        }
      }
      .disabled(pending != nil)
      .navigationTitle("Folio Check")
      .sheet(item: $browser, onDismiss: { if selected.isEmpty { pending?.cancel() } }) { Browser(url: $0.id) }
      .task {
        do { try await prepare() }
        catch { mark("setup_failure", "합성 자료 검사 실패") }
      }
    }
  }

  private func connect() async throws {
    guard try await agent.hasRegistration() else { throw ReadingFailure.signIn }
    mark("login", "기존 구독 계정을 확인합니다.")
    let catalog = try await agent.connect(allowRegistration: false) { browser = Login(id: $0) }
    try Task.checkCancellation()
    models = catalog.models
    selected = catalog.models.first?.id ?? ""
    mark("connected", "구독 모델 목록을 확인했습니다.")
  }

  private func submit(_ evidence: WikiKnowledgeEvidence, _ workspace: WikiWorkspace) async throws {
    guard !sent, !selected.isEmpty else { return }
    try Task.checkCancellation()
    sent = true
    let choice = selected
    mark("sending", "답변과 인용문을 확인 중입니다.")
    let value = try await agent.ask(question: question, evidence: [(evidence.id, evidence.text)],
      route: .chatGPT(modelID: choice)) {
      try Task.checkCancellation()
      return try await workspace.readKnowledgeEvidence([evidence])
    }
    guard value.indices == [0], value.producer == "chatgpt.subscription/" + choice else { throw ReadingFailure.malformed }
    reply = value
    let compact = value.statement.filter { !$0.isWhitespace && !":,·()：*-".contains($0) }
    let correct = compact.contains("13시불가") && compact.contains("15시가능")
      && !compact.contains("13시가능") && !compact.contains("15시불가")
    mark(correct ? "verified" : "review", correct
      ? "시간별 판정과 직접 인용 일치 · 기존 연결 유지"
      : "인용 일치 · 시간별 표현은 직접 검토해 주세요. 기존 연결을 유지합니다.")
  }

  private func mark(_ code: String, _ text: String) {
    status = text
    // Only test stages leave the device. Never serialize credentials, source text, URLs or replies.
    try? Data(code.utf8).write(to: URL.documentsDirectory.appendingPathComponent("stage.txt"), options: .atomic)
  }

  private func run(_ work: @escaping @MainActor () async throws -> Void) {
    guard pending == nil else { return }
    pending = Task { @MainActor in
      defer { pending = nil; browser = nil }
      do { try await work() }
      catch {
        known = (try? await agent.hasRegistration()) ?? known
        let message = (error as? any LocalizedError)?.errorDescription ?? "연결을 확인해 주세요."
        let issue = message.split(separator: ":").first.map(String.init) ?? ""
        let codes = ["callback","grant","permission","credential","identity","changedAccount","invalidConfiguration","modelUnavailable","authorizationExpired","credentialStorageFailed",
          "authorizationFailed","tokenRefreshFailed","tokenRefreshUnavailable","transportFailure","malformedResponse","serviceRejected","rateLimited","signInRequired"]
        let code = codes.contains(issue) ? issue : "failed"
        mark((sent ? "send_" : "login_") + code, Task.isCancelled ? "로그인을 취소했습니다." : message)
      }
    }
  }

  private func prepare() async throws {
    guard workspace == nil else { return }
    let file = root.appendingPathComponent("notes/pool.md")
    if !FileManager.default.fileExists(atPath: root.path) {
      try WikiWorkspace.create(at: root, name: "합성 자료")
      try Data("---\nid: pool\n---\n# 안내\n토요일 수영장은 14시 전에는 회원만 입장할 수 있고, 14시부터는 비회원도 입장할 수 있다.\n".utf8).write(to: file)
      try Data("---\nid: other\n---\n# 다른 시설\n일요일 휴관.\n".utf8).write(to: root.appendingPathComponent("notes/other.md"))
    }
    let opened = try WikiWorkspace(root: root, localStateDirectory: state)
    let result = try await WikiKnowledgeQuery(workspace: opened).lookup("수영장")
    guard let quote = result.answer.evidence.first(where: { $0.source.documentID == "pool" && $0.text.contains("14시") }),
      try await opened.readKnowledgeEvidence(quote) == quote.text else { throw WikiError.changedSource }
    guard !sent else {
      workspace = opened
      evidence = quote
      known = try await agent.hasRegistration()
      status = "이미 전송을 시작한 질문입니다. 다시 보내지 않습니다."
      return
    }
    known = try await agent.hasRegistration()
    if !known {
      // Exercise the normal reconnect path without granting permission to register.
      do {
        _ = try await agent.connect { _ in offeredLogin = true }
        throw ReadingFailure.malformed
      } catch ReadingFailure.signIn {
        guard !offeredLogin, try await !agent.hasRegistration() else { throw ReadingFailure.malformed }
      }
    }
    workspace = opened
    evidence = quote
    mark(known ? "registered" : "no_saved_registration", known
      ? "저장된 앱 ID로 연결합니다."
      : "기존 등록을 찾을 수 없습니다. 새 연결은 만들지 않았습니다.")
  }
}
#endif
