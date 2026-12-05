import SwiftUI
import RunoUI
import LanguageModelRuntime

struct WorkspacePalette {
    let accent: Color
    let canvas: Color
    let paper: Color
    let sage: Color
    let ink: Color
    let secondary: Color
    let line: Color
    let onAccent: Color

    init(_ scheme: ColorScheme, style: AgentUIStyle) {
        let dark = scheme == .dark
        accent = style.workspaceAccent ?? (dark ? Color(red: 0.65, green: 0.83, blue: 0.78) : Color(red: 0.14, green: 0.36, blue: 0.34))
        canvas = style.workspaceCanvas ?? (dark ? Color(red: 0.11, green: 0.14, blue: 0.12) : Color(red: 0.962, green: 0.958, blue: 0.945))
        paper = style.workspacePaper ?? (dark ? Color(red: 0.145, green: 0.188, blue: 0.165) : Color(red: 1, green: 0.996, blue: 0.98))
        sage = dark ? Color(red: 0.19, green: 0.30, blue: 0.24) : Color(red: 0.866, green: 0.925, blue: 0.89)
        ink = dark ? Color(red: 0.93, green: 0.95, blue: 0.92) : Color(red: 0.114, green: 0.169, blue: 0.157)
        secondary = dark ? Color(red: 0.69, green: 0.75, blue: 0.70) : Color(red: 0.345, green: 0.392, blue: 0.373)
        line = ink.opacity(dark ? 0.19 : 0.13)
        onAccent = dark ? Color(red: 0.125, green: 0.24, blue: 0.17) : .white
    }
}

struct WorkspacePrimaryStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.agentUIStyle) private var style
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let palette = WorkspacePalette(scheme, style: style)
        configuration.label.font(style.body.weight(.semibold))
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(minHeight: 50).frame(maxWidth: .infinity)
            .foregroundStyle(palette.onAccent)
            .background(palette.accent.opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct WorkspaceSecondaryStyle: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.agentUIStyle) private var style
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 4).padding(.vertical, 4)
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .foregroundStyle(configuration.role == .destructive ? Color.red : WorkspacePalette(scheme, style: style).accent)
            .opacity(enabled ? (configuration.isPressed ? 0.7 : 1) : 0.5)
    }
}

struct WorkspacePaper<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.agentUIStyle) private var style
    let content: Content
    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }
    var body: some View {
        let palette = WorkspacePalette(scheme, style: style)
        content.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 20).fill(palette.paper)
                    .overlay { RoundedRectangle(cornerRadius: 20).stroke(palette.line, lineWidth: 1) }
            }
            .shadow(color: .black.opacity(scheme == .dark ? 0.10 : 0.045), radius: 10, y: 5)
    }
}

struct WorkspaceFeedback: View {
    @AgentUILocalized private var l
    @Environment(\.colorScheme) private var scheme
    @Environment(\.agentUIStyle) private var style
    let error: String?
    let notice: String?
    var body: some View {
        if let error {
            VStack(alignment: .leading, spacing: 8) {
                Label(l("작업을 확인해 주세요"), systemImage: "exclamationmark.circle")
                    .font(.headline)
                DisclosureGroup(l("오류 세부 정보")) { Text(l(error)).font(style.subheadline).textSelection(.enabled) }
                    .font(style.subheadline)
            }.padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityIdentifier("runo.error")
        } else if let notice {
            Text(l(notice)).font(.footnote).foregroundStyle(WorkspacePalette(scheme, style: style).secondary)
                .accessibilityIdentifier("runo.notice")
        }
    }
}

struct WorkspaceReadinessDiagram: View {
    @AgentUILocalized private var l
    let remote: Bool
    let availability: ModelProviderAvailability?
    let busy: Bool
    var providerID: String? = nil
    @Environment(\.agentUIStyle) private var style
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = WorkspacePalette(scheme, style: style)
        HStack(alignment: .center, spacing: 12) {
            #if os(macOS)
            node("laptopcomputer", title: "이 기기")
            #else
            node("iphone", title: "이 기기")
            #endif
            Image(systemName: "arrow.right").font(style.caption).foregroundStyle(palette.secondary)
            node(remote ? "cloud" : "cpu", title: remote ? "외부 AI" : "기기 모델")
            Group {
                if busy { ProgressView().controlSize(.small) }
                else { Image(systemName: availability == .available ? "arrow.right" : "exclamationmark.circle") }
            }.font(style.caption).foregroundStyle(availability == .available ? palette.accent : .orange)
            node("text.bubble", title: "대화")
        }
        .frame(maxWidth: .infinity).padding(.vertical, 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(l(busy ? "모델 준비 중" : AgentUIReadiness.text(availability, providerID: providerID)))
        .accessibilityIdentifier("runo.readinessDiagram")
    }

    private func node(_ symbol: String, title: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 32, weight: .light)).frame(height: 40)
            Text(l(title)).font(style.caption).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity)
    }
}
