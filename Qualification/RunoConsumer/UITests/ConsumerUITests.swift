import XCTest

@MainActor
final class ConsumerUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testFreeAIRealFirstUseAndHistory() throws {
        try requireLinoLive()
        let app = XCUIApplication()
        app.launchArguments = ["--test-run", "lino-free-live-20261204"]
        app.launch()
        XCTAssertTrue(app.staticTexts["runo.chatTitle"].waitForExistence(timeout: 25))
        XCTAssertFalse(app.staticTexts["제어된 UI 검증 · 실제 추론 아님"].exists)
        if app.buttons["runo.newTask"].exists { app.buttons["runo.newTask"].tap() }
        if app.buttons["runo.connect"].exists {
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "ai-gateway.kilo.ai")).firstMatch.exists)
            let field = input(app); field.tap(); field.typeText("기억할 도시는 강릉입니다. 도시 이름만 답해 주세요.")
            capture("lino-01-first-use-consent")
            app.buttons["runo.connect"].tap()
        } else { request("기억할 도시는 강릉입니다. 도시 이름만 답해 주세요.", in: app) }
        let answer = app.staticTexts["runo.answer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 90))
        XCTAssertTrue(answer.label.contains("강릉"), answer.label)
        request("방금 기억할 도시는 어디였죠? 이름만 답해 주세요.", in: app)
        XCTAssertTrue(app.staticTexts["runo.previousAnswer"].waitForExistence(timeout: 90))
        XCTAssertTrue(answer.label.contains("강릉"), answer.label)
        XCTAssertEqual(app.staticTexts.matching(identifier: "runo.userMessage").count, 2)
        capture("lino-02-real-two-turns")
        app.terminate(); app.launch()
        XCTAssertTrue(answer.waitForExistence(timeout: 25))
        XCTAssertTrue(answer.label.contains("강릉"), answer.label)
        XCTAssertEqual(app.staticTexts.matching(identifier: "runo.userMessage").count, 2)
        capture("lino-03-restored-history")
    }

    func testPreparedQADAndFreeAIKeepOneConversation() throws {
        try requireLinoLive()
        let app = XCUIApplication()
        app.launchArguments = ["--test-run", "qad-live-20261204"]
        app.launch()
        XCTAssertTrue(app.staticTexts["runo.chatTitle"].waitForExistence(timeout: 25))
        if app.buttons["runo.newTask"].exists { app.buttons["runo.newTask"].tap() }
        XCTAssertFalse(app.buttons["runo.localModel.lfm3-qad"].isHittable)
        request("기억할 도시는 부산입니다. 도시 이름만 답해 주세요.", in: app)
        let answer = app.staticTexts["runo.answer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 120)); XCTAssertTrue(answer.label.contains("부산"), answer.label)
        capture("lino-04-prepared-qad")
        menu("connections", in: app)
        let free = app.buttons["runo.provider.lino.kilo"]
        XCTAssertTrue(free.waitForExistence(timeout: 10)); free.tap()
        if app.buttons["runo.connect"].waitForExistence(timeout: 5) { app.buttons["runo.connect"].tap() }
        let chat = expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: app.staticTexts["runo.chatTitle"])
        wait(for: [chat], timeout: 60)
        XCTAssertEqual(app.staticTexts.matching(identifier: "runo.userMessage").count, 1)
        request("방금 기억할 도시는 어디였죠? 이름만 답해 주세요.", in: app)
        XCTAssertTrue(app.staticTexts["runo.previousAnswer"].waitForExistence(timeout: 90))
        XCTAssertTrue(answer.label.contains("부산"), answer.label)
        capture("lino-05-qad-to-free-history")
        menu("connections", in: app)
        let local = app.buttons["runo.provider.leap.text"]
        XCTAssertTrue(local.waitForExistence(timeout: 10)); local.tap()
        let returned = expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: app.staticTexts["runo.chatTitle"])
        wait(for: [returned], timeout: 40)
        request("기억할 도시를 한 단어로 답해 주세요.", in: app)
        let third = expectation(for: NSPredicate(format: "count == 3"), evaluatedWith: app.staticTexts.matching(identifier: "runo.userMessage"))
        wait(for: [third], timeout: 120)
        let previous = expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: app.staticTexts.matching(identifier: "runo.previousAnswer"))
        wait(for: [previous], timeout: 120)
        XCTAssertTrue(answer.label.contains("부산"), answer.label)
        capture("lino-06-returned-to-qad")
    }

    func testFreeAIRealCancellationDoesNotReplay() throws {
        try requireLinoLive()
        let app = XCUIApplication()
        app.launchArguments = ["--test-run", "lino-cancel-live-20261204"]
        app.launch()
        XCTAssertTrue(app.staticTexts["runo.chatTitle"].waitForExistence(timeout: 25))
        if app.buttons["runo.connect"].exists { app.buttons["runo.connect"].tap() }
        let ready = expectation(for: NSPredicate(format: "hittable == true"), evaluatedWith: input(app))
        wait(for: [ready], timeout: 40)
        request("안녕이라고만 답해 주세요.", in: app)
        XCTAssertTrue(app.staticTexts["runo.answer"].waitForExistence(timeout: 90))
        request("한국의 여행지 12곳을 각각 한 문장씩 설명해 주세요.", in: app)
        let stop = app.buttons["runo.stop"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5)); stop.tap()
        XCTAssertTrue(stop.waitForNonExistence(timeout: 30))
        let end = app.buttons["응답 대기 종료"]
        if end.exists { end.tap(); XCTAssertTrue(end.waitForNonExistence(timeout: 20)) }
        XCTAssertEqual(app.staticTexts.matching(identifier: "runo.userMessage").count, 2)
        capture("lino-07-cancelled-with-history")
    }

    func testExistingChatGPTCompletedReply() throws {
        guard ProcessInfo.processInfo.environment["RUNO_CHATGPT_DEVICE_LIVE"] == "1" else { throw XCTSkip("Existing-account opt-in required") }
        verifyLiveChat(existingChatGPT: true)
    }

    func testAppleIntelligenceTwoTurnReply() throws {
        guard ProcessInfo.processInfo.environment["RUNO_APPLE_DEVICE_LIVE"] == "1" else { throw XCTSkip("Apple Intelligence opt-in required") }
        verifyLiveChat(existingChatGPT: false)
    }

    private func verifyLiveChat(existingChatGPT: Bool) {
        executionTimeAllowance = 400
        let id = UUID().uuidString
        let suffix = String(id.prefix(8))
        let base = ["--test-run", "chat-" + id] + (existingChatGPT ? ["--use-existing-account"] : [])
        let expectedEvent = existingChatGPT ? "verification-existing-chatgpt-completed" : "verification-two-turn-chat"
        let expectedAnswer = existingChatGPT ? "RUNO-" + suffix : suffix
        let app = XCUIApplication()
        app.launchArguments = base + [existingChatGPT ? "--existing-chatgpt-verification" : "--apple-chat-verification"]
        app.launch()
        let verdict = app.staticTexts["consumer.chatVerification"]
        XCTAssertTrue(verdict.waitForExistence(timeout: 300))
        XCTAssertEqual(verdict.label, expectedEvent)
        func readVisibleConversation() {
            let answer = app.staticTexts["runo.answer"]
            XCTAssertTrue(answer.waitForExistence(timeout: 30))
            XCTAssertEqual(answer.label.trimmingCharacters(in: .whitespacesAndNewlines), expectedAnswer)
            XCTAssertEqual(app.staticTexts.matching(identifier: "runo.userMessage").count, existingChatGPT ? 1 : 2)
        }
        readVisibleConversation()
        app.terminate()
        app.launchArguments = base
        app.launch()
        readVisibleConversation()
    }

    private func requireLinoLive() throws {
        guard ProcessInfo.processInfo.environment["RUNO_LINO_DEVICE_LIVE"] == "1" else { throw XCTSkip("Explicit free-service physical-device opt-in required") }
        executionTimeAllowance = 300
    }

    func testLFM3QADRealTwoTurnChat() throws {
        guard ProcessInfo.processInfo.environment["RUNO_QAD_DEVICE_LIVE"] == "1" else {
            throw XCTSkip("Requires explicit physical-device model download and inference opt-in.")
        }
        executionTimeAllowance = 900
        let app = XCUIApplication()
        app.launchArguments = ["--test-run", "qad-live-20261204"]
        app.launch()
        XCTAssertTrue(app.staticTexts["runo.chatTitle"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["제어된 UI 검증 · 실제 추론 아님"].exists)
        menu("connections", in: app)
        let candidates = app.buttons.matching(identifier: "runo.localModel.lfm3-qad")
        XCTAssertTrue(candidates.firstMatch.waitForExistence(timeout: 15))
        let qad = try XCTUnwrap(candidates.allElementsBoundByIndex.first { $0.isHittable },
                               "The visible model sheet must expose the QAD action.")
        reveal(qad, in: app)
        capture("qad-01-real-model")
        qad.tap()
        let ready = expectation(for: NSPredicate(format: "hittable == true"),
                                evaluatedWith: app.staticTexts["runo.chatTitle"])
        wait(for: [ready], timeout: 600)
        request("기억할 장소는 제주도입니다. 장소 이름만 답해 주세요.", in: app)
        let answer = app.staticTexts["runo.answer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 120))
        XCTAssertTrue(answer.label.contains("제주"), answer.label)
        capture("qad-02-first-answer")
        request("방금 말한 장소가 어디였죠? 한 문장으로 답해 주세요.", in: app)
        XCTAssertTrue(app.staticTexts["runo.previousAnswer"].waitForExistence(timeout: 120))
        XCTAssertTrue(answer.waitForExistence(timeout: 120))
        XCTAssertTrue(answer.label.contains("제주"), answer.label)
        XCTAssertEqual(app.staticTexts.matching(identifier: "runo.userMessage").count, 2)
        capture("qad-03-follow-up")
    }

    func testSharedChatTranscriptHistoryAndSettingsRestore() throws {
        let app = launch()
        XCTAssertEqual(app.staticTexts["runo.chatTitle"].label, "AI 채팅")
        XCTAssertFalse(app.staticTexts["느긋했던 주말"].exists)
        XCTAssertFalse(app.staticTexts["선택한 원문"].exists)
        capture("shared-01-empty-chat")
        request("Hello", in: app)
        XCTAssertTrue(app.staticTexts["runo.answer"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts.matching(identifier: "runo.userMessage").count, 1)
        request("Shorter please", in: app)
        let last = app.staticTexts["runo.answer"]
        let response = expectation(for: NSPredicate(format: "label CONTAINS %@", "핵심만"), evaluatedWith: last)
        wait(for: [response], timeout: 15)
        XCTAssertEqual(app.staticTexts.matching(identifier: "runo.userMessage").count, 2)
        XCTAssertEqual(app.staticTexts.matching(identifier: "runo.previousAnswer").count, 1)
        capture("shared-02-two-turn-chat")

        let draft = input(app); draft.tap(); draft.typeText("Keep this draft")
        menu("soul", in: app)
        let soul = app.textViews["runo.soul"]
        XCTAssertTrue(soul.waitForExistence(timeout: 8))
        soul.tap(); soul.typeText("\nKeep it clear."); soul.tap()
        XCTAssertTrue(app.buttons["runo.editorSave"].isHittable)
        capture("focused-03-soul-keyboard")
        app.buttons["runo.editorSave"].tap()
        XCTAssertTrue(app.staticTexts["runo.chatTitle"].waitForExistence(timeout: 8))
        XCTAssertEqual(draft.value as? String, "Keep this draft")
        app.terminate(); app.launch()
        XCTAssertTrue(app.staticTexts["runo.answer"].waitForExistence(timeout: 12))
        XCTAssertEqual(app.staticTexts.matching(identifier: "runo.userMessage").count, 2)
        menu("soul", in: app)
        XCTAssertTrue(app.textViews["runo.soul"].waitForExistence(timeout: 8))
        XCTAssertTrue((app.textViews["runo.soul"].value as? String)?.contains("Keep it clear.") == true)
        app.buttons["runo.editorCancel"].tap()
        app.buttons["runo.newTask"].tap()
        XCTAssertTrue(app.staticTexts["무엇을 도와드릴까요?"].waitForExistence(timeout: 5))
        app.buttons["runo.history"].tap()
        let conversation = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Hello")).firstMatch
        XCTAssertTrue(conversation.waitForExistence(timeout: 5))
        capture("shared-04-conversations")
        conversation.tap()
        XCTAssertTrue(app.staticTexts["runo.answer"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts.matching(identifier: "runo.userMessage").count, 2)
    }

    func testSharedSkillDocuments() throws {
        let app = launch(extra: ["--dark", "--skill-editor-ui"])
        menu("skills", in: app)
        let skill = app.buttons["runo.skill.qualification-skill"]
        XCTAssertTrue(skill.waitForExistence(timeout: 8))
        capture("localized-04-skills-dark")
        skill.tap()
        XCTAssertTrue(app.textViews["runo.skillDocument"].waitForExistence(timeout: 8))
        capture("simple-skill-document")
        app.buttons["runo.editorCancel"].tap()
        app.buttons["runo.skillFiles.qualification-skill"].tap()
        let reference = app.buttons["runo.skillFile.references/rules.md"]
        reveal(reference, in: app); reference.tap()
        let editor = app.textViews["runo.skillDocument"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap(); editor.typeText("\nEdited in the common UI."); editor.tap()
        XCTAssertTrue(app.buttons["runo.editorSave"].isHittable)
        capture("focused-05-skill-reference-keyboard")
        app.buttons["runo.editorSave"].tap()
        XCTAssertTrue(reference.waitForExistence(timeout: 8))
        reference.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertTrue((editor.value as? String)?.contains("Edited in the common UI.") == true)
        app.buttons["runo.editorCancel"].tap()
    }

    func testSharedOnboardingRetainsMessageWithoutDocument() throws {
        let app = launch(extra: ["--unavailable-ui"])
        XCTAssertTrue(app.buttons["runo.connect"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["runo.chatTitle"].label, "AI 채팅")
        XCTAssertFalse(app.buttons["runo.submit"].isEnabled)
        let draft = input(app); draft.tap(); draft.typeText("Retain this message"); draft.tap()
        let keyboard = app.keyboards.firstMatch
        capture("focused-06-onboarding-keyboard")
        XCTAssertTrue(keyboard.isHittable)
        XCTAssertLessThan(keyboard.frame.minY, app.frame.maxY - 80)
        let connect = app.buttons["runo.connect"]
        XCTAssertTrue(connect.isHittable)
        XCTAssertLessThanOrEqual(connect.frame.maxY, app.keyboards.firstMatch.frame.minY)
        menu("connections", in: app)
        XCTAssertTrue(app.buttons["runo.provider.chatgpt.subscription"].waitForExistence(timeout: 8))
        capture("focused-07-accounts-models")
        app.buttons["runo.provider.chatgpt.subscription"].tap()
        XCTAssertTrue(app.buttons["runo.connect"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["runo.remoteDisclosure"].exists)
        capture("focused-08-connection")
    }

    func testStandaloneSettingsOwnsItsNavigation() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--controlled-ui", "--settings-only", "--test-run", UUID().uuidString]
        app.launch()
        let soul = app.buttons["runo.settings.soul"]
        XCTAssertTrue(soul.waitForExistence(timeout: 12))
        capture("simple-standalone-settings")
        soul.tap()
        XCTAssertTrue(app.textViews["runo.soul"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["runo.editorCancel"].isHittable)
        capture("simple-standalone-soul")
    }

    func testPreparedModelSelectionReturnsDirectlyToChat() throws {
        let app = launch()
        let draft = input(app); draft.tap(); draft.typeText("Keep input")
        menu("connections", in: app)
        let model = app.buttons["runo.model.qualification-alternate"]
        XCTAssertTrue(model.waitForExistence(timeout: 8))
        capture("simple-model-selection")
        model.tap()
        let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: model)
        wait(for: [closed], timeout: 8)
        XCTAssertTrue(app.staticTexts["runo.chatTitle"].isHittable)
        XCTAssertEqual(draft.value as? String, "Keep input")
        capture("simple-model-selected-chat")
    }

    func testEnglishLocalModelsIncludeAppleAndDownloads() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--english", "--test-run", UUID().uuidString]
        app.launch()
        XCTAssertTrue(app.staticTexts["runo.chatTitle"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["runo.chatTitle"].label, "AI chat")
        menu("connections", in: app)
        XCTAssertTrue(app.buttons["runo.localModel.lfm3"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["LFM3 1.7B"].exists)
        XCTAssertTrue(app.buttons["runo.provider.apple.foundation-models"].exists)
        XCTAssertTrue(app.staticTexts["On-device AI"].exists)
        capture("localized-on-device-models")
    }

    private func menu(_ target: String, in app: XCUIApplication) {
        app.buttons["runo.settingsButton"].tap()
        let item = app.buttons["runo.menu.\(target)"]
        XCTAssertTrue(item.waitForExistence(timeout: 5)); item.tap()
    }

    private func launch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["--controlled-ui", "--test-run", UUID().uuidString] + extra
        app.launch()
        XCTAssertTrue(app.staticTexts["runo.chatTitle"].waitForExistence(timeout: 15))
        return app
    }
    private func input(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "runo.request").firstMatch
    }
    private func request(_ value: String, in app: XCUIApplication) {
        let field = input(app); XCTAssertTrue(field.waitForExistence(timeout: 5)); field.tap(); field.typeText(value)
        XCTAssertTrue(app.buttons["runo.submit"].isEnabled, app.debugDescription)
        app.buttons["runo.submit"].tap()
    }
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if element.isHittable, element.frame.maxY < app.frame.maxY - 50, element.frame.minY > 120 { return }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: element.frame.maxY > app.frame.maxY - 50 ? 0.7 : 0.3))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: element.frame.maxY > app.frame.maxY - 50 ? 0.3 : 0.7))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        XCTAssertTrue(element.isHittable)
    }
    private func capture(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
        let tree = XCTAttachment(string: XCUIApplication().debugDescription); tree.name = name + "-ui"; tree.lifetime = .keepAlways; add(tree)
    }
}
