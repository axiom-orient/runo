import SwiftUI
import RunoUI
import LanguageModelCore
import LanguageModelRuntime
#if os(iOS)
import SafariServices
import Observation
#endif

struct AgentUIConnectionsView: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    @Environment(\.agentUIStyle) private var style
    @Environment(\.dismiss) private var dismiss
    var authentication = AgentUIProviderAuthentication()
    @State private var models: [ModelDescriptor] = []
    @State private var loadingModels = false
    @State private var modelError: String?

    private var catalogProviderID: String? {
        guard let provider = controller.currentProvider, controller.providerPresentation[provider.id]?.showsModelPicker != false,
              !controller.availableLocalModels.contains(where: { $0.providerID == provider.id }),
              controller.displayedAvailability(for: provider.id) == .available else { return nil }
        return provider.id
    }
    private var choosingDisabled: Bool {
        controller.isBusy || controller.isConnecting || controller.isOpening || controller.isUpdatingTools || controller.needsOutcomeCheck
    }

    var body: some View {
        List {
            Section(l("온디바이스")) {
                if let ready = controller.providers.first(where: { $0.kind == .onDevice && controller.displayedAvailability(for: $0.id) == .available }) {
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
                                    if controller.activeModelID == model.id { Image(systemName: "checkmark") }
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
        .background { authentication.presenter(for: controller) }
        .task { await controller.refreshLocalModels() }
        .task(id: catalogProviderID) {
            models = []; modelError = nil; loadingModels = false
            if let id = catalogProviderID { await loadModels(providerID: id) }
        }
    }

    @ViewBuilder private func providerRow(_ provider: ModelProviderDescriptor) -> some View {
        if controller.displayedAvailability(for: provider.id) == .available, controller.currentProvider?.id != provider.id {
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
                Text(l(controller.readinessText(for: provider.id)))
                    .font(style.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 8)
        } icon: { Image(systemName: provider.kind == .remote ? "cloud" : "cpu") }
    }

    private func choose(providerID: String, modelID: String? = nil) {
        do {
            let selection = try ModelProviderSelection(providerID: providerID, modelID: modelID)
            Task {
                if await controller.useProvider(selection, openURL: { url in
                    await authentication.open(url, for: providerID, controller: controller)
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
        let availability = controller.displayedAvailability(for: provider.id)
        VStack(alignment: .leading, spacing: 20) {
            WorkspaceReadinessDiagram(remote: provider.kind == .remote, availability: availability,
                                     busy: (controller.isConnecting && controller.connectionProviderID == provider.id)
                                        || controller.isPreparing(provider.id),
                                     status: controller.readinessText(for: provider.id))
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
                Text(l(controller.providerPresentation[provider.id]?.explanations[reason] ?? reason)).font(style.subheadline)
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
        if let title = controller.providerActions[provider.id]?.prepareTitle, controller.displayedAvailability(for: provider.id) != .available { return l(title) }
        switch controller.displayedAvailability(for: provider.id) {
        case .available: return l("provider.ready", provider.displayName)
        case .authenticationRequired: return l("provider.connect_title", provider.displayName)
        case .unavailable:
            return controller.isPreparing(provider.id)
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
    var authentication = AgentUIProviderAuthentication()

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
            } else if controller.currentProvider?.id == provider.id, controller.displayedAvailability(for: provider.id) == .available {
                Label(l("사용 중"), systemImage: "checkmark.circle").frame(minHeight: 44).accessibilityIdentifier("runo.connected")
            } else if controller.displayedAvailability(for: provider.id) == .available || controller.providerActions[provider.id] != nil {
                Button(actionTitle) { connect() }.buttonStyle(WorkspacePrimaryStyle())
                    .disabled(controller.isBusy || controller.isConnecting || controller.isOpening || controller.isUpdatingTools || controller.needsOutcomeCheck)
                    .accessibilityIdentifier("runo.connect")
            } else if controller.isUnsupported(provider.id), let chooseAnother {
                Button(l("다른 모델 선택"), action: chooseAnother).buttonStyle(WorkspacePrimaryStyle())
            } else {
                Button(l("준비 상태 다시 확인")) { Task { await controller.open() } }.buttonStyle(WorkspacePrimaryStyle())
                    .disabled(controller.isOpening || controller.isBusy || controller.isConnecting)
                    .accessibilityIdentifier("runo.recheck")
            }
            if let error = controller.connectionError { WorkspaceFeedback(error: error, notice: nil) }
        }
        .background { authentication.presenter(for: controller) }
    }

    private var actionTitle: String {
        if let title = controller.providerActions[provider.id]?.prepareTitle, controller.displayedAvailability(for: provider.id) != .available { return l(title) }
        let ready = controller.displayedAvailability(for: provider.id) == .available
        let sendsRequest = continuesRequest && !controller.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if ready { return l(sendsRequest ? "이 모델로 보내기" : "이 모델 사용") }
        return sendsRequest ? l("연결하고 보내기") : l("provider.connect", provider.displayName)
    }

    private func connect() {
        do {
            let selection = try ModelProviderSelection(providerID: provider.id)
            Task {
                if await controller.useProvider(selection, continueRequest: continuesRequest, openURL: { url in
                    await authentication.open(url, for: provider.id, controller: controller)
                }) { onReady?() }
            }
        } catch { controller.reportSettingsError(error) }
    }
}

private extension AgentUIController {
    func displayedAvailability(for id: String) -> ModelProviderAvailability? {
        activeProviderSelection?.providerID == id ? availability : providerAvailability[id]
    }

    func readinessText(for id: String) -> String {
        switch displayedAvailability(for: id) {
        case .available: "사용 가능"
        case .authenticationRequired: providerActions[id]?.disclosureRecipient != nil ? "전송 동의 필요" : "계정 연결 필요"
        case .unavailable: isPreparing(id) ? "모델 준비 중" : "사용 불가"
        case nil: "상태 확인 필요"
        }
    }

    func isPreparing(_ id: String) -> Bool {
        guard case .unavailable(let reason) = displayedAvailability(for: id) else { return false }
        return providerPresentation[id]?.preparingReason == reason
    }

    func isUnsupported(_ id: String) -> Bool {
        guard case .unavailable(let reason) = displayedAvailability(for: id) else { return false }
        return providerPresentation[id]?.unsupportedReason == reason
    }
}

/// Both the quick picker and the detail screen may discover a stale login.
/// A browser belongs to exactly one controller attempt, never to a provider name alone.
@MainActor
struct AgentUIProviderAuthentication: DynamicProperty {
    @Environment(\.openURL) private var openURL
    #if os(iOS)
    @State private var browser: AuthenticationBrowser?
    #endif

    func open(_ url: URL, for providerID: String, controller: AgentUIController) async -> Bool {
        #if os(iOS)
        if ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
            guard !Task.isCancelled, controller.connectionProviderID == providerID,
                  let attempt = controller.authenticationAttemptID, !controller.isDisconnecting else { return false }
            browser = AuthenticationBrowser(id: attempt, url: url, providerID: providerID)
            return true
        }
        #endif
        return await withCheckedContinuation { continuation in
            openURL(url) { continuation.resume(returning: $0) }
        }
    }

    @ViewBuilder func presenter(for controller: AgentUIController) -> some View {
        #if os(iOS)
        let current = browser.flatMap { $0.id == controller.authenticationAttemptID ? $0 : nil }
        AuthenticationSafari(session: current, owner: controller) { previous in
            guard browser?.id == previous.id else { return }
            browser = nil
            Task { await controller.cancelPreparation(providerID: previous.providerID, attemptID: previous.id) }
        }
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
        .onChange(of: controller.authenticationAttemptID) { _, attempt in
            if browser?.id != attempt { browser = nil }
        }
        #else
        EmptyView()
        #endif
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
    let owner: AgentUIController
    let onClose: (AuthenticationBrowser) -> Void
    func makeUIViewController(context: Context) -> Presenter { Presenter(onClose: onClose) }
    func updateUIViewController(_ controller: Presenter, context: Context) { controller.update(session, owner: owner) }
    static func dismantleUIViewController(_ controller: Presenter, coordinator: ()) { controller.close() }

    @MainActor final class Presenter: UIViewController, SFSafariViewControllerDelegate, UIAdaptivePresentationControllerDelegate {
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
        func update(_ value: AuthenticationBrowser?, owner: AgentUIController) {
            let changed = value?.id != desired?.id
            desired = value
            if changed, let attempt = value?.id {
                // Safari can suspend SwiftUI updates underneath it. Dismiss when account preparation ends.
                let current = withObservationTracking {
                    owner.authenticationAttemptID
                } onChange: { [weak self] in
                    Task { @MainActor in
                        guard let self, self.desired?.id == attempt else { return }
                        self.close()
                    }
                }
                if current != attempt { desired = nil }
            }
            reconcile()
        }
        private func reconcile() {
            if let safari, active?.id != desired?.id {
                // A completed attempt may be replaced before SwiftUI renders an idle frame.
                active = nil
                self.safari = nil
                safari.dismiss(animated: true) { [weak self] in self?.reconcile() }
                return
            }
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
            browser.modalPresentationStyle = .pageSheet
            active = desired; safari = browser
            host.present(browser, animated: true)
            browser.presentationController?.delegate = self
        }
        func close(notifyUser: Bool = false) {
            desired = nil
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
                self.close(notifyUser: true)
            }
        }
        func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
            guard presentationController.presentedViewController === safari else { return }
            finish(notifyUser: true)
        }
    }
}
#endif
