import SwiftUI
import RunoUI
import LanguageModelCore
import RunoUIIntegration
import ChatGPTAccount
import FolioUI
#if !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
import FolioReadingAgent
#endif

/// Keep the app's original data and Keychain identities when updating an installed build.
enum RunoStorage {
    static let preference = "NativeAgentConsumer.activeLiveNamespace"
    static var active: String { UserDefaults.standard.string(forKey: preference) ?? "live" }

    static func account(_ slot: String) throws -> ChatGPTAccountSession {
        guard !slot.isEmpty, slot.count < 100, slot.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" })
        else { throw CocoaError(.fileReadInvalidFileName) }
        return try ChatGPTAccountSession(credentialNamespace: "dev.nativeagent.qualification.consumer." + slot)
    }

    static func directory(_ slot: String) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("NativeAgentConsumer/" + slot)
    }
}

@main
struct RunoApp: App {
    @UIApplicationDelegateAdaptor(WikiIOSLifecycle.self) private var lifecycle
    var body: some Scene {
        WindowGroup {
            #if DEBUG
            if ConsumerApp.requested { ConsumerApp() }
            else { workspace }
            #else
            workspace
            #endif
        }
    }
    private var workspace: some View {
        RunoWorkspace(lifecycle: lifecycle)
            .modifier(ReadingStyle())
            .folioAppearance()
            .environment(\.locale, Locale(identifier: "ko"))
    }
}

private struct RunoWorkspace: View {
    let lifecycle: WikiIOSLifecycle
    @State private var controller: AgentUIController?
    @State private var library = WikiAppModel(nearbyEnabled: false, migrateLegacyStorage: false,
                                              knowledgeSuggestionProvider: nil)
    @State private var window = WikiWindowState()
    @State private var chat: FolioChat?
    @State private var presented: Destination?
    @State private var originalChosen: (@MainActor () -> Void)?
    @State private var failure: String?

    private enum Destination: Identifiable {
        case library, appearance, original
        var id: Int { switch self { case .library: 0; case .appearance: 2; case .original: 3 } }
    }

    var body: some View {
        Group {
            if let controller {
                conversation(controller)
                    .sheet(item: $presented, onDismiss: {
                        defer { originalChosen = nil }
                        if chat?.canSend == true { originalChosen?() }
                    }) { destination in
                        switch destination {
                        case .appearance: FolioAppearancePicker()
                        case .original: chat?.originalPicker
                        case .library: WikiRootView(model: library, attachedWindow: window)
                        }
                    }
            } else if let failure {
                ContentUnavailableView("Runo를 열 수 없습니다", systemImage: "exclamationmark.circle",
                                       description: Text(failure))
            } else {
                ProgressView().task { await open() }
            }
        }
    }

    @ViewBuilder private func conversation(_ agent: AgentUIController) -> some View {
        if let chat {
            @Bindable var chat = chat
            let ready = agent.availability == .available && !agent.isConnecting && !agent.isOpening
            RunoView(controller: agent, libraryDraft: $chat.draft,
                openLibrary: { presented = .library }, askLibrary: { chat.submit($0) },
                libraryHasContent: library.hasOpenWorkspace && library.snapshot?.documents.isEmpty == false,
                openAppearance: { presented = .appearance },
                libraryPreview: AnyView(VStack(alignment: .leading, spacing: 0) {
                    chat.preview
                    if !ready && !chat.draft.isEmpty && !agent.isOpening {
                        Text("설정에서 모델을 연결하세요.").font(.footnote).foregroundStyle(.secondary)
                    }
                }),
                libraryTranscript: chat.hasTurns ? AnyView(chat.transcript) : nil,
                libraryRevision: chat.revision, libraryCanSend: ready && chat.canSend,
                libraryBusy: chat.busy, stopLibrary: { chat.stop() }, clearLibrary: { chat.clear() },
                pickOriginal: { didChoose in
                    // An empty, unpinned draft becomes sendable only when a passage was picked.
                    if chat.draft.isEmpty && !chat.canSend { originalChosen = didChoose }
                    presented = .original
                },
                sendWithOriginal: { question, parts in
                    var input: [FolioReadingInput] = []
                    for part in parts {
                        switch part {
                        case .text(let text): input.append(.text(text))
                        case .image(let image) where image.mimeType == "image/jpeg": input.append(.jpeg(image.data))
                        default: return
                        }
                    }
                    chat.submit(question, attachments: input)
                })
                .onChange(of: chat.generation, initial: true) { _, _ in chat.synchronizeWorkspace() }
        } else {
            RunoView(controller: agent)
        }
    }

    private func open() async {
        do {
            let slot = RunoStorage.active
            let account = try RunoStorage.account(slot)
            let data = RunoStorage.directory(slot).appendingPathComponent("agent")
            lifecycle.model = library
            // Opening a library changes its generation. Bind chat only after restoration.
            await library.attach(window)
            await library.prepareFirstLocalLibrary()
            window.selectedDocumentID = nil
            try Task.checkCancellation()
            let agent = try AgentUIController.onDevice(dataDirectory: data, account: account,
                server: nil, preferChatGPT: true, configureReading: { agent, providers in
                    #if !targetEnvironment(simulator) && !targetEnvironment(macCatalyst)
                    let reader = FolioReadingAgent(account: account) { [weak agent] in
                        guard let agent, !agent.isConnecting, !agent.isBusy, agent.availability == .available,
                            let selected = agent.activeProviderSelection,
                            let provider = providers.first(where: { $0.descriptor.id == selected.providerID })
                        else { return nil }
                        return (provider, selected.modelID)
                    }
                    chat = FolioChat(model: library, reader: reader)
                    #endif
                })
            controller = agent
        } catch { failure = error.localizedDescription }
    }
}

/// Adapt Folio colors to the existing independent chat style, including presented sheets.
private struct ReadingStyle: ViewModifier {
    @Environment(\.folioPalette) private var palette
    @Environment(\.agentUIStyle) private var base
    func body(content: Content) -> some View {
        var style = base
        style.workspaceCanvas = palette.paper
        style.workspacePaper = palette.surface
        style.workspaceAccent = palette.accent
        style.workspaceSelection = palette.selection
        style.workspaceOnAccent = palette.onAccent
        style.foreground = palette.text
        style.secondaryForeground = palette.muted
        return content.agentUIStyle(style)
    }
}
