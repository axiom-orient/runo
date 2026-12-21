import SwiftUI
import Foundation
import Combine
#if os(iOS)
import UIKit
#endif
import Runo
import RunoDomain
import LanguageModelCore
import RunoUI

/// The library's shared chat surface. The host supplies owners, not another chat UI.
public struct RunoView: View {
    @AgentUILocalized private var l
    @Bindable private var controller: AgentUIController
    @Environment(\.colorScheme) private var scheme
    @Environment(\.agentUIStyle) private var style
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var sheet: ChatSheet?
    @State private var thermalState = ProcessInfo.processInfo.thermalState
    @State private var restoresPromptFocus = false
    @FocusState private var promptFocused: Bool
    private enum ChatSheet: Identifiable {
        case settings(AgentUISettingsDestination?), conversations
        var id: String {
            switch self { case .settings(let target): "settings.\(target?.rawValue ?? "all")"; case .conversations: "conversations" }
        }
    }

    public init(controller: AgentUIController) { self.controller = controller }

    public var body: some View {
        let palette = WorkspacePalette(scheme, style: style)
        VStack(spacing: 0) {
            header.padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 10)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        if controller.isOpening { ProgressView(l("대화 준비 중")) }
                        if controller.conversationReadback == nil, controller.snapshot == nil, controller.pendingPrompt == nil, !controller.isOpening {
                            if controller.availability == .available { emptyConversation }
                            else { AgentUIOnboardingView(controller: controller) { present(.settings(.connections)) } }
                        }
                        ForEach(messages) { message in messageContent(message) }
                        if let prompt = controller.pendingPrompt { userBubble(prompt, pending: true) }
                        if controller.conversationReadback == nil, let approval = controller.approval { approvalContent(approval) }
                        if controller.isBusy {
                            HStack(spacing: 12) {
                                ProgressView()
                                let status = controller.isStopping ? "중단 확인 중"
                                    : controller.isRestoringInterruptedModelWait ? "recovery.model_wait_restoring" : "답변 작성 중"
                                Text(l(status)).font(style.subheadline)
                            }.accessibilityIdentifier("runo.working")
                        }
                        recoveryContent
                        if controller.isContextStale, controller.conversationReadback == nil,
                           controller.interruptedModelWait == nil, controller.snapshot?.waitState?.kind != .modelInvocation {
                            WorkspaceFeedback(error: nil, notice:
                                controller.snapshot?.status == .running && !controller.needsOutcomeCheck
                                ? "recovery.resume_original_attachment"
                                : "첨부 자료가 바뀌었어요. 다음 메시지는 새 대화로 보내요.")
                        }
                        WorkspaceFeedback(error: controller.errorMessage, notice: nil)
                        if let error = controller.releaseError {
                            WorkspaceFeedback(error: error, notice: nil)
                            Button(l("model.release_retry")) { Task { await controller.releaseLocalModels(retryingFailure: true) } }
                                .disabled(controller.isReleasingLocalModels)
                        }
                        if controller.conversationReadback == nil, controller.snapshot?.status == .failed, controller.errorMessage == nil {
                            WorkspaceFeedback(error: nil, notice: controller.statusText)
                        }
                        if controller.showsInterruptedMutationNotice {
                            WorkspaceFeedback(error: nil, notice: "recovery.interrupted_mutation_recorded")
                                .accessibilityIdentifier("runo.interruptedMutationNotice")
                        }
                        if controller.snapshot?.status == .failed, !controller.needsOutcomeCheck {
                            Button(l("새 대화"), action: controller.newTask).buttonStyle(WorkspaceSecondaryStyle())
                        }
                        Color.clear.frame(height: 1).id("conversation-bottom")
                    }
                    .padding(20).frame(maxWidth: style.maximumWidth, alignment: .leading).frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: controller.snapshot?.revision) { _, _ in scrollToLatest(scroll) }
                .onChange(of: controller.pendingPrompt) { _, _ in scrollToLatest(scroll) }
            }
        }
        .background(palette.canvas).foregroundStyle(palette.ink).tint(palette.accent)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !controller.isConversationReadOnly && (controller.approval == nil || controller.isBusy) { composer }
        }
        .task { await controller.open() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await controller.refresh() } }
            if phase == .background { Task { await controller.releaseLocalModels() } }
        }
        #if os(iOS)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            Task { await controller.releaseLocalModels() }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            thermalState = ProcessInfo.processInfo.thermalState
        }
        .onChange(of: thermalState, initial: true) { _, state in
            if state == .serious || state == .critical { Task { await controller.releaseLocalModels() } }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .sheet(item: $sheet, onDismiss: {
            if restoresPromptFocus { promptFocused = true }
            restoresPromptFocus = false
        }) { destination in
            Group {
                switch destination {
                case .settings(let target): AgentUISettingsView(controller: controller, destination: target)
                case .conversations: AgentUIConversationsView(controller: controller)
                }
            }
        }
    }

    private var messages: [AgentMessage] {
        (controller.snapshot?.messages ?? []).filter { ($0.role == .user || $0.role == .assistant) && !$0.content.isEmpty }
    }
    private var lastAssistantID: String? { messages.last(where: { $0.role == .assistant })?.id }
    private var firstUserID: String? { messages.first(where: { $0.role == .user })?.id }

    private var header: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(l("AI 채팅")).font(style.title.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("runo.chatTitle")
                if !controller.recentSessions.isEmpty || controller.hasMoreHistory {
                    Button { present(.conversations) } label: {
                        Image(systemName: "clock").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(l("대화 기록")).accessibilityIdentifier("runo.history")
                        .disabled(controller.conversationReadback != nil)
                }
                if controller.snapshot != nil {
                    Button { promptFocused = false; controller.newTask() } label: {
                        Image(systemName: "square.and.pencil").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel(l("새 대화")).accessibilityIdentifier("runo.newTask")
                        .disabled(controller.isBusy || controller.isConnecting || controller.needsOutcomeCheck)
                }
                Menu {
                    ForEach([AgentUISettingsDestination.soul, .skills, .connections], id: \.self) { target in
                        Button(l(target.title), systemImage: target.symbol) { present(.settings(target)) }
                            .accessibilityIdentifier("runo.menu.\(target.rawValue)")
                    }
                    Divider()
                    Button(l("다른 설정"), systemImage: "slider.horizontal.3") { present(.settings(nil)) }
                        .accessibilityIdentifier("runo.menu.settings")
                } label: {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel(l("채팅 메뉴")).accessibilityIdentifier("runo.settingsButton")
            }
            Label(processingText, systemImage: controller.currentProvider?.kind == .remote ? "cloud" : "cpu")
                .font(style.caption).foregroundStyle(WorkspacePalette(scheme, style: style).secondary)
                .accessibilityIdentifier("runo.readiness")
        }
    }

    private var emptyConversation: some View {
        let palette = WorkspacePalette(scheme, style: style)
        return VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "bubble.left.and.bubble.right").font(.system(size: 32, weight: .light))
                .foregroundStyle(palette.accent).accessibilityHidden(true)
            Text(l("무엇을 도와드릴까요?")).font(style.title.weight(.semibold)).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 24)
            .accessibilityIdentifier("runo.emptyChat")
    }

    @ViewBuilder private func messageContent(_ message: AgentMessage) -> some View {
        if message.role == .user {
            let displayed = message.id == firstUserID
                ? controller.snapshot?.metadata[AgentUIController.initialRequestMetadataKey]?.stringValue ?? message.content
                : message.content
            userBubble(displayed, pending: false)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Label("AI", systemImage: "sparkles").font(style.caption.weight(.semibold))
                    .foregroundStyle(WorkspacePalette(scheme, style: style).accent)
                Text(rendered(message.content)).font(style.body).lineSpacing(6).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier(message.id == lastAssistantID ? "runo.answer" : "runo.previousAnswer")
                if message.id == lastAssistantID, controller.approval == nil {
                    HStack(spacing: 8) {
                        ShareLink(item: message.content) {
                            Image(systemName: "square.and.arrow.up").frame(width: 44, height: 44)
                        }.buttonStyle(.plain).accessibilityLabel(l("답변 공유"))
                        if let activity = controller.skillActivity(for: message.id) {
                            AgentUIAnswerSkillActivityButton(activity: activity)
                        }
                    }
                }
            }.padding(.vertical, 8)
        }
    }

    private func userBubble(_ text: String, pending: Bool) -> some View {
        HStack {
            Spacer(minLength: 40)
            VStack(alignment: .leading, spacing: 8) {
                Text(text).font(style.body).lineSpacing(4).textSelection(.enabled)
                    .accessibilityIdentifier(pending ? "runo.pendingMessage" : "runo.userMessage")
            }.padding(16).background(WorkspacePalette(scheme, style: style).sage, in: RoundedRectangle(cornerRadius: 20))
        }
    }

    private var composer: some View {
        let palette = WorkspacePalette(scheme, style: style)
        return VStack(alignment: .leading, spacing: 10) {
            if controller.conversationReadback == nil, controller.snapshot == nil, controller.pendingPrompt == nil,
               controller.availability != .available, !controller.isOpening {
                AgentUIPreparationAction(controller: controller) { present(.settings(.connections)) }
            }
            if let provider = controller.rejectedRequestRetryProvider {
                Button(l("provider.retry_request", provider.kind == .onDevice ? l("온디바이스") : l(provider.displayName)),
                       action: controller.retryRejectedRequest)
                    .buttonStyle(WorkspacePrimaryStyle()).accessibilityIdentifier("runo.retryRejected")
            } else if controller.requiresOriginalModelForRetry && !controller.isBusy && !controller.isConnecting {
                WorkspaceFeedback(error: nil,
                    notice: "Retry this request with the original model. Start a new conversation to choose another model.")
            }
            if let context = controller.context {
                DisclosureGroup { Text(context.content).font(style.body).lineLimit(8).textSelection(.enabled) } label: {
                    Label(context.title, systemImage: "paperclip").font(style.caption)
                }
            }
            if controller.canChooseFirstTextSkill,
               !controller.firstTextSkillOptions.isEmpty || controller.firstTextSkillName != nil {
                firstTextSkillMenu
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField(l("메시지"), text: $controller.draft, prompt: Text(l("메시지를 입력하세요")).foregroundStyle(palette.secondary), axis: .vertical)
                    .lineLimit(1...6).focused($promptFocused).padding(.vertical, 12).padding(.leading, 16)
                    .accessibilityIdentifier("runo.request")
                if controller.isBusy {
                    Button(action: controller.stop) {
                        Image(systemName: "stop.fill").frame(width: 44, height: 44)
                    }.buttonStyle(.plain).accessibilityLabel(l("응답 중단")).accessibilityIdentifier("runo.stop").disabled(controller.isStopping)
                } else {
                    Button { promptFocused = false; controller.submit() } label: {
                        Image(systemName: "arrow.up").font(.headline.weight(.semibold)).frame(width: 44, height: 44)
                            .foregroundStyle(palette.onAccent).background(palette.accent, in: Circle())
                    }.buttonStyle(.plain).disabled(!controller.canSubmit).opacity(controller.canSubmit ? 1 : 0.4)
                        .keyboardShortcut(.return, modifiers: .command).accessibilityLabel(l("메시지 보내기"))
                        .accessibilityIdentifier("runo.submit")
                }
            }.padding(6).background(palette.paper, in: RoundedRectangle(cornerRadius: 28))
                .overlay { RoundedRectangle(cornerRadius: 28).stroke(palette.line, lineWidth: 1) }
        }.padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: style.maximumWidth).frame(maxWidth: .infinity)
            .background(palette.canvas)
    }

    private var firstTextSkillMenu: some View {
        let selected = controller.firstTextSkillName
        return Menu {
            Button { controller.chooseFirstTextSkill(nil) } label: {
                if selected == nil { Label(l("composer.first_skill_none"), systemImage: "checkmark") }
                else { Text(l("composer.first_skill_none")) }
            }
            ForEach(controller.firstTextSkillOptions, id: \.self) { name in
                Button { controller.chooseFirstTextSkill(name) } label: {
                    if name == selected { Label(name, systemImage: "checkmark") }
                    else { Text(name) }
                }
            }
        } label: {
            Label(selected.map { l("composer.first_skill_named", $0) } ?? l("composer.first_skill"),
                  systemImage: "doc.text")
                .font(style.caption).lineLimit(1).frame(minHeight: 44, alignment: .leading)
        }
        .accessibilityLabel(l("composer.first_skill"))
        .accessibilityValue(selected ?? l("composer.first_skill_none"))
        .accessibilityIdentifier("runo.firstTextSkill")
    }

    private var processingText: String {
        guard controller.availability == .available else { return l(controller.isOpening ? "준비 상태 확인 중" : "AI 연결 필요") }
        return controller.currentProvider?.kind == .remote
            ? l("processing.remote", controller.currentProvider?.displayName ?? l("외부 AI"))
            : l("이 기기에서 처리 · 외부 전송 없음")
    }
    private func present(_ destination: ChatSheet) {
        restoresPromptFocus = promptFocused; promptFocused = false; sheet = destination
    }
    private func scrollToLatest(_ scroll: ScrollViewProxy) {
        withAnimation(reducedMotion ? nil : .easeOut(duration: 0.18)) { scroll.scrollTo("conversation-bottom", anchor: .bottom) }
    }
    private func rendered(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
    private func approvalContent(_ approval: ApprovalRequest) -> some View {
        WorkspacePaper {
            VStack(alignment: .leading, spacing: 16) {
                Text(l("실행할 내용을 확인해 주세요")).font(style.headline)
                Text(approval.definition.metadata["native-agent.ui.title"]?.stringValue ?? approval.definition.description).font(style.subheadline)
                Text(AgentUIApprovalPreview.text(approval.toolCall.arguments, schema: approval.definition.inputSchema, strings: l)).font(style.body).textSelection(.enabled)
                Button(l("승인하고 실행")) { controller.decideApproval(approval, approved: true) }
                    .buttonStyle(WorkspacePrimaryStyle()).disabled(!controller.canApprove).accessibilityIdentifier("runo.approve")
                Button(l("거절")) { controller.decideApproval(approval, approved: false) }.buttonStyle(WorkspaceSecondaryStyle()).disabled(controller.isBusy)
            }
        }
    }
    @ViewBuilder private var recoveryContent: some View {
        if let pending = controller.conversationReadback {
            let copy = switch pending {
            case .history(_, nil): ("recovery.history_absence_unconfirmed", "recovery.history_readback_retry", "runo.historyReadbackRetry")
            case .history: ("recovery.history_readback_required", "recovery.history_readback_retry", "runo.historyReadbackRetry")
            case .session: ("recovery.session_readback_required", "recovery.session_readback_retry", "runo.sessionReadbackRetry")
            }
            WorkspaceFeedback(error: nil, notice: copy.0)
            Button(l(copy.1)) { Task { await controller.retryConversationReadback() } }
                .buttonStyle(WorkspaceSecondaryStyle())
                .disabled(controller.isBusy || controller.isOpening || controller.isConnecting)
                .accessibilityIdentifier(copy.2)
        } else if let reason = controller.recovery?.readOnlyReason {
            WorkspaceFeedback(error: nil, notice: reason.localizedDescription)
        } else if controller.recovery?.requiresHostReconciliation == true {
            WorkspaceFeedback(error: nil, notice: "이미 실행됐을 수 있어요. 결과를 먼저 확인해 주세요.")
            if controller.reconcileEffect != nil { Button(l("결과 확인"), action: controller.checkEffectOutcome).buttonStyle(WorkspaceSecondaryStyle()).disabled(controller.isBusy) }
        } else if let reviewed = controller.interruptedModelWait {
            Text(l("응답 결과를 확인하지 못했어요.")).font(style.subheadline)
            if controller.isContextStale {
                Text(l("recovery.model_wait_restore_original")).font(style.subheadline)
            }
            Button(l("recovery.model_wait_restore")) {
                controller.restoreInterruptedModelWait(reviewed)
            }.buttonStyle(WorkspaceSecondaryStyle())
                .disabled(!controller.canRestoreInterruptedModelWait(reviewed))
                .accessibilityIdentifier("runo.restoreInterruptedModelWait")
        } else if let snapshot = controller.snapshot, let wait = snapshot.waitState,
                  wait.kind == .modelInvocation, !controller.isBusy {
            let sessionID = snapshot.sessionID, invocationID = wait.identifier
            Text(l("응답 결과를 확인하지 못했어요.")).font(style.subheadline)
            if controller.isContextStale {
                Text(l("recovery.model_wait_end_original")).font(style.subheadline)
            }
            Button(l("응답 대기 종료")) {
                controller.endInterruptedModelRequest(sessionID: sessionID, invocationID: invocationID)
            }.buttonStyle(WorkspaceSecondaryStyle())
        } else if controller.canResumeInterruptedTask {
            Button(l("대화 계속"), action: controller.resumeInterruptedTask).buttonStyle(WorkspaceSecondaryStyle())
        }
    }
}

enum AgentUIApprovalPreview {
    static func text(_ value: JSONValue, schema: JSONValue? = nil, key: String = "", strings: AgentUIStrings = .init()) -> String {
        let sensitive = ["password", "secret", "token", "authorization", "credential", "api_key", "apikey"]
        if sensitive.contains(where: { key.lowercased().contains($0) }) { return strings("보호된 값 (표시 생략)") }
        switch value {
        case .object(let fields):
            return fields.keys.sorted().compactMap { key in fields[key].map {
                let property = schema?.objectValue?["properties"]?.objectValue?[key]
                let title = property?.objectValue?["title"]?.stringValue ?? key
                return "\(title): \(text($0, schema: property, key: key, strings: strings))"
            } }.joined(separator: "\n\n")
        case .array(let values): return values.map { text($0, schema: schema?.objectValue?["items"], key: key, strings: strings) }.joined(separator: "\n")
        case .string(let string): return string
        case .null: return strings("없음")
        case .bool(let bool): return strings(bool ? "예" : "아니요")
        case .number(let number): return String(describing: number)
        case .integer(let number): return String(number)
        }
    }
}
