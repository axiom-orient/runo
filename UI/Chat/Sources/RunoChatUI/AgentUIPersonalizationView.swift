import SwiftUI
import RunoManager
import RunoDomain
import RunoUI

struct AgentUIPersonalDocumentView: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    let isMemory: Bool

    var body: some View {
        if let settings = controller.settings, let content = isMemory ? settings.memory : settings.user {
            WorkspaceDocumentEditor(title: isMemory ? "MEMORY.md" : "USER.md",
                subtitle: isMemory ? "대화에 참고할 기억 · 대화 기록과 별도로 관리해요" : "사용자 정보와 요청할 때 지킬 지침",
                content: content, identifier: isMemory ? "runo.memory" : "runo.instructions",
                clearTitle: isMemory ? "기억 비우기" : nil) { original, text in
                try await controller.saveSettingsDocument(isMemory ? .memory : .user, original: original, text: text)
            }
        } else {
            ContentUnavailableView(l(isMemory ? "연결한 지식 서비스가 기억을 관리해요" : "사용자 지침을 불러오지 못했어요"),
                systemImage: isMemory ? "bookmark" : "person.crop.circle")
        }
    }
}

struct AgentUISettingsRecovery: View {
    @AgentUILocalized private var l
    let controller: AgentUIController
    @State private var confirmingDiscard = false

    var body: some View {
        if controller.hasUnsavedSettings {
            Button(l("다시 저장"), action: controller.retrySettingsSave)
            Button(l("다시 불러오기")) { confirmingDiscard = true }
                .confirmationDialog(l("settings.discard_prompt"), isPresented: $confirmingDiscard, titleVisibility: .visible) {
                    Button(l("settings.discard"), role: .destructive) {
                        Task { await controller.discardSettingsDraft() }
                    }
                    Button(l("취소"), role: .cancel) {}
                }
        } else {
            Button(l("다시 불러오기")) { Task { await controller.retrySettingsRead() } }
        }
    }
}

struct AgentUIResponseSettingsView: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    @Environment(\.agentUIStyle) private var style

    var body: some View {
        Form {
            if controller.settings != nil {
                Section(l("답변 길이 · USER.md")) {
                    ForEach(AgentUIAnswerLength.allCases, id: \.self) { length in
                        Button { controller.settings?.setAnswerLength(length) } label: {
                            HStack {
                                Text(l(length.title)).foregroundStyle(.primary)
                                Spacer()
                                if controller.settings?.answerLength == length { Image(systemName: "checkmark") }
                            }.frame(minHeight: 36).contentShape(Rectangle())
                        }.accessibilityAddTraits(controller.settings?.answerLength == length ? .isSelected : [])
                            .accessibilityIdentifier("runo.length.\(length.rawValue)")
                    }
                }
                Section(l("기본 대화 언어")) {
                    Picker(l("언어"), selection: Binding(get: { controller.settings?.response.fallbackLanguage ?? "" }, set: { value in
                        changeResponse { try .init(character: $0.character, fallbackLanguage: value.isEmpty ? nil : value,
                                                  maximumInstructionBytes: $0.maximumInstructionBytes) }
                    })) {
                        Text(l("자동")).tag("")
                        ForEach(AgentResponseLanguage.allCases, id: \.rawValue) { language in
                            Text(l.locale.localizedString(forLanguageCode: language.rawValue) ?? language.rawValue).tag(language.rawValue)
                        }
                        if let current = controller.settings?.response.fallbackLanguage,
                           !AgentResponseLanguage.allCases.map(\.rawValue).contains(current) { Text(current).tag(current) }
                    }
                }
                if controller.settings?.response.character != nil {
                    Section(l("대화 프로필")) {
                        TextField(l("이름"), text: profileBinding(\.name))
                        TextField(l("말투"), text: profileBinding(\.speakingStyle), axis: .vertical)
                    }
                }
                Section {
                    if let error = controller.settingsError {
                        WorkspaceFeedback(error: error, notice: nil)
                        AgentUISettingsRecovery(controller: controller)
                    }
                    Text(l(controller.hasUnsavedSettings ? "변경사항 저장 중" : "저장됨 · 새 대화부터 적용해요"))
                        .font(style.caption).foregroundStyle(.secondary).accessibilityIdentifier("runo.settingsSaveState")
                }
            }
        }.scrollContentBackground(.hidden)
    }

    private func profileBinding(_ field: KeyPath<AgentCharacterProfile, String>) -> Binding<String> {
        Binding(get: { controller.settings?.response.character?[keyPath: field] ?? "" }, set: { value in
            changeResponse { response in
                guard let profile = response.character else { return response }
                let updated = try AgentCharacterProfile(name: field == \.name ? value : profile.name,
                    background: profile.background, personality: profile.personality,
                    speakingStyle: field == \.speakingStyle ? value : profile.speakingStyle,
                    relationship: profile.relationship, scenario: profile.scenario,
                    knowledgeBoundaries: profile.knowledgeBoundaries, examples: profile.examples, voices: profile.voices)
                return try .init(character: updated, fallbackLanguage: response.fallbackLanguage,
                                 maximumInstructionBytes: response.maximumInstructionBytes)
            }
        })
    }

    private func changeResponse(_ operation: (AgentResponseConfiguration) throws -> AgentResponseConfiguration) {
        guard let response = controller.settings?.response else { return }
        do { controller.settings?.response = try operation(response) }
        catch { controller.reportSettingsError(error) }
    }
}
