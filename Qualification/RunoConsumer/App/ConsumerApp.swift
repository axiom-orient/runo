import SwiftUI
import RunoUIIntegration

@main
struct RunoConsumerApp: App {
    @State private var host: ConsumerHost?
    @State private var failure: String?
    private let arguments = ProcessInfo.processInfo.arguments
    var body: some Scene {
        WindowGroup {
            Group {
                if let host {
                    Group {
                        if arguments.contains("--settings-only") {
                            AgentUISettingsView(controller: host.controller)
                        } else {
                            RunoView(controller: host.controller)
                        }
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
                } else if let failure {
                    ContentUnavailableView("준비하지 못했어요", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else { ProgressView("준비 중") }
            }
            .preferredColorScheme(arguments.contains("--dark") ? .dark : .light)
            .environment(\.locale, arguments.contains("--english") ? Locale(identifier: "en") : Locale(identifier: "ko"))
            .task {
                guard host == nil, failure == nil else { return }
                do { host = try await ConsumerHost.make() }
                catch { failure = error.localizedDescription }
            }
        }
    }
}
