import SwiftUI
import RunoUI
import LanguageModelCore
import LanguageModelRuntime
#if os(iOS)
import SafariServices
import OSLog
#endif

struct AgentUIConnectionsView: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    @Environment(\.agentUIStyle) private var style
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var models: [ModelDescriptor] = []
    @State private var loadingModels = false
    @State private var modelError: String?

    private var catalogProviderID: String? {
        guard let provider = controller.currentProvider, provider.id != "apple.foundation-models",
              !controller.availableLocalModels.contains(where: { $0.providerID == provider.id }),
              controller.providerAvailability[provider.id] == .available else { return nil }
        return provider.id
    }
    private var choosingDisabled: Bool {
        controller.isBusy || controller.isConnecting || controller.isOpening || controller.isUpdatingTools || controller.needsOutcomeCheck
    }

    var body: some View {
        List {
            Section(l("온디바이스")) {
                if let ready = controller.providers.first(where: { $0.kind == .onDevice && controller.providerAvailability[$0.id] == .available }) {
                    providerRow(ready)
                } else {
                    Text(l("준비된 기기 모델이 없어요")).foregroundStyle(.secondary)
                }
                DisclosureGroup(l("모델 관리")) {
                    ForEach(controller.availableLocalModels) { model in
                        AgentUILocalModelRow(controller: controller, model: model, onReady: { dismiss() })
                    }
                    ForEach(controller.providers.filter { provider in
                        provider.kind == .onDevice && !controller.availableLocalModels.contains { $0.providerID == provider.id }
                    }) { provider in providerRow(provider) }
                }
            }
            if controller.providers.contains(where: { $0.kind == .remote }) {
                Section(l("온라인 AI")) {
                    ForEach(controller.providers.filter { $0.kind == .remote }) { provider in providerRow(provider) }
                }
            }
            if controller.providers.isEmpty { ContentUnavailableView(l("연결된 AI가 없어요"), systemImage: "cpu") }
            if let error = controller.localModelError {
                Section {
                    WorkspaceFeedback(error: error, notice: nil)
                    Button(l("다시 확인")) { Task { await controller.refreshLocalModels() } }
                }
            }
            if let id = catalogProviderID {
                Section {
                  DisclosureGroup(l("고급 모델 설정")) {
                    if loadingModels { ProgressView(l("모델 확인 중")) }
                    ForEach(models, id: \.id) { model in
                        if models.count == 1 {
                            Text(model.displayName ?? model.id).font(style.body)
                        } else {
                            Button { choose(providerID: id, modelID: model.id) } label: {
                                HStack {
                                    Text(model.displayName ?? model.id).foregroundStyle(.primary)
                                    Spacer(minLength: 8)
                                    if controller.definition?.provider.modelID == model.id { Image(systemName: "checkmark") }
                                }.frame(minHeight: 36)
                            }.disabled(choosingDisabled).accessibilityIdentifier("runo.model.\(model.id)")
                        }
                    }
                    if let modelError {
                        WorkspaceFeedback(error: modelError, notice: nil)
                        Button(l("다시 확인")) { Task { await loadModels(providerID: id) } }.disabled(loadingModels)
                    } else if !loadingModels && models.isEmpty {
                        Text(l("제공된 모델 목록이 없어요.")).foregroundStyle(.secondary)
                    }
                }
                  }
            }
            if let error = controller.connectionError ?? controller.settingsError {
                Section { WorkspaceFeedback(error: error, notice: nil) }
            }
        }
        .scrollContentBackground(.hidden)
        .task { await controller.refreshLocalModels() }
        .task(id: catalogProviderID) {
            models = []; modelError = nil; loadingModels = false
            if let id = catalogProviderID { await loadModels(providerID: id) }
        }
    }

    @ViewBuilder private func providerRow(_ provider: ModelProviderDescriptor) -> some View {
        if controller.providerAvailability[provider.id] == .available, controller.currentProvider?.id != provider.id {
            Button { choose(providerID: provider.id) } label: { providerLabel(provider) }
                .disabled(choosingDisabled).accessibilityIdentifier("runo.provider.\(provider.id)")
        } else {
            NavigationLink {
                AgentUIProviderView(controller: controller, provider: provider, onReady: { dismiss() })
            } label: { providerLabel(provider) }.accessibilityIdentifier("runo.provider.\(provider.id)")
        }
    }

    private func providerLabel(_ provider: ModelProviderDescriptor) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(l(provider.kind == .onDevice ? "온디바이스" : provider.displayName)).font(style.headline).foregroundStyle(.primary)
                    if controller.currentProvider?.id == provider.id { Image(systemName: "checkmark").accessibilityLabel(l("선택된 AI")) }
                }
                Text(l(provider.kind == .remote ? "대화·첨부 자료·지침·기억 외부 전송" : "이 기기에서 처리"))
                    .font(style.caption).foregroundStyle(.secondary)
                Text(l(AgentUIReadiness.text(controller.providerAvailability[provider.id], providerID: provider.id)))
                    .font(style.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 8)
        } icon: { Image(systemName: provider.kind == .remote ? "cloud" : "cpu") }
    }

    private func choose(providerID: String, modelID: String? = nil) {
        do {
            let selection = try ModelProviderSelection(providerID: providerID, modelID: modelID)
            Task {
                if await controller.useProvider(selection, openURL: { url in
                    await withCheckedContinuation { c in openURL(url) { c.resume(returning: $0) } }
                }) { dismiss() }
            }
        } catch { controller.reportSettingsError(error) }
    }

    private func loadModels(providerID: String) async {
        loadingModels = true; modelError = nil
        do {
            let result = try await controller.manager.modelCatalog(providerID: providerID)
            guard !Task.isCancelled, catalogProviderID == providerID else { return }
            models = result
        } catch {
            guard !Task.isCancelled, catalogProviderID == providerID else { return }
            modelError = error.localizedDescription
        }
        loadingModels = false
    }
}

private struct AgentUIProviderView: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    let provider: ModelProviderDescriptor
    let onReady: () -> Void
    @Environment(\.agentUIStyle) private var style
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                AgentUIConnectionDetails(controller: controller, provider: provider)
                if controller.currentProvider?.id == provider.id, controller.providerActions[provider.id]?.disconnect != nil {
                    Button(l("계정 연결 해제"), role: .destructive) { Task { await controller.disconnect(providerID: provider.id) } }
                        .buttonStyle(WorkspaceSecondaryStyle()).disabled(controller.isBusy || controller.isConnecting || controller.needsOutcomeCheck)
                        .accessibilityIdentifier("runo.disconnect")
                }
            }.padding(24).frame(maxWidth: style.maximumWidth).frame(maxWidth: .infinity)
        }
        .navigationTitle(provider.displayName).navigationBarTitleDisplayModeIfAvailable()
        .safeAreaInset(edge: .bottom) {
            AgentUIConnectionAction(controller: controller, provider: provider, chooseAnother: { dismiss() }, onReady: onReady)
                .padding(20).frame(maxWidth: style.maximumWidth).frame(maxWidth: .infinity)
                .background(WorkspacePalette(scheme, style: style).canvas)
        }
    }
}

struct AgentUIConnectionDetails: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    let provider: ModelProviderDescriptor
    @Environment(\.agentUIStyle) private var style
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let availability = controller.providerAvailability[provider.id]
        VStack(alignment: .leading, spacing: 20) {
            WorkspaceReadinessDiagram(remote: provider.kind == .remote, availability: availability,
                                     busy: (controller.isConnecting && controller.connectionProviderID == provider.id)
                                        || AgentUIReadiness.isPreparing(availability, providerID: provider.id), providerID: provider.id)
            Text(title).font(style.title.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            if provider.kind == .remote {
                Text(controller.providerActions[provider.id]?.disclosureRecipient.map { l("provider.server_disclosure", $0) }
                     ?? l("provider.disclosure", provider.displayName))
                    .font(style.body).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("runo.remoteDisclosure")
            } else {
                Text(l("이 기기의 모델로 처리해요. 대화는 외부 서비스로 보내지 않아요.")).font(style.body)
            }
            if case .unavailable(let reason) = availability {
                Text(l(AgentUIReadiness.description(reason, providerID: provider.id))).font(style.subheadline)
                    .foregroundStyle(WorkspacePalette(scheme, style: style).secondary).textSelection(.enabled)
            }
            if let error = controller.providerErrors[provider.id] {
                WorkspaceFeedback(error: error, notice: nil)
            }
        }
    }

    private var title: String {
        if controller.isConnecting && controller.connectionProviderID == provider.id {
            return controller.isDisconnecting ? l("계정 연결을 정리하고 있어요") : l("provider.preparing", provider.displayName)
        }
        if let title = controller.providerActions[provider.id]?.prepareTitle, controller.providerAvailability[provider.id] != .available { return l(title) }
        switch controller.providerAvailability[provider.id] {
        case .available: return l("provider.ready", provider.displayName)
        case .authenticationRequired: return l("provider.connect_title", provider.displayName)
        case .unavailable:
            return AgentUIReadiness.isPreparing(controller.providerAvailability[provider.id], providerID: provider.id)
                ? l("기기에서 모델을 준비하고 있어요") : l("이 모델을 사용할 수 없어요")
        case nil: return l("모델 상태를 확인해 주세요")
        }
    }
}

struct AgentUIConnectionAction: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    let provider: ModelProviderDescriptor
    var continuesRequest = false
    var chooseAnother: (() -> Void)?
    var onReady: (() -> Void)?
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @State private var browser: AuthenticationBrowser?
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if controller.isConnecting && controller.connectionProviderID == provider.id {
                HStack {
                    ProgressView(l(controller.isDisconnecting ? "연결 정리 중" : "연결 확인 중"))
                    Spacer(minLength: 8)
                    if !controller.isDisconnecting {
                        Button(l("취소")) {
                            let id = controller.connectionAttemptID
                            Task { await controller.cancelPreparation(providerID: provider.id, attemptID: id) }
                        }.buttonStyle(WorkspaceSecondaryStyle()).accessibilityIdentifier("runo.cancelConnection")
                    }
                }.frame(minHeight: 50).accessibilityIdentifier("runo.connecting")
            } else if controller.currentProvider?.id == provider.id, controller.providerAvailability[provider.id] == .available {
                Label(l("사용 중"), systemImage: "checkmark.circle").frame(minHeight: 44).accessibilityIdentifier("runo.connected")
            } else if controller.providerAvailability[provider.id] == .available || controller.providerActions[provider.id] != nil {
                Button(actionTitle) { connect() }.buttonStyle(WorkspacePrimaryStyle())
                    .disabled(controller.isBusy || controller.isConnecting || controller.isOpening || controller.isUpdatingTools || controller.needsOutcomeCheck)
                    .accessibilityIdentifier("runo.connect")
            } else if AgentUIReadiness.isUnsupported(controller.providerAvailability[provider.id], providerID: provider.id), let chooseAnother {
                Button(l("다른 모델 선택"), action: chooseAnother).buttonStyle(WorkspacePrimaryStyle())
            } else {
                Button(l("준비 상태 다시 확인")) { Task { await controller.open() } }.buttonStyle(WorkspacePrimaryStyle())
                    .disabled(controller.isOpening || controller.isBusy || controller.isConnecting)
                    .accessibilityIdentifier("runo.recheck")
            }
            if let error = controller.connectionError { WorkspaceFeedback(error: error, notice: nil) }
        }
        #if os(iOS)
        .background {
            AuthenticationSafari(session: browser) { previous in
                if browser?.id == previous.id { browser = nil }
                Task { await controller.cancelPreparation(providerID: previous.providerID, attemptID: previous.id) }
            }.frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .onChange(of: controller.isConnecting) { _, active in if !active { browser = nil } }
        #endif
    }

    private var actionTitle: String {
        if let title = controller.providerActions[provider.id]?.prepareTitle, controller.providerAvailability[provider.id] != .available { return l(title) }
        let ready = controller.providerAvailability[provider.id] == .available
        let sendsRequest = continuesRequest && !controller.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if ready { return l(sendsRequest ? "이 모델로 보내기" : "이 모델 사용") }
        return sendsRequest ? l("연결하고 보내기") : l("provider.connect", provider.displayName)
    }

    private func connect() {
        do {
            let selection = try ModelProviderSelection(providerID: provider.id)
            Task {
                if await controller.useProvider(selection, continueRequest: continuesRequest, openURL: { url in
                #if os(iOS)
                if ["https", "http"].contains(url.scheme?.lowercased() ?? ""), let attempt = controller.connectionAttemptID {
                    browser = AuthenticationBrowser(id: attempt, url: url, providerID: provider.id)
                    return true
                }
                #endif
                return await withCheckedContinuation { continuation in openURL(url) { continuation.resume(returning: $0) } }
                }) { onReady?() }
            }
        } catch { controller.reportSettingsError(error) }
    }
}

enum AgentUIReadiness {
    static func text(_ availability: ModelProviderAvailability?, providerID: String? = nil) -> String {
        switch availability {
        case .available: "사용 가능"
        case .authenticationRequired: providerID?.hasPrefix("lino.") == true ? "전송 동의 필요" : "계정 연결 필요"
        case .unavailable: isPreparing(availability, providerID: providerID) ? "모델 준비 중" : "사용 불가"
        case nil: "상태 확인 필요"
        }
    }
    static func isPreparing(_ availability: ModelProviderAvailability?, providerID: String?) -> Bool {
        providerID == "apple.foundation-models" && availability == .unavailable("Apple Foundation Models is not ready.")
    }
    static func isUnsupported(_ availability: ModelProviderAvailability?, providerID: String?) -> Bool {
        providerID == "apple.foundation-models" && availability == .unavailable("This device is not eligible for Apple Foundation Models.")
    }
    static func description(_ reason: String, providerID: String) -> String {
        guard providerID == "apple.foundation-models" else { return reason }
        switch reason {
        case "Apple Foundation Models is not ready.": return "모델 준비는 운영체제가 관리해요. 잠시 후 상태를 다시 확인해 주세요."
        case "Apple Intelligence is not enabled.": return "기기 설정에서 Apple Intelligence를 켜 주세요."
        case "This device is not eligible for Apple Foundation Models.": return "이 기기에서는 Apple 모델을 지원하지 않아요. 다른 AI를 선택할 수 있어요."
        default: return reason
        }
    }
    static func symbol(_ availability: ModelProviderAvailability?) -> String {
        switch availability {
        case .available: "checkmark.circle"
        case .authenticationRequired: "person.crop.circle.badge.exclamationmark"
        case .unavailable: "exclamationmark.circle"
        case nil: "questionmark.circle"
        }
    }
}

#if os(iOS)
private struct AuthenticationBrowser: Identifiable {
    let id: UUID
    let url: URL
    let providerID: String
}

private struct AuthenticationSafari: UIViewControllerRepresentable {
    let session: AuthenticationBrowser?
    let onClose: (AuthenticationBrowser) -> Void
    func makeUIViewController(context: Context) -> Presenter { Presenter(onClose: onClose) }
    func updateUIViewController(_ controller: Presenter, context: Context) { controller.update(session) }
    static func dismantleUIViewController(_ controller: Presenter, coordinator: ()) { controller.close() }

    @MainActor final class Presenter: UIViewController, SFSafariViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
        private let logger = Logger(subsystem: "RunoUIIntegration", category: "Authentication")
        private var desired: AuthenticationBrowser?
        private var active: AuthenticationBrowser?
        private var safari: SFSafariViewController?
        private let onClose: (AuthenticationBrowser) -> Void
        init(onClose: @escaping (AuthenticationBrowser) -> Void) {
            self.onClose = onClose
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { nil }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); reconcile() }
        func update(_ value: AuthenticationBrowser?) { desired = value; reconcile() }
        private func reconcile() {
            if desired == nil { if safari != nil { close() }; return }
            guard let window = viewIfLoaded?.window, safari == nil, let desired,
                  var host = window.rootViewController else { return }
            // The zero-size representable is an anchor, never the modal host.
            // Present through this window's visible controller so UIKit owns
            // full-screen geometry, touch delivery and accessibility correctly.
            while let presented = host.presentedViewController { host = presented }
            guard !host.isBeingDismissed else { return }
            let browser = SFSafariViewController(url: desired.url)
            browser.delegate = self
            browser.dismissButtonStyle = .cancel
            browser.modalPresentationStyle = .fullScreen
            active = desired; safari = browser
            logger.info("Presenting authentication browser")
            host.present(browser, animated: true)
            browser.presentationController?.delegate = self
        }
        func close(notifyUser: Bool = false) {
            logger.info("Closing authentication browser")
            let controller = safari
            finish(notifyUser: notifyUser)
            controller?.dismiss(animated: true)
        }
        private func finish(notifyUser: Bool) {
            guard let previous = active else { return }
            active = nil; safari = nil; desired = nil
            // Readiness can remove onboarding while Account/selection finishes.
            // Programmatic removal is not the user's cancellation of that work.
            if notifyUser { onClose(previous) }
        }
        @objc nonisolated func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            let identity = ObjectIdentifier(controller)
            Task { @MainActor [weak self] in
                guard let self, self.safari.map(ObjectIdentifier.init) == identity else { return }
                self.logger.info("Authentication browser cancel delegate received")
                self.close(notifyUser: true)
            }
        }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { finish(notifyUser: true) }
    }
}
#endif
