import Foundation
import Testing
import RunoUIIntegration
import LanguageModelRuntime

@MainActor
struct NativeInferenceTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNO_LOCAL_MODEL_LIVE"] == "1"))
    func realOnDeviceRunThroughPublicController() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("runo-ui-live-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let controller = try AgentUIController.onDevice(dataDirectory: root,
            context: AgentUIContext(id: "public-sample", revision: "1", title: "주말 기록", content: "공원에서 산책하고 책을 읽었다. 편안한 주말이었다."))
        await controller.open()
        print("NATIVE_UI_LIVE_READINESS: \(String(describing: controller.availability))")
        try #require(controller.availability == .available, "Real on-device model unavailable; no fixture replacement permitted.")
        controller.draft = "원문을 바탕으로 짧은 한 문장으로 정리해 주세요."
        controller.submit()
        let deadline = ContinuousClock.now.advanced(by: .seconds(100))
        while controller.isBusy, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        if controller.isBusy { controller.stop() }
        while controller.isBusy { try await Task.sleep(for: .milliseconds(50)) }
        #expect(controller.errorMessage == nil)
        #expect(controller.snapshot?.status == .completed)
        let output = try #require(controller.output)
        #expect(!output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(controller.approval == nil)
        #expect(controller.recentSessions.count == 1)
        print("NATIVE_UI_LIVE_RESULT: \(output)")
    }
}
