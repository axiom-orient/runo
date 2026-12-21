import SwiftUI
import UniformTypeIdentifiers
import RunoUI
import RunoSkills

struct AgentUISkillsView: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    @Environment(\.agentUIStyle) private var style
    @Environment(\.colorScheme) private var scheme
    @State private var importsSkill = false

    var body: some View {
        let palette = WorkspacePalette(scheme, style: style)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text(l("필요할 때 불러오는 작업 지침과 자료")).font(style.subheadline)
                    .foregroundStyle(palette.secondary).padding(.bottom, 24)
                if controller.skills.isEmpty {
                    ContentUnavailableView(l("설치한 Skill이 없어요"), systemImage: "folder",
                        description: Text(l("SKILL.md가 있는 폴더를 가져오세요.")))
                }
                ForEach(controller.skills) { skill in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            NavigationLink {
                                AgentUISkillDocumentView(controller: controller, name: skill.name, path: "SKILL.md")
                            } label: { skillLabel(skill, palette: palette) }
                                .buttonStyle(.plain).accessibilityIdentifier("runo.skill.\(skill.name)")
                            NavigationLink {
                                AgentUISkillPackageView(controller: controller, name: skill.name)
                            } label: { Image(systemName: "folder").frame(width: 44, height: 44) }
                                .buttonStyle(.plain).accessibilityLabel(l("skill.manage", skill.title))
                                .accessibilityIdentifier("runo.skillFiles.\(skill.name)")
                        }
                        Toggle(l("사용 허용"), isOn: Binding(get: { skill.selected }, set: { selected in
                            Task { await controller.setSkill(skill, selected: selected) }
                        })).font(style.subheadline).disabled(controller.isUpdatingTools)
                            .accessibilityLabel(l("skill.allow", skill.title))
                            .accessibilityIdentifier("runo.skillAllowed.\(skill.name)")
                    }.padding(.vertical, 16)
                    Divider().overlay(palette.line)
                }
                if let error = controller.settingsError { WorkspaceFeedback(error: error, notice: nil).padding(.top, 16) }
            }.padding(.horizontal, 24).padding(.top, 16)
                .frame(maxWidth: style.maximumWidth).frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom) {
            Button(l("Skill 가져오기"), systemImage: "square.and.arrow.down") { importsSkill = true }
                .buttonStyle(WorkspacePrimaryStyle()).disabled(controller.definition == nil || controller.isUpdatingTools)
                .padding(20).frame(maxWidth: style.maximumWidth).frame(maxWidth: .infinity).background(palette.canvas)
                .accessibilityIdentifier("runo.importSkill")
        }
        .fileImporter(isPresented: $importsSkill, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                Task {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    await controller.importSkill(from: url)
                }
            case .failure(let error): controller.reportSettingsError(error)
            }
        }
    }

    private func skillLabel(_ skill: ManagedSkill, palette: WorkspacePalette) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: "doc.text").font(.title2).frame(width: 32).padding(.top, 2)
            VStack(alignment: .leading, spacing: 6) {
                Text(skill.title).font(style.headline).foregroundStyle(palette.ink)
                Text(skill.description).font(style.subheadline).foregroundStyle(palette.secondary).lineLimit(2)
                Group {
                    switch skill.capabilityRequirements.executionTarget {
                    case .some(.mobileApp): Label(l("모바일 앱 동작 필요"), systemImage: "iphone")
                    case .some(.desktopHost): Label(l("Mac/Linux 호스트 필요"), systemImage: "desktopcomputer")
                    case nil: Text("SKILL.md")
                    }
                }.font(style.caption).foregroundStyle(palette.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.right").font(style.caption).padding(.top, 5)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }

}

private struct AgentUISkillPackageView: View {
    @AgentUILocalized private var l
    @Bindable var controller: AgentUIController
    let name: String
    @Environment(\.agentUIStyle) private var style
    @Environment(\.dismiss) private var dismiss
    @State private var files: [SkillPackageFile] = []
    @State private var error: String?
    @State private var loading = true
    @State private var removesSkill = false

    private var skill: ManagedSkill? { controller.skills.first { $0.name == name } }

    var body: some View {
        List {
            if let skill {
                Section(l("패키지 파일")) {
                    if loading { ProgressView(l("파일 확인 중")) }
                    ForEach(files) { file in
                        if file.isText {
                            NavigationLink {
                                AgentUISkillDocumentView(controller: controller, name: name, path: file.relativePath)
                            } label: { fileLabel(file) }
                                .accessibilityIdentifier("runo.skillFile.\(file.relativePath)")
                        } else { fileLabel(file) }
                    }
                    if let error {
                        WorkspaceFeedback(error: error, notice: nil)
                        Button(l("다시 확인")) { Task { await loadFiles() } }
                    }
                }
                if let reason = skill.scriptExecutionUnavailableReason {
                    Section { Label(reason, systemImage: "exclamationmark.circle").font(style.caption) }
                }
                if skill.requiresSecret { Section(l("연결 정보")) { SkillSecretInput(controller: controller, skill: skill) } }
                Section(l("출처")) {
                    Text(l(skill.sourceLabel)).font(style.subheadline)
                    Text(skill.source.location).font(style.caption).textSelection(.enabled)
                    if skill.source.kind == .imported {
                        Button(l("Skill 삭제"), role: .destructive) { removesSkill = true }
                            .disabled(controller.isUpdatingTools || controller.isBusy)
                    } else {
                        Label(l("이 출처의 파일은 읽기 전용이에요"), systemImage: "lock").font(style.caption)
                    }
                }
                if let error = controller.settingsError { Section { WorkspaceFeedback(error: error, notice: nil) } }
            }
        }
        .scrollContentBackground(.hidden).navigationTitle(l("skill.files", skill?.title ?? name)).navigationBarTitleDisplayModeIfAvailable()
        .task { await loadFiles() }
        .confirmationDialog(l("이 Skill을 삭제할까요?"), isPresented: $removesSkill, titleVisibility: .visible) {
            Button(l("Skill 삭제"), role: .destructive) { Task { if await controller.removeSkill(named: name) { dismiss() } } }
            Button(l("취소"), role: .cancel) { }
        }
    }

    private func fileLabel(_ file: SkillPackageFile) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 5) {
                Text(file.relativePath).font(style.body)
                Text(file.isText ? l(filePurpose(file.relativePath))
                     : l("file.size", ByteCountFormatter.string(fromByteCount: Int64(file.byteCount), countStyle: .file)))
                    .font(style.caption).foregroundStyle(.secondary)
            }.padding(.vertical, 4)
        } icon: { Image(systemName: file.isText ? "doc.text" : "doc") }
    }

    private func filePurpose(_ path: String) -> String {
        if path == "SKILL.md" { return "지침 문서" }
        if path.hasPrefix("scripts/") { return "스크립트 · 파일 편집" }
        if path.hasPrefix("assets/") { return "자료 파일" }
        return "참고 문서"
    }

    private func loadFiles() async {
        loading = true; error = nil
        do { files = try await controller.skillFiles(named: name) }
        catch { self.error = error.localizedDescription }
        loading = false
    }
}

private struct AgentUISkillDocumentView: View {
    @AgentUILocalized private var l
    let controller: AgentUIController
    let name: String
    let path: String
    @State private var document: SkillPackageDocument?
    @State private var error: String?

    var body: some View {
        Group {
            if let document {
                WorkspaceDocumentEditor(title: URL(fileURLWithPath: path).lastPathComponent,
                    subtitle: "\(name) · \(path)", content: document.content,
                    identifier: "runo.skillDocument", readOnlyReason: document.canEdit ? nil : "출처가 관리하는 읽기 전용 파일") { _, text in
                    try await controller.saveSkillDocument(document, content: text)
                }
            } else if let error {
                ContentUnavailableView { Label(l("파일을 열지 못했어요"), systemImage: "doc.badge.ellipsis") }
                description: { Text(error) } actions: { Button(l("다시 열기")) { Task { await load() } } }
            } else { ProgressView(l("파일 여는 중")) }
        }.task { if document == nil { await load() } }
    }

    private func load() async {
        error = nil
        do { document = try await controller.skillDocument(named: name, path: path) }
        catch { self.error = error.localizedDescription }
    }
}

private struct SkillSecretInput: View {
    @AgentUILocalized private var l
    let controller: AgentUIController
    let skill: ManagedSkill
    @State private var value = ""
    @State private var saving = false
    var body: some View {
        SecureField(skill.requiresSecretDescription.isEmpty ? l("연결 키") : skill.requiresSecretDescription, text: $value)
        Button(l("연결 정보 저장")) {
            saving = true
            Task { if await controller.saveSecret(value, for: skill) { value = "" }; saving = false }
        }.disabled(value.isEmpty || saving || controller.isBusy)
        if controller.configuredSecrets.contains(skill.name) {
            Button(l("연결 정보 삭제"), role: .destructive) { Task { await controller.deleteSecret(for: skill) } }
                .disabled(saving || controller.isBusy)
        }
    }
}
