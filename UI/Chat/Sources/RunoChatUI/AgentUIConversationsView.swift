import SwiftUI
import RunoUI

/// The same conversation picker can be presented by the shared chat or the host.
public struct AgentUIConversationsView: View {
    private let controller: AgentUIController
    public init(controller: AgentUIController) { self.controller = controller }
    public var body: some View {
        NavigationStack { AgentUIConversationsContent(controller: controller) }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

private struct AgentUIConversationsContent: View {
    @AgentUILocalized private var l
    @Bindable private var controller: AgentUIController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.agentUIStyle) private var style
    @State private var selectedID: String?

    init(controller: AgentUIController) { self.controller = controller }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if controller.recentSessions.isEmpty { ContentUnavailableView(l("아직 대화가 없어요"), systemImage: "bubble.left.and.bubble.right") }
                if controller.isOpening { ProgressView(l("대화 불러오는 중")) }
                ForEach(controller.recentSessions) { conversation in
                    Button {
                        selectedID = conversation.sessionID
                        Task {
                            let loaded = await controller.selectConversation(conversation.sessionID)
                            selectedID = nil
                            if loaded { dismiss() }
                        }
                    } label: {
                        WorkspacePaper {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(conversation.title ?? l("대화")).font(style.headline).foregroundStyle(.primary).lineLimit(2)
                                Text(conversation.updatedAt, style: .date).font(style.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.buttonStyle(.plain).disabled(controller.isBusy || controller.isConnecting || selectedID != nil)
                }
                if controller.hasMoreHistory { Button(l("이전 대화 더 보기")) { Task { await controller.loadMoreHistory() } }.buttonStyle(WorkspaceSecondaryStyle()) }
                WorkspaceFeedback(error: controller.errorMessage ?? controller.settingsError, notice: nil)
            }.padding(20).frame(maxWidth: style.maximumWidth).frame(maxWidth: .infinity)
        }
        .background(WorkspacePalette(scheme, style: style).canvas).tint(WorkspacePalette(scheme, style: style).accent)
        .navigationTitle(l("대화 기록"))
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(l("완료")) { dismiss() }.accessibilityIdentifier("runo.historyDone") } }
        .task { if controller.definition == nil { await controller.open() } }
    }
}
