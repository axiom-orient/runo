import SwiftUI
import RunoUI

struct WorkspaceDocumentEditor: View {
    @AgentUILocalized private var l
    let title: String
    let subtitle: String
    let identifier: String
    let readOnlyReason: String?
    let clearTitle: String?
    let save: (String, String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.agentUIStyle) private var style
    @Environment(\.colorScheme) private var scheme
    @State private var original: String
    @State private var text: String
    @State private var saving = false
    @State private var error: String?
    @State private var discardsChanges = false
    @State private var confirmsClear = false
    @FocusState private var focused: Bool

    init(title: String, subtitle: String, content: String, identifier: String,
         readOnlyReason: String? = nil, clearTitle: String? = nil, save: @escaping (String, String) async throws -> Void) {
        self.title = title; self.subtitle = subtitle; self.identifier = identifier
        self.readOnlyReason = readOnlyReason; self.clearTitle = clearTitle; self.save = save
        _original = State(initialValue: content); _text = State(initialValue: content)
    }

    private var changed: Bool { text != original }

    var body: some View {
        let palette = WorkspacePalette(scheme, style: style)
        VStack(alignment: .leading, spacing: 14) {
            Text(l(subtitle)).font(style.subheadline).foregroundStyle(palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let readOnlyReason {
                ScrollView {
                    Text(text).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                }
                .background(palette.paper, in: RoundedRectangle(cornerRadius: 18))
                .overlay { RoundedRectangle(cornerRadius: 18).stroke(palette.line, lineWidth: 1) }
                .accessibilityIdentifier(identifier)
                Label(l(readOnlyReason), systemImage: "lock").font(style.caption).foregroundStyle(palette.secondary)
            } else {
                TextEditor(text: $text).font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden).padding(12).focused($focused)
                    .background(palette.paper, in: RoundedRectangle(cornerRadius: 18))
                    .overlay { RoundedRectangle(cornerRadius: 18).stroke(palette.line, lineWidth: 1) }
                    .accessibilityLabel(title).accessibilityIdentifier(identifier)
                    .disabled(saving)
                Text(l("저장한 내용은 새 대화부터 적용해요.")).font(style.caption).foregroundStyle(palette.secondary)
            }
            if let error { WorkspaceFeedback(error: error, notice: nil) }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 16)
        .frame(maxWidth: style.maximumWidth).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.canvas).foregroundStyle(palette.ink).tint(palette.accent)
        .navigationTitle(title).navigationBarTitleDisplayModeIfAvailable().navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(l(readOnlyReason == nil ? "취소" : "닫기")) {
                    if changed { discardsChanges = true } else { dismiss() }
                }.disabled(saving).accessibilityIdentifier("runo.editorCancel")
            }
            if readOnlyReason == nil {
                if let clearTitle {
                    ToolbarItem(placement: .secondaryAction) {
                        Button(l(clearTitle), role: .destructive) { confirmsClear = true }.disabled(saving || text.isEmpty)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l(saving ? "저장 중" : "저장")) {
                        saving = true; focused = false
                        Task {
                            do { try await save(original, text); original = text; dismiss() }
                            catch { self.error = error.localizedDescription }
                            saving = false
                        }
                    }.disabled(saving || !changed).accessibilityIdentifier("runo.editorSave")
                }
            }
        }
        .interactiveDismissDisabled(saving || changed)
        .confirmationDialog(l("변경사항을 저장하지 않고 닫을까요?"), isPresented: $discardsChanges, titleVisibility: .visible) {
            Button(l("변경사항 버리기"), role: .destructive) { dismiss() }
            Button(l("계속 편집"), role: .cancel) { }
        }
        .confirmationDialog(l("기억을 비울까요? 저장하면 적용돼요. 대화 기록은 남아요."), isPresented: $confirmsClear, titleVisibility: .visible) {
            Button(l("기억 비우기"), role: .destructive) { text = "" }
            Button(l("취소"), role: .cancel) { }
        }
    }
}
