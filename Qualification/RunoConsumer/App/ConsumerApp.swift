#if DEBUG
import SwiftUI
import RunoUIIntegration

/// Explicit diagnostic launches only. Normal launches always enter RunoApp.
struct ConsumerApp: View {
    static var requested: Bool {
        ProcessInfo.processInfo.arguments.contains { flag in
            flag.hasSuffix("-verification") || flag.hasPrefix("--selection-") ||
                ["--controlled-ui", "--settings-only", "--unavailable-ui", "--test-run", "--account-status-only",
                 "--use-existing-account", "--document-ui", "--skill-editor-ui"].contains(flag)
        }
    }
    @State private var host: ConsumerHost?
    @State private var status: String?
    @State private var failure: String?
    private let arguments = ProcessInfo.processInfo.arguments
    var body: some View {
        Group {
            if let status { Text(verbatim: status) }
            else if let host {
                Group {
                    if arguments.contains("--settings-only") { AgentUISettingsView(controller: host.controller) }
                    else { RunoView(controller: host.controller) }
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    if let event = host.verificationEvent {
                        Text(verbatim: event).font(.caption2).accessibilityIdentifier("consumer.chatVerification")
                    }
                    if arguments.contains("--existing-chatgpt-verification"), let error = host.error {
                        Text(error).font(.caption).accessibilityIdentifier("consumer.existingAccountError")
                    }
                    if host.controlled {
                        VStack(spacing: 2) {
                            Text("제어된 UI 검증 · 실제 추론 아님").font(.caption)
                            if let count = host.fixtureWrites {
                                Text("원문 반영 \(count)회").font(.caption2).accessibilityIdentifier("consumer.writeCount")
                            }
                        }.frame(maxWidth: .infinity).padding(6).background(.yellow.opacity(0.15))
                    }
                }
                .onChange(of: host.controller.isBusy) { _, busy in
                    if !busy { Task { await host.refreshEvidence() } }
                }
                .task { await host.runRequestedVerification() }
                .onChange(of: host.controller.isConnecting) { _, _ in Task { await host.recordState(event: "connection") } }
                .onChange(of: host.controller.isOpening) { _, opening in
                    if !opening { Task { await host.recordState(event: "opened") } }
                }
            } else if let failure { Text(verbatim: failure) }
            else { ProgressView() }
        }
        .preferredColorScheme(arguments.contains("--dark") ? .dark : .light)
        .environment(\.locale, arguments.contains("--english") ? Locale(identifier: "en") : Locale(identifier: "ko"))
        .task {
            guard host == nil, status == nil, failure == nil else { return }
            do {
                if arguments.contains("--account-status-only") { status = try await ConsumerHost.checkAccountStatus() }
                else { host = try await ConsumerHost.make() }
            } catch { failure = error.localizedDescription }
        }
    }
}
#endif
