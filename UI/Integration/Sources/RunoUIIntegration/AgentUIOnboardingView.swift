import SwiftUI
import RunoUI

struct AgentUIOnboardingView: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    let manageModels: () -> Void
    @Environment(\.agentUIStyle) private var style

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let model = controller.suggestedLocalModel {
                Text(model.title).font(style.title.weight(.semibold))
                Text(l("model.download_hint")).font(style.body)
                Text(l("model.memory", ByteCountFormatter.string(fromByteCount: Int64(clamping: controller.physicalMemoryBytes), countStyle: .memory)))
                    .font(style.caption).foregroundStyle(.secondary)
            } else if let provider = controller.suggestedPreparation {
                AgentUIConnectionDetails(controller: controller, provider: provider)
            } else {
                Label(l("연결된 AI가 없어요"), systemImage: "cpu").font(style.title)
            }
            Button(l("계정·모델 보기"), action: manageModels).buttonStyle(WorkspaceSecondaryStyle())
                .accessibilityIdentifier("runo.manageModels")
        }
    }
}

struct AgentUIPreparationAction: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    let manageModels: () -> Void
    var body: some View {
        if let model = controller.suggestedLocalModel {
            AgentUILocalModelAction(controller: controller, model: model, continuesRequest: true)
        } else if let provider = controller.suggestedPreparation {
            AgentUIConnectionAction(controller: controller, provider: provider, continuesRequest: true, chooseAnother: manageModels)
        } else {
            Button(l("준비 상태 다시 확인")) { Task { await controller.open() } }.buttonStyle(WorkspacePrimaryStyle())
                .accessibilityIdentifier("runo.recheck")
        }
    }
}
