import Foundation
import Testing
import RunoUI

struct LocalizationTests {
    @Test func stringsUseTheViewLocaleAndKeepProviderNames() {
        let english = AgentUIStrings(locale: Locale(identifier: "en_US"))
        let korean = AgentUIStrings(locale: Locale(identifier: "ko_KR"))
        #expect(english("AI 채팅") == "AI chat")
        #expect(korean("AI 채팅") == "AI 채팅")
        #expect(english("기기 내 AI") == "On-device AI")
        #expect(korean("대화·첨부 자료·지침·기억 외부 전송") == "서버에서 답변")
        #expect(english("provider.connect", "Example AI") == "Connect Example AI")
        #expect(korean("provider.connect", "Example AI") == "Example AI 연결")
        #expect(english("An authored title") == "An authored title")
    }

    @Test func unsupportedLanguagesUseEnglish() {
        #expect(AgentUIStrings(locale: Locale(identifier: "fr_FR"))("다운로드 후 사용") == "Download and use")
    }
}
