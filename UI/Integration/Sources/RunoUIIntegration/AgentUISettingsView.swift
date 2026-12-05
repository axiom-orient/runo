import SwiftUI
import RunoUI

public enum AgentUISettingsDestination: String, Identifiable, CaseIterable {
    case soul, skills, connections, user, memory, response, tools
    public var id: String { rawValue }

    var title: String {
        switch self {
        case .soul: "Soul"
        case .skills: "Skills"
        case .connections: "계정·모델"
        case .user: "사용자 지침"
        case .memory: "기억"
        case .response: "응답 설정"
        case .tools: "앱에서 허용한 도구"
        }
    }
    var symbol: String {
        switch self {
        case .soul: "person.text.rectangle"
        case .skills: "folder"
        case .connections: "cpu"
        case .user: "person.crop.circle"
        case .memory: "bookmark"
        case .response: "slider.horizontal.3"
        case .tools: "wrench.and.screwdriver"
        }
    }
}

public struct AgentUISettingsView: View {
    private let controller: AgentUIController
    private let destination: AgentUISettingsDestination?

    public init(controller: AgentUIController, destination: AgentUISettingsDestination? = nil) {
        self.controller = controller; self.destination = destination
    }

    public var body: some View {
        NavigationStack { AgentUISettingsContent(controller: controller, destination: destination) }
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }
}

private struct AgentUISettingsContent: View {
    @AgentUILocalized private var l
    @Bindable private var controller: AgentUIController
    private let destination: AgentUISettingsDestination?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.agentUIStyle) private var style

    init(controller: AgentUIController, destination: AgentUISettingsDestination?) {
        self.controller = controller; self.destination = destination
    }

    var body: some View {
        let palette = WorkspacePalette(scheme, style: style)
        Group {
            switch destination {
            case .soul: AgentUISoulView(controller: controller)
            case .skills: AgentUISkillsView(controller: controller)
            case .connections: AgentUIConnectionsView(controller: controller)
            case .user, .memory: AgentUIPersonalDocumentView(controller: controller, isMemory: destination == .memory)
            case .response: AgentUIResponseSettingsView(controller: controller)
            case .tools: appTools
            case nil: menu
            }
        }
        .background(palette.canvas).foregroundStyle(palette.ink).tint(palette.accent)
        .navigationTitle(l(destination?.title ?? "AI 설정")).navigationBarTitleDisplayModeIfAvailable()
        .toolbar {
            if destination != .soul && destination != .user && destination != .memory {
                ToolbarItem(placement: .confirmationAction) {
                    Button(l("닫기")) { dismiss() }.accessibilityIdentifier("runo.settingsDone")
                }
            }
        }
        .task { if controller.definition == nil { await controller.open() } }
    }

    private var menu: some View {
        List {
            Section {
                destinationLink(.soul, detail: "정체성과 행동 원칙")
                destinationLink(.skills, detail: "패키지·문서·사용 허용")
                destinationLink(.connections, detail: "처리 위치와 모델")
            }
            Section {
                destinationLink(.user, detail: "USER.md")
                destinationLink(.memory, detail: "MEMORY.md")
                destinationLink(.response, detail: "답변 길이·언어·프로필")
                if !controller.tools.isEmpty { destinationLink(.tools, detail: "등록된 동작과 승인 정책") }
            }
            if let error = controller.settingsError {
                Section { WorkspaceFeedback(error: error, notice: nil); settingsRetry }
            }
        }.scrollContentBackground(.hidden)
    }

    private func destinationLink(_ target: AgentUISettingsDestination, detail: String) -> some View {
        NavigationLink {
            AgentUISettingsContent(controller: controller, destination: target)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(l(target.title)).font(style.body)
                    Text(l(detail)).font(style.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 4)
            } icon: { Image(systemName: target.symbol) }
        }.accessibilityIdentifier("runo.settings.\(target.rawValue)")
    }

    @ViewBuilder private var settingsRetry: some View {
        if controller.hasUnsavedSettings { Button(l("다시 저장"), action: controller.retrySettingsSave) }
        else { Button(l("다시 불러오기")) { Task { await controller.retrySettingsRead() } } }
    }

    private var appTools: some View {
        List(controller.tools, id: \.name) { tool in
            VStack(alignment: .leading, spacing: 8) {
                Text(tool.metadata["native-agent.ui.title"]?.stringValue ?? tool.name).font(style.headline)
                Text(tool.description).font(style.body)
            }.padding(.vertical, 8)
        }.scrollContentBackground(.hidden)
    }
}

extension View {
    @ViewBuilder func navigationBarTitleDisplayModeIfAvailable() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}
