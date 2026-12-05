import SwiftUI
import RunoUI

struct AgentUILocalModelRow: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    let model: AgentUILocalModel
    let onReady: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.title).font(.headline)
                    if model.providerID == "litert-lm.text" || model.providerID == "leap.text" {
                        Text(l("대화 전용")).font(.caption).foregroundStyle(.secondary)
                    }
                    if controller.recommendedLocalModel?.id == model.id {
                        Label(l("권장"), systemImage: "checkmark.seal").font(.caption).foregroundStyle(.secondary)
                    }
                    Text(controller.installedModel(for: model) == nil
                         ? l("model.download_size", ByteCountFormatter.string(fromByteCount: Int64(clamping: model.downloadBytes), countStyle: .file))
                         : l("설치됨")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let url = model.licenseURL {
                    Link(l("license"), destination: url).font(.caption).frame(minHeight: 44)
                }
            }
            AgentUILocalModelAction(controller: controller, model: model, onReady: onReady)
        }.padding(.vertical, 8)
    }
}

struct AgentUILocalModelAction: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    let model: AgentUILocalModel
    var continuesRequest = false
    var onReady: () -> Void = { }

    private var selected: Bool {
        guard let installed = controller.installedModel(for: model) else { return false }
        return controller.definition?.provider.providerID == installed.providerID
            && controller.definition?.provider.modelID == installed.id && controller.availability == .available
    }

    var body: some View {
        if controller.modelDownload?.modelID == model.id {
            VStack(spacing: 8) {
                if let progress = controller.modelDownload?.progress, progress.totalBytes > 0 {
                    ProgressView(value: Double(min(progress.completedBytes, progress.totalBytes)) / Double(progress.totalBytes))
                } else { ProgressView(l("모델 준비 중")) }
                Button(l("다운로드 취소")) {
                    let attempt = controller.connectionAttemptID
                    Task { await controller.cancelPreparation(providerID: model.providerID, attemptID: attempt) }
                }.buttonStyle(WorkspaceSecondaryStyle())
            }.accessibilityIdentifier("runo.modelDownload")
        } else if selected {
            Label(l("사용 중"), systemImage: "checkmark.circle").font(.subheadline)
        } else if controller.physicalMemoryBytes < model.minimumMemoryBytes {
            Text(l("메모리 부족")).font(.caption).foregroundStyle(.secondary)
        } else {
            Button(l(controller.installedModel(for: model) == nil ? "다운로드 후 사용" : "이 모델 사용")) {
                Task { if await controller.downloadAndUse(model, continueRequest: continuesRequest) { onReady() } }
            }.buttonStyle(WorkspacePrimaryStyle())
                .disabled(controller.isBusy || controller.isConnecting || controller.isOpening || controller.isUpdatingTools || controller.needsOutcomeCheck)
                .accessibilityIdentifier("runo.localModel.\(model.id)")
        }
    }
}
