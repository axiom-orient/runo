import Foundation
import Observation
import RunoDomain
import RunoManager

/// These are editing values. Manager's inspectable files remain the settings authority.
public struct AgentUISettings: Equatable, Sendable {
    public var soul: String
    public var user: String
    public var memory: String?
    public var response: AgentResponseConfiguration

    public var answerLength: AgentUIAnswerLength? { AgentUIAnswerLength.read(from: user) }
    public var instructions: String {
        get { AgentUIAnswerLength.removingDirective(from: user) }
        set { user = answerLength.map { $0.directive + "\n\n" + newValue } ?? newValue }
    }
    public mutating func setAnswerLength(_ length: AgentUIAnswerLength) {
        user = length.directive + "\n\n" + instructions
    }
}

enum AgentUISettingsDocument {
    case soul, user, memory

    func content(in settings: AgentUISettings) -> String? {
        switch self { case .soul: settings.soul; case .user: settings.user; case .memory: settings.memory }
    }

    func change(from original: String, to text: String) -> AgentProfileChange {
        switch self {
        case .soul: .soul(from: original, to: text)
        case .user: .user(from: original, to: text)
        case .memory: .memory(from: original, to: text)
        }
    }

    func replace(in settings: inout AgentUISettings, with text: String) {
        switch self { case .soul: settings.soul = text; case .user: settings.user = text; case .memory: settings.memory = text }
    }
}

/// A normal instruction in USER.md, pinned by the existing managed execution snapshot.
public enum AgentUIAnswerLength: String, CaseIterable, Sendable {
    case concise, detailed
    public var title: String { self == .concise ? "간결하게" : "자세하게" }
    public var example: String {
        self == .concise
            ? "질문에 답하고, 필요한 내용을 정리해 드릴게요."
            : "궁금한 내용을 설명하고 글이나 자료를 정리해 드릴 수 있어요. 원하는 결과를 알려 주시면, 필요한 내용부터 차근차근 도와드릴게요."
    }
    var directive: String {
        self == .concise ? "답변은 핵심부터 간결하게 작성해 주세요." : "답변은 필요한 맥락과 이유를 충분히 설명해 주세요."
    }
    static func read(from text: String) -> Self? {
        allCases.first { text == $0.directive || text.hasPrefix($0.directive + "\n\n") }
    }
    static func removingDirective(from text: String) -> String {
        guard let length = read(from: text) else { return text }
        return text == length.directive ? "" : String(text.dropFirst((length.directive + "\n\n").count))
    }
}

/// One editing buffer per controller. The workspace checks every mutation against
/// the last confirmed value. A refresh must never silently rebase a pending edit.
@MainActor @Observable
final class AgentUISettingsDraft {
    private let manager: AgentManager
    private let agentID: String
    private var saved: AgentUISettings?
    private(set) var value: AgentUISettings?
    private(set) var saveError: String?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var saveTask: Task<Void, any Error>?

    init(manager: AgentManager, agentID: String) {
        self.manager = manager
        self.agentID = agentID
    }

    var hasChanges: Bool { value != saved }

    func read(ownership: AgentKnowledgeOwnership, discardingDraft: Bool = false) async throws {
        guard saveTask == nil, discardingDraft || !hasChanges || saved == nil else { return }
        revision += 1
        let reading = revision
        let loaded = AgentUISettings(
            soul: try await manager.soul(agentID: agentID),
            user: try await manager.user(agentID: agentID),
            memory: ownership == .localCuratedMemory ? try await manager.memory(agentID: agentID) : nil,
            response: try await manager.responseConfiguration(agentID: agentID))
        try Task.checkCancellation()
        guard reading == revision else { return }
        value = loaded
        saved = loaded
        saveError = nil
    }

    func edit(_ next: AgentUISettings?) {
        guard next != value else { return }
        revision += 1
        value = next
        scheduleSave()
    }

    func scheduleSave() {
        guard saveTask == nil, saved != nil else { return }
        saveError = nil
        guard hasChanges else { return }
        saveTask = Task {
            defer { saveTask = nil }
            do {
                while hasChanges {
                    let editing = revision
                    try await Task.sleep(for: .milliseconds(200))
                    guard editing == revision else { continue }
                    guard let desired = value, let original = saved else {
                        throw AgentError.persistenceFailure("Settings must be loaded before editing.")
                    }
                    try await saveChanges(from: original, to: desired)
                }
            } catch {
                saveError = error.localizedDescription
                throw error
            }
        }
    }

    private func saveChanges(from original: AgentUISettings, to desired: AgentUISettings) async throws {
        for document in [AgentUISettingsDocument.soul, .user, .memory] {
            let previous = document.content(in: original)
            let next = document.content(in: desired)
            guard previous != next else { continue }
            guard let previous, let next else { throw ManagedAgentError.localMemoryDisabled }
            try await manager.updateProfile(agentID: agentID, change: document.change(from: previous, to: next))
            if var confirmed = saved {
                document.replace(in: &confirmed, with: next)
                saved = confirmed
            }
        }
        if original.response != desired.response {
            try await manager.updateProfile(agentID: agentID, change: .response(from: original.response, to: desired.response))
            saved?.response = desired.response
        }
    }

    func flush() async throws {
        while let task = saveTask { try await task.value }
        guard !hasChanges else { throw AgentError.persistenceFailure(saveError ?? "설정을 저장하지 못했습니다.") }
    }

    func saveDocument(_ document: AgentUISettingsDocument, original: String, text: String) async throws {
        try await flush()
        guard let editing = value, let startingValue = document.content(in: editing) else {
            throw AgentError.persistenceFailure("설정을 먼저 불러와 주세요.")
        }
        revision += 1
        let task = Task<Void, any Error> {
            defer {
                saveTask = nil
                if hasChanges { scheduleSave() }
            }
            try await manager.updateProfile(agentID: agentID, change: document.change(from: original, to: text))
            if var confirmed = saved {
                document.replace(in: &confirmed, with: text)
                saved = confirmed
            }
            if var latest = value, document.content(in: latest) == startingValue {
                document.replace(in: &latest, with: text)
                value = latest
            }
        }
        saveTask = task
        try await task.value
    }
}
