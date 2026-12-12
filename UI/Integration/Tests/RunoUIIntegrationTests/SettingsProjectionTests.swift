import Foundation
import Testing
import RunoManager
import LanguageModelCore
import LEAPProvider
@testable import RunoChatUI
import RunoUIIntegration

struct SettingsProjectionTests {
    @Test @MainActor func defaultLocalChoiceUsesThePinnedLFM3QADIdentity() throws {
        let choices = AgentUILocalModel.defaults(memoryBytes: 8 * 1_024 * 1_024 * 1_024)
        let choice = try #require(choices.first)
        #expect(choice.id == "lfm3-qad")
        #expect(choice.providerID == "leap.text")
        #expect(choice.repositoryID == LeapTextModel.default.repositoryID)
        #expect(choice.artifactPath == "LFM3-1.7B-QAD-Q4_0.gguf")
        #expect(choice.pinnedModelID == LEAPProviderConnector.modelID(.default))
        let olderRevision = AgentUILocalModel(id: choice.id, title: choice.title, providerID: choice.providerID,
            repositoryID: choice.repositoryID, revision: String(repeating: "a", count: 40),
            artifactPath: choice.artifactPath, downloadBytes: choice.downloadBytes, minimumMemoryBytes: choice.minimumMemoryBytes)
        #expect(olderRevision.pinnedModelID == nil)
    }

    @Test func approvalUsesSchemaTitlesAndRedactsNestedCredentials() {
        let value: JSONValue = .object(["text": .string("Reviewed change"), "credentials": .object(["token": .string("never-display")])])
        let schema: JSONValue = .object(["properties": .object(["text": .object(["title": .string("반영할 내용")])])])
        let preview = AgentUIApprovalPreview.text(value, schema: schema)
        #expect(preview.contains("반영할 내용: Reviewed change"))
        #expect(!preview.contains("never-display"))
    }

    @Test func responseLengthPreservesAuthoredInstructionsAndUsesExistingUserDocument() throws {
        var settings = AgentUISettings(soul: "정체성", user: "# 내 지침\n한국어로 답해 줘.\n", memory: "기억", response: .standard)
        #expect(settings.answerLength == nil)
        settings.setAnswerLength(.concise)
        #expect(settings.instructions == "# 내 지침\n한국어로 답해 줘.\n")
        #expect(settings.answerLength == .concise)
        settings.setAnswerLength(.detailed)
        #expect(settings.instructions == "# 내 지침\n한국어로 답해 줘.\n")
        #expect(!settings.user.contains(AgentUIAnswerLength.concise.directive))
        settings.instructions = "수정한 사용자 지침"
        #expect(settings.answerLength == .detailed)
        #expect(settings.user.hasSuffix("수정한 사용자 지침"))
    }
}
