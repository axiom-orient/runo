import SwiftUI
import RunoUI

struct AgentUISoulView: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController

    var body: some View {
        if let soul = controller.settings?.soul {
            WorkspaceDocumentEditor(title: "SOUL.md", subtitle: "AI의 정체성과 행동 원칙", content: soul,
                                    identifier: "runo.soul") { original, text in
                try await controller.saveSettingsDocument(.soul, original: original, text: text)
            }
        } else {
            ContentUnavailableView(l("Soul을 불러오지 못했어요"), systemImage: "doc.text",
                description: Text(l("계정·모델에서 AI 준비 상태를 확인해 주세요.")))
        }
    }
}
