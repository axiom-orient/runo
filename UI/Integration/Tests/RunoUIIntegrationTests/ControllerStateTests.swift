import Foundation
import Observation
import Testing
import Runo
import RunoManager
import LanguageModelCore
import LanguageModelRuntime
import ModelHub
@testable import RunoChatUI
import RunoUIIntegration

@MainActor @Suite(.serialized)
struct ControllerStateTests {
    @Test func cancelledDownloadKeepsItsPublishedModelWithoutRepeatingInstallation() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let backend = ControlledDownloadBackend()
        let connector = ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "downloadable", displayName: "Download test", kind: .onDevice),
            availability: { await backend.published ? .available : .unavailable("Not installed") },
            models: { await backend.models() }, acquireRuntime: { _ in throw CocoaError(.featureUnsupported) })
        let preset = downloadPreset()
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(ControlledClient(turns: []), extra: [connector]),
            localModels: [preset], modelInstaller: try HubModelInstaller(backends: [backend]), physicalMemoryBytes: 8_000_000_000)
        await controller.open(); controller.draft = "Keep this message"
        let operation = Task { await controller.downloadAndUse(preset) }
        try await wait { controller.modelDownload?.progress?.completedBytes == 128 }
        await controller.cancelPreparation(providerID: preset.providerID, attemptID: controller.connectionAttemptID)
        #expect(await operation.value == false)
        #expect(controller.installedModel(for: preset) != nil)
        #expect(controller.definition?.provider.providerID == "local")
        #expect(controller.draft == "Keep this message")
        #expect(await backend.installs == 1)
        #expect(await controller.downloadAndUse(preset))
        #expect(await backend.installs == 1)
        #expect(controller.definition?.provider.providerID == "downloadable")
    }

    @Test func memoryAdmissionRejectsDownloadBeforeAnyEffect() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let backend = ControlledDownloadBackend()
        let connector = ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "downloadable", displayName: "Download test", kind: .onDevice),
            availability: { .unavailable("Not installed") }, models: { [] }, acquireRuntime: { _ in throw CocoaError(.featureUnsupported) })
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(ControlledClient(turns: []), extra: [connector]),
            localModels: [downloadPreset()], modelInstaller: try HubModelInstaller(backends: [backend]), physicalMemoryBytes: 1)
        await controller.open()
        #expect(await controller.downloadAndUse(downloadPreset()) == false)
        #expect(await backend.installs == 0)
        #expect(controller.definition?.provider.providerID == "local")
    }

    private func downloadPreset() -> AgentUILocalModel {
        .init(id: "download-test", title: "Download test", providerID: "downloadable", repositoryID: "acme/model",
              revision: String(repeating: "a", count: 40), downloadBytes: 128, minimumMemoryBytes: 4_000_000_000)
    }

    @Test func explicitProviderChangePreservesAutomaticAdmission() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let first = ControlledClient(turns: [])
        let second = ControlledClient(turns: [], providerID: "second")
        let connector = ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "second", displayName: "Second", kind: .onDevice),
            availability: { .available }, models: { [second.modelDescriptor!] }, acquireRuntime: { _ in
                .owned(try ModelRuntime(id: ModelRuntimeID(rawValue: UUID().uuidString), client: second,
                    descriptor: second.modelDescriptor, cleanup: {}))
            })
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(first, extra: [connector]))
        _ = try await controller.manager.createAgent(
            id: "primary", name: "Runo", provider: .init(providerID: "local", modelID: "controlled"),
            allowsAutomaticProviderSelection: true)
        await controller.open()
        #expect(controller.definition?.allowsAutomaticProviderSelection == true)
        #expect(await controller.useProvider(try .init(providerID: "second", modelID: "controlled"), openURL: { _ in false }))
        #expect(controller.definition?.provider.providerID == "second")
        #expect(controller.definition?.allowsAutomaticProviderSelection == true)
        #expect(try await controller.manager.definition(agentID: "primary").allowsAutomaticProviderSelection == true)
    }

    @Test func activeModelReadsTheConversationSnapshotNotTheDefinition() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let remote = ControlledClient(turns: [ModelTurn(content: "Remote answer")], providerID: "remote", modelID: "remote-model")
        let local = ControlledClient(turns: [], modelID: "local-model")
        let connector = ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "remote", displayName: "Remote", kind: .onDevice),
            availability: { .available }, models: { [remote.modelDescriptor!] }, acquireRuntime: { _ in
                .owned(try ModelRuntime(id: ModelRuntimeID(rawValue: UUID().uuidString), client: remote,
                    descriptor: remote.modelDescriptor, cleanup: {}))
            })
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(local, extra: [connector]))
        _ = try await controller.manager.createAgent(
            id: "primary", name: "Runo", provider: .init(providerID: "remote", modelID: "remote-model"))
        _ = try await controller.manager.run(agentID: "primary", input: "Hello")
        _ = try await controller.manager.selectProvider(
            agentID: "primary", .init(providerID: "local", modelID: "local-model"))
        await controller.open()
        #expect(controller.snapshot?.providerID == "remote")
        #expect(controller.definition?.provider.modelID == "local-model")
        #expect(controller.activeModelID == "remote-model")
    }

    @Test func providerSelectionReturnsOnlyTheVerifiedSelection() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let remote = ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "remote", displayName: "Remote", kind: .remote),
            availability: { .authenticationRequired }, models: { [] },
            acquireRuntime: { _ in throw CocoaError(.fileReadUnknown) })
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(ControlledClient(turns: []), extra: [remote]))
        await controller.open(); controller.draft = "Keep input"
        let chosen = try ModelProviderSelection(providerID: "local", modelID: "controlled")
        #expect(await controller.useProvider(chosen, openURL: { _ in false }))
        #expect(controller.definition?.provider == chosen)
        #expect(!controller.isConnecting)
        #expect(await controller.useProvider(try ModelProviderSelection(providerID: "remote"), openURL: { _ in false }) == false)
        #expect(controller.definition?.provider == chosen)
        #expect(controller.draft == "Keep input")
    }

    @Test func changingModelsSendsThePreservedDraftInTheSameConversation() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let first = ControlledClient(turns: [ModelTurn(content: "First model")])
        let second = ControlledClient(turns: [ModelTurn(content: "Second model")], providerID: "second")
        let provider = ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "second", displayName: "Second", kind: .onDevice),
            availability: { .available }, models: { [second.modelDescriptor!] }, acquireRuntime: { _ in
                .owned(try ModelRuntime(id: ModelRuntimeID(rawValue: UUID().uuidString), client: second,
                    descriptor: second.modelDescriptor, cleanup: {}))
            })
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(first, extra: [provider]))
        await controller.open(); controller.draft = "First request"; controller.submit(); try await settled(controller)
        let original = try #require(controller.snapshot)
        controller.draft = "Preserved request"
        #expect(await controller.useProvider(try ModelProviderSelection(providerID: "second", modelID: "controlled"),
            continueRequest: true, openURL: { _ in false }))
        try await settled(controller)
        #expect(controller.output == "Second model")
        #expect(controller.snapshot?.providerID == "second")
        #expect(controller.snapshot?.sessionID == original.sessionID)
        #expect(await second.requests.first?.messages.last?.content == "Preserved request")
        #expect(await controller.selectConversation(original.sessionID))
        #expect(controller.output == "Second model")
        #expect(controller.snapshot?.messages.contains { $0.role == .assistant && $0.content == "First model" } == true)
    }

    @Test func restoredAndSelectedConversationsUseTheirOwnProviderReadiness() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let probe = PreparationProbe(); await probe.prepare()
        let remote = ControlledClient(turns: [ModelTurn(content: "Saved remote answer")], providerID: "remote")
        let connector = ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "remote", displayName: "Remote", kind: .remote),
            availability: { await probe.ready ? .available : .authenticationRequired },
            models: { [remote.modelDescriptor!] }, acquireRuntime: { _ in
                .owned(try ModelRuntime(id: ModelRuntimeID(rawValue: UUID().uuidString), client: remote,
                    descriptor: remote.modelDescriptor, cleanup: {}))
            })
        let controller = AgentUIController(dataStore: .directory(root),
            providers: try registry(ControlledClient(turns: [ModelTurn(content: "Local answer")]), extra: [connector]))
        _ = try await controller.manager.createAgent(id: "primary", name: "Runo", provider: .init(providerID: "remote"))
        let saved = try await controller.manager.run(agentID: "primary", input: "Remote question")
        _ = try await controller.manager.selectProvider(agentID: "primary", .init(providerID: "local"))
        await probe.reset()

        await controller.open(); controller.draft = "Keep this draft"
        #expect(controller.snapshot?.sessionID == saved.snapshot.sessionID)
        #expect(controller.currentProvider?.id == "remote")
        #expect(controller.availability == .authenticationRequired)
        #expect(!controller.canSubmit)

        controller.newTask()
        #expect(controller.currentProvider?.id == "local")
        #expect(controller.availability == .available)
        #expect(controller.canSubmit)
        controller.submit(); try await settled(controller)
        let localID = try #require(controller.snapshot?.sessionID)
        #expect(controller.output == "Local answer")

        #expect(await controller.selectConversation(saved.snapshot.sessionID))
        #expect(controller.availability == .authenticationRequired)
        #expect(controller.output == "Saved remote answer")
        #expect(await controller.selectConversation(localID))
        #expect(controller.availability == .available)
    }

    @Test(arguments: [false, true])
    func reopeningAnUnavailableSelectionNeverSwitchesToAnotherReadyProvider(savedConversation: Bool) async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let probe = PreparationProbe(); await probe.prepare()
        let remote = ControlledClient(turns: [ModelTurn(content: "Saved answer")], providerID: "remote")
        let local = ControlledClient(turns: [])
        let connector = ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "remote", displayName: "Remote", kind: .remote),
            availability: { await probe.ready ? .available : .authenticationRequired },
            models: { [remote.modelDescriptor!] }, acquireRuntime: { _ in
                .owned(try ModelRuntime(id: ModelRuntimeID(rawValue: UUID().uuidString), client: remote,
                    descriptor: remote.modelDescriptor, cleanup: {}))
            })
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(local, extra: [connector]))
        let selection = try ModelProviderSelection(providerID: "remote", modelID: "controlled")
        _ = try await controller.manager.createAgent(id: "primary", name: "Runo", provider: selection,
            allowsAutomaticProviderSelection: true)
        let saved = savedConversation ? try await controller.manager.run(agentID: "primary", input: "Saved question") : nil
        await probe.reset()
        controller.draft = "Keep this draft"
        await controller.open()
        await controller.open()
        #expect(controller.definition?.provider == selection)
        #expect(try await controller.manager.definition(agentID: "primary").provider == selection)
        #expect(controller.snapshot == saved?.snapshot)
        #expect(controller.availability == .authenticationRequired)
        #expect(!controller.canSubmit)
        #expect(controller.draft == "Keep this draft")
        #expect(await local.requests.isEmpty)
    }

    @Test func rejectedDocumentSaveDoesNotPoisonChatSettingsAndCanBeCorrected() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(ControlledClient(turns: [ModelTurn(content: "Still working")])))
        await controller.open()
        let original = try #require(controller.settings?.soul)
        await #expect(throws: (any Error).self) {
            try await controller.saveSettingsDocument(.soul, original: original, text: "")
        }
        #expect(controller.settings?.soul == original)
        #expect(!controller.hasUnsavedSettings)
        #expect(try await controller.manager.soul(agentID: "primary") == original)
        controller.draft = "Continue chatting"
        controller.submit(); try await settled(controller)
        #expect(controller.output == "Still working")
        try await controller.saveSettingsDocument(.soul, original: original, text: "Preserve the supplied facts.")
        #expect(controller.settings?.soul == "Preserve the supplied facts.")
        #expect(!controller.hasUnsavedSettings)
    }

    @Test func staleDocumentEditorCannotReplaceSavedSettings() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(ControlledClient(turns: [])))
        await controller.open()
        let original = try #require(controller.settings?.soul)
        try await controller.saveSettingsDocument(.soul, original: original, text: "First editor")
        await #expect(throws: (any Error).self) {
            try await controller.saveSettingsDocument(.soul, original: original, text: "Stale editor")
        }
        #expect(controller.settings?.soul == "First editor")
        #expect(try await controller.manager.soul(agentID: "primary") == "First editor")
        #expect(!controller.hasUnsavedSettings)
    }

    @Test func missingConversationKeepsTheCurrentSessionAndItsNextTurn() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(ControlledClient(turns: [ModelTurn(content: "First"), ModelTurn(content: "Second")])))
        await controller.open()
        controller.draft = "Hello"; controller.submit(); try await settled(controller)
        let first = try #require(controller.snapshot)
        #expect(await controller.selectConversation("missing-conversation") == false)
        #expect(controller.snapshot == first)
        #expect(controller.errorMessage != nil)
        controller.draft = "Follow up"; controller.submit(); try await settled(controller)
        #expect(controller.snapshot?.sessionID == first.sessionID)
        #expect(controller.output == "Second")
    }

    @Test func initialCharacterBelongsOnlyToTheNewAgent() async throws {
        let root = directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let providers = try registry(ControlledClient(turns: []))
        let response = try AgentResponseConfiguration(character: .init(name: "Guide", personality: "curious"))
        let character = AgentUIController(dataStore: .directory(root), providers: providers,
            knowledgeOwnership: .conversationOnly, initialResponse: response, agentID: "guide")
        await character.open()
        #expect(character.settings?.response.character?.name == "Guide")
        #expect(character.settings?.memory == nil)
        let reopened = AgentUIController(dataStore: .directory(root), providers: providers, agentID: "guide")
        await reopened.open()
        #expect(reopened.settings?.response == response)
        let general = AgentUIController(dataStore: .directory(root), providers: providers, agentID: "work")
        await general.open()
        #expect(general.settings?.response == .standard)
        #expect(general.settings?.memory == "")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNO_HISTORY_PROFILE"] == "1"))
    func profileDurableResponseAndHistoryControls() async throws {
        let warmup = 3, samples = 21
        let prompt = "Profile one response", answer = "Synthetic reply."
        let current = source("2")
        let different = AgentUIContext(id: "other-doc", revision: "2", title: "Other", content: "Synthetic context.")
        for seedCount in [0, 10, 52] {
            let root = directory()
            defer { try? FileManager.default.removeItem(at: root) }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let store = AgentDataStore.directory(root)
            let client = ControlledClient(turns: Array(repeating: ModelTurn(content: answer),
                                                         count: seedCount + warmup + samples))
            let providers = try registry(client)
            let controller = AgentUIController(dataStore: store, providers: providers, context: current)
            let selection = try ModelProviderSelection(providerID: "local", modelID: "controlled")
            for id in ["primary", "other"] {
                _ = try await controller.manager.createAgent(id: id, name: id, provider: selection,
                                                              knowledgeOwnership: .conversationOnly)
            }

            // Build the raw page through the same Manager/SQLite path as real conversations.
            // Keep the expected membership independent of the history read under measurement.
            let activeID = "0-profile-active"
            var visibleIDs: Set<String> = []
            for index in 0..<seedCount {
                let active = index == seedCount - 1
                let id = active ? activeID : String(format: "profile-row-%03d", index)
                let scope: AgentUIContext? = active ? current : [source("1"), different, current, nil][index % 4]
                let agent = !active && index % 4 == 2 ? "other" : "primary"
                let metadata = scope.map { [AgentUIController.contextMetadataKey: $0.identity] } ?? [:]
                _ = try await controller.manager.run(agentID: agent, input: prompt, sessionID: id,
                                                     title: id, metadata: metadata)
                if active || index % 4 == 0 { visibleIDs.insert(id) }
            }
            let initialPage = try await store.storage.sessions(limit: 50, offset: 0)
            try #require(initialPage.count == min(seedCount, 50))
            let expectedInitial = initialPage.filter { visibleIDs.contains($0.sessionID) }

            // Reopen new controllers over the same store, without onboarding or file copies.
            var opening: [Duration] = []
            for index in 0..<(warmup + samples) {
                let reopened = AgentUIController(dataStore: store, providers: providers, context: current)
                let start = ContinuousClock.now
                await reopened.open()
                let elapsed = start.duration(to: ContinuousClock.now)
                try #require(!reopened.isOpening && reopened.errorMessage == nil && reopened.settingsError == nil)
                try #require(reopened.snapshot?.sessionID == (seedCount == 0 ? nil : activeID))
                try #require(reopened.recentSessions == expectedInitial)
                try #require(reopened.hasMoreHistory == (initialPage.count == 50))
                if index >= warmup { opening.append(elapsed) }
            }

            await controller.open()
            var visible: [Duration] = [], controls: [Duration] = [], historyTail: [Duration] = []
            for index in 0..<(warmup + samples) {
                controller.draft = prompt
                try #require(controller.canSubmit)
                let previous = controller.snapshot
                let start = ContinuousClock.now
                controller.submit()
                try #require(controller.isBusy)

                // The MainActor task cannot run until this caller suspends. Capture willSet
                // time, not when this test task next gets scheduled (no sleep polling).
                let response = observeNextHistoryChange { _ = controller.snapshot }
                let ready = observeNextHistoryChange { _ = controller.isBusy }
                let deadline = Task {
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                    response.continuation.finish()
                    ready.continuation.finish()
                }
                defer { deadline.cancel() }
                var responses = response.stream.makeAsyncIterator(), controlsReady = ready.stream.makeAsyncIterator()
                let observedResponse = await responses.next(), observedReady = await controlsReady.next()
                let responseAt = try #require(observedResponse), readyAt = try #require(observedReady)
                try #require(start <= responseAt && responseAt <= readyAt)
                try #require(!controller.isBusy && controller.pendingPrompt == nil && controller.errorMessage == nil)
                let snapshot = try #require(controller.snapshot)
                try #require(snapshot.status == .completed && controller.output == answer)
                try #require(snapshot.messages.last?.role == .assistant)
                if let previous {
                    try #require(snapshot.sessionID == previous.sessionID && snapshot.revision > previous.revision)
                    try #require(snapshot.messages.count == previous.messages.count + 2)
                }
                controller.draft = prompt
                try #require(controller.canSubmit)
                if index >= warmup {
                    visible.append(start.duration(to: responseAt))
                    controls.append(start.duration(to: readyAt))
                    historyTail.append(responseAt.duration(to: readyAt))
                }
            }
            let selected = try #require(controller.snapshot?.sessionID)
            if seedCount == 0 { visibleIDs.insert(selected) }
            else { try #require(selected == activeID) }
            let finalPage = try await store.storage.sessions(limit: 50, offset: 0)
            try #require(finalPage.count == max(1, initialPage.count))
            try #require(controller.recentSessions == finalPage.filter { visibleIDs.contains($0.sessionID) })
            if controller.hasMoreHistory {
                let next = try await store.storage.sessions(limit: 50, offset: 50)
                try #require(next.count == 2)
                await controller.loadMoreHistory()
                try #require(!controller.hasMoreHistory && controller.settingsError == nil)
                try #require(controller.recentSessions == (finalPage + next).filter { visibleIDs.contains($0.sessionID) })
            }
            let count = await client.requests.count
            try #require(count == seedCount + warmup + samples)
            print("RUNO_HISTORY open_rows=\(initialPage.count) submit_rows=\(finalPage.count) n=\(samples) " +
                  "p50/p95_ms open=\(historyQuantiles(opening)) response=\(historyQuantiles(visible)) " +
                  "controls=\(historyQuantiles(controls)) history_tail=\(historyQuantiles(historyTail))")
        }
    }

    private func observeNextHistoryChange(_ read: () -> Void) -> (
        stream: AsyncStream<ContinuousClock.Instant>, continuation: AsyncStream<ContinuousClock.Instant>.Continuation
    ) {
        let pair = AsyncStream<ContinuousClock.Instant>.makeStream(bufferingPolicy: .bufferingOldest(1))
        withObservationTracking(read) {
            pair.continuation.yield(ContinuousClock.now)
            pair.continuation.finish()
        }
        return pair
    }

    private func historyQuantiles(_ samples: [Duration]) -> String {
        let ascending = samples.sorted()
        return [0.50, 0.95].map { quantile in
            let index = Int((Double(ascending.count) * quantile).rounded(.up)) - 1
            let time = ascending[index].components
            return String(format: "%.3f", Double(time.seconds) * 1_000 + Double(time.attoseconds) / 1e15)
        }.joined(separator: "/")
    }

    @Test func generalChatKeepsBothTurnsAndDoesNotRestoreDocumentTasks() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let client = ControlledClient(turns: [ModelTurn(content: "Document result"), ModelTurn(content: "First answer"), ModelTurn(content: "Second answer")])
        let providers = try registry(client)
        let document = AgentUIController(dataStore: .directory(root), providers: providers, context: source("1"))
        await document.open(); document.draft = "Document request"; document.submit(); try await settled(document)
        #expect(document.snapshot?.metadata[AgentUIController.initialRequestMetadataKey] == .string("Document request"))
        let chat = AgentUIController(dataStore: .directory(root), providers: providers)
        await chat.open()
        #expect(chat.snapshot == nil)
        #expect(chat.recentSessions.isEmpty)
        chat.draft = "Hello"; chat.submit()
        #expect(chat.pendingPrompt == "Hello")
        try await settled(chat)
        let id = try #require(chat.snapshot?.sessionID)
        chat.draft = "Follow up"; chat.submit(); try await settled(chat)
        #expect(chat.snapshot?.sessionID == id)
        #expect(chat.snapshot?.messages.filter { $0.role == .user }.map(\.content) == ["Hello", "Follow up"])
        #expect(chat.snapshot?.messages.filter { $0.role == .assistant }.map(\.content) == ["First answer", "Second answer"])
        #expect(chat.pendingPrompt == nil)
        #expect(chat.recentSessions.count == 1)
        let restored = AgentUIController(dataStore: .directory(root), providers: providers)
        await restored.open()
        #expect(restored.snapshot?.sessionID == id)
        #expect(restored.output == "Second answer")
    }

    @Test func firstRunSettingsRestoreAndNewSourceRequiresNewSession() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let client = ControlledClient(turns: [ModelTurn(content: "First result"), ModelTurn(content: "Second result")])
        let registry = try registry(client)
        let controller = AgentUIController(dataStore: .directory(root), providers: registry, context: source("1"))
        await controller.open()
        #expect(controller.availability == .available)
        #expect(controller.definition != nil)
        controller.settings?.instructions = "Preserve original facts."
        controller.settings?.setAnswerLength(.detailed)
        try await controller.flushSettings()
        controller.draft = "Summarize"
        controller.submit(); try await settled(controller)
        let first = try #require(controller.snapshot)
        #expect(first.status == .completed)
        #expect(controller.output == "First result")
        #expect(first.metadata[AgentUIController.contextMetadataKey]?.objectValue?["revision"] == .string("1"))
        controller.context = source("2")
        controller.draft = "Use current source"
        #expect(controller.isContextStale)
        #expect(controller.canSubmit)
        controller.submit(); try await settled(controller)
        #expect(controller.snapshot?.sessionID != first.sessionID)
        #expect(controller.snapshot?.metadata[AgentUIController.contextMetadataKey]?.objectValue?["revision"] == .string("2"))
        let restored = AgentUIController(dataStore: .directory(root), providers: registry, context: source("2"))
        await restored.open()
        #expect(restored.settings?.instructions == "Preserve original facts.")
        #expect(restored.settings?.answerLength == .detailed)
        #expect(restored.output == "Second result")
        #expect(restored.recentSessions.count == 2)
    }

    @Test func refreshReadsHostSettingsWithoutReplacingAnUnsavedDraft() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(ControlledClient(turns: [])))
        await controller.open()
        try await controller.manager.setMemory(agentID: "primary", "Authored by host.")
        await controller.refresh()
        #expect(controller.settings?.memory == "Authored by host.")
        controller.settings?.memory = "Current editing draft."
        await controller.refresh()
        #expect(controller.settings?.memory == "Current editing draft.")
        try await controller.flushSettings()
        #expect(try await controller.manager.memory(agentID: "primary") == "Current editing draft.")
    }

    @Test func approvalIsExactRestorableAndStaleSourceCannotWrite() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writes = WriteCounter()
        let client = ControlledClient(turns: [
            ModelTurn(content: "", toolCalls: [ToolCall(id: "write-1", name: "record.append", arguments: .object([:]))]),
            ModelTurn(content: "Saved")
        ])
        let providers = try registry(client)
        let tool = AgentTool(name: "record.append", description: "Append reviewed text.", approvalPolicy: .requireApproval) { _ in
            await writes.increment(); return .string("saved")
        }
        let first = AgentUIController(dataStore: .directory(root), providers: providers, context: source("1"), tools: [tool])
        await first.open(); first.draft = "Append"
        first.submit(); try await settled(first)
        let request = try #require(first.approval)
        #expect(await writes.value == 0)
        let restored = AgentUIController(dataStore: .directory(root), providers: providers, context: source("1"), tools: [tool])
        await restored.open()
        #expect(restored.approval == request)
        restored.context = source("2")
        #expect(!restored.canApprove)
        restored.decideApproval(approved: true)
        #expect(!restored.isBusy)
        #expect(await writes.value == 0)
        restored.context = source("1")
        restored.settings?.instructions = "Changed after original request."
        try await restored.flushSettings()
        restored.decideApproval(approved: true); try await settled(restored)
        #expect(restored.snapshot?.status == .completed)
        #expect(await writes.value == 1)
        restored.decideApproval(approved: true)
        #expect(await writes.value == 1)
        let requests = await client.requests
        #expect(requests.count == 2)
        #expect(!requests[1].messages.contains { $0.content.contains("Changed after original request.") })
    }

    @Test func resumeCannotBypassApprovalOrRepeatCompletedTool() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let writes = WriteCounter()
        let client = ControlledClient(turns: [ModelTurn(content: "", toolCalls: [.init(id: "once", name: "record.append", arguments: .object([:]))]), ModelTurn(content: "Finished")])
        let tool = AgentTool(name: "record.append", description: "Append reviewed text.") { _ in await writes.increment(); return .string("saved") }
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(client), tools: [tool])
        await controller.open(); controller.draft = "Append"
        controller.submit(); try await settled(controller)
        let request = try #require(controller.approval)
        controller.resumeInterruptedTask()
        #expect(!controller.isBusy)
        #expect(controller.approval == request)
        #expect(await writes.value == 0)
        controller.decideApproval(approved: true); try await settled(controller)
        #expect(controller.output == "Finished")
        controller.resumeInterruptedTask()
        #expect(!controller.isBusy)
        #expect(await writes.value == 1)
    }

    @Test func optionalProviderFailureCannotBlockLocalAndNoRemoteCatalogIsEager() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let catalog = WriteCounter()
        let client = ControlledClient(turns: [])
        let remote = ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "remote", displayName: "Remote", kind: .remote),
            availability: { throw CocoaError(.fileReadUnknown) },
            models: { await catalog.increment(); return [] },
            acquireRuntime: { _ in throw CocoaError(.fileReadUnknown) })
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(client, extra: [remote]))
        await controller.open()
        #expect(controller.availability == .available)
        #expect(controller.providerErrors["remote"] != nil)
        #expect(await catalog.value == 0)
        #expect(controller.errorMessage == nil)
    }

    @Test func importedSkillCannotEnterRequestsBeforeExplicitSelection() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("skill-source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("---\nname: imported-review\ndescription: UNSELECTED_SKILL_CATALOG_GUARD\n---\nReview the selected document.\n".utf8)
            .write(to: source.appendingPathComponent("SKILL.md"))
        let client = ControlledClient(turns: [ModelTurn(content: "Off"), ModelTurn(content: "On")])
        let controller = AgentUIController(dataStore: .directory(root.appendingPathComponent("data")), providers: try registry(client))
        await controller.open(); await controller.importSkill(from: source)
        let imported = try #require(controller.skills.first { $0.name == "imported-review" })
        #expect(!imported.selected)
        controller.draft = "First request"; controller.submit(); try await settled(controller)
        #expect(await client.requests[0].messages.contains { $0.content.contains("UNSELECTED_SKILL_CATALOG_GUARD") } == false)
        await controller.setSkill(imported, selected: true)
        controller.newTask(); controller.draft = "New request"; controller.submit(); try await settled(controller)
        #expect(await client.requests[1].messages.contains { $0.content.contains("UNSELECTED_SKILL_CATALOG_GUARD") })
    }

    @Test func registeredLocalPreparationVerifiesReadinessBeforeSelecting() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let probe = PreparationProbe()
        let local = ClosureModelProviderConnector(descriptor: try ModelProviderDescriptor(id: "downloadable", displayName: "Local", kind: .onDevice),
            availability: { await probe.ready ? .available : .unavailable("Preparation required") }, models: { [] },
            acquireRuntime: { _ in throw CocoaError(.fileReadUnknown) })
        let controller = AgentUIController(dataStore: .directory(root), providers: try ModelProviderRegistry([local]),
            initialProvider: try ModelProviderSelection(providerID: "downloadable"),
            providerActions: ["downloadable": .init(prepare: { _ in await probe.prepare() }, cancelPreparation: {})])
        await controller.open(); controller.draft = "Keep request"
        #expect(!controller.canSubmit)
        controller.selectProvider(try ModelProviderSelection(providerID: "downloadable"), openURL: { _ in false })
        try await wait { !controller.isConnecting }
        #expect(controller.availability == .available)
        #expect(controller.canSubmit)
        #expect(controller.snapshot == nil)
        #expect(controller.connectionError == nil)
    }

    @Test func remoteFirstRunRequiresPreparationAndFailurePreservesDraft() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let remote = ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "remote", displayName: "Remote", kind: .remote),
            availability: { .authenticationRequired }, models: { [] },
            acquireRuntime: { _ in throw CocoaError(.fileReadUnknown) })
        let actions = AgentUIProviderActions(prepare: { _ in throw CocoaError(.userCancelled) }, cancelPreparation: {})
        let controller = AgentUIController(dataStore: .directory(root), providers: try ModelProviderRegistry([remote]),
            providerActions: ["remote": actions])
        await controller.open()
        #expect(controller.definition == nil)
        controller.draft = "Keep my request"
        #expect(!controller.canSubmit)
        controller.selectProvider(try ModelProviderSelection(providerID: "remote"), continueRequest: true, openURL: { _ in true })
        try await wait { !controller.isConnecting }
        #expect(controller.connectionError != nil)
        #expect(controller.definition == nil)
        #expect(controller.draft == "Keep my request")
    }

    @Test func stopJoinsProducerAndRetainsUncertainInvocationUntilExplicitEnd() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let client = DelayedClient()
        let controller = AgentUIController(dataStore: .directory(root), providers: try registry(client))
        await controller.open(); controller.draft = "Wait for response"
        controller.submit()
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !(await client.started), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await client.started)
        controller.stop()
        #expect(controller.isBusy)
        try await settled(controller)
        #expect(await client.drained)
        #expect(controller.needsOutcomeCheck)
        #expect(!controller.canSubmit)
        controller.endInterruptedModelRequest(); try await settled(controller)
        #expect(!controller.needsOutcomeCheck)
        #expect(controller.snapshot?.status == .failed)
    }

    @Test func obsoleteBrowserDismissalCannotCancelNewAttempt() async throws {
        let root = directory(); defer { try? FileManager.default.removeItem(at: root) }
        let calls = WriteCounter()
        let remote = ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "remote", displayName: "Remote", kind: .remote),
            availability: { .authenticationRequired }, models: { [] },
            acquireRuntime: { _ in throw CocoaError(.fileReadUnknown) })
        let actions = AgentUIProviderActions(prepare: { _ in try await Task.sleep(for: .seconds(20)) },
            cancelPreparation: { await calls.increment() })
        let controller = AgentUIController(dataStore: .directory(root), providers: try ModelProviderRegistry([remote]),
            providerActions: ["remote": actions])
        await controller.open()
        let selection = try ModelProviderSelection(providerID: "remote")
        controller.selectProvider(selection, openURL: { _ in true })
        let old = try #require(controller.connectionAttemptID)
        await controller.cancelPreparation(providerID: "remote", attemptID: old)
        controller.selectProvider(selection, openURL: { _ in true })
        let current = try #require(controller.connectionAttemptID)
        await controller.cancelPreparation(providerID: "remote", attemptID: old)
        #expect(controller.isConnecting)
        #expect(controller.connectionAttemptID == current)
        #expect(await calls.value == 1)
        await controller.cancelPreparation(providerID: "remote", attemptID: current)
        #expect(!controller.isConnecting)
        #expect(await calls.value == 2)
    }

    private func directory() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("runo-ui-tests-" + UUID().uuidString) }
    private func source(_ revision: String) -> AgentUIContext { .init(id: "doc", revision: revision, title: "Original", content: "Source revision \(revision)") }
    private func settled(_ controller: AgentUIController) async throws { try await wait { !controller.isBusy } }
    private func wait(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !predicate(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(15)) }
        #expect(predicate())
    }
    private func registry(_ client: any ModelClient, extra: [any ModelProviderConnector] = []) throws -> ModelProviderRegistry {
        try ModelProviderRegistry([ClosureModelProviderConnector(
            descriptor: try ModelProviderDescriptor(id: "local", displayName: "Local", kind: .onDevice),
            availability: { .available }, models: { [client.modelDescriptor!] }, acquireRuntime: { _ in
                .owned(try ModelRuntime(id: ModelRuntimeID(rawValue: UUID().uuidString), client: client, descriptor: client.modelDescriptor, cleanup: {}))
            })] + extra)
    }
}

private actor ControlledDownloadBackend: HubModelImportBackend {
    nonisolated let hubBackendID = "controlled-download"
    nonisolated let hubProviderID = "downloadable"
    private(set) var published = false
    private(set) var installs = 0
    private let descriptor = ModelDescriptor(id: "published-model", providerID: "downloadable", displayName: "acme/model")
    func models() -> [ModelDescriptor] { published ? [descriptor] : [] }
    func inspectModel(at address: HubModelAddress) async throws -> HubModelImportCandidate? {
        try .init(backendID: hubBackendID, providerID: hubProviderID, repositoryID: "acme/model", revision: String(repeating: "a", count: 40),
            displayName: "acme/model", artifactPaths: ["model.bin"], totalBytes: 128)
    }
    func installModel(_ candidate: HubModelImportCandidate, progress: (@Sendable (HubModelDownloadProgress) -> Void)?) async throws -> ModelDescriptor {
        installs += 1; published = true
        progress?(.init(completedBytes: 128, totalBytes: 128, currentFile: "model.bin"))
        try await Task.sleep(for: .seconds(60))
        return descriptor
    }
}

private actor WriteCounter {
    private(set) var value = 0
    func increment() { value += 1 }
}

/// Controlled model output tests the UI's real Manager/SQLite/approval boundary.
/// It does not qualify native inference or any remote account.
private actor ControlledClient: ModelClientWithOwnedInvocation {
    nonisolated let providerID: String
    nonisolated let modelDescriptor: ModelDescriptor?
    private var turns: [ModelTurn]
    private(set) var requests: [ModelRequest] = []
    init(turns: [ModelTurn], providerID: String = "local", modelID: String = "controlled") {
        self.turns = turns; self.providerID = providerID
        self.modelDescriptor = .init(id: modelID, providerID: providerID, capabilities: .allKnown, contextWindowTokens: 100_000)
    }
    func generate(request: ModelRequest) async throws -> ModelTurn {
        requests.append(request)
        guard !turns.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return turns.removeFirst()
    }
    nonisolated func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> { invocation(request: request, onStarted: {}).events }
    nonisolated func invocation(request: ModelRequest, onStarted: @escaping @Sendable () -> Void) -> ModelClientInvocation {
        let pair = AsyncThrowingStream<ModelEvent, any Error>.makeStream()
        let producer = Task {
            do {
                try Task.checkCancellation(); onStarted()
                pair.continuation.yield(.started(descriptor: modelDescriptor))
                let turn = try await generate(request: request)
                pair.continuation.yield(.completed(turn)); pair.continuation.finish()
            } catch { pair.continuation.finish(throwing: error) }
        }
        return .init(events: pair.stream, cancel: { producer.cancel() }, waitForCompletion: { await producer.value })
    }
}

private actor DelayedClient: ModelClientWithOwnedInvocation {
    nonisolated let providerID = "local"
    nonisolated let modelDescriptor: ModelDescriptor? = .init(id: "delayed", providerID: "local", capabilities: .textOnly, contextWindowTokens: 100_000)
    private(set) var started = false
    private(set) var drained = false
    func generate(request: ModelRequest) async throws -> ModelTurn {
        started = true
        try await Task.sleep(for: .seconds(20))
        return ModelTurn(content: "Too late")
    }
    private func finishDrain() async {
        // Independent settlement remains live after the caller's cancellation.
        await Task { try? await Task.sleep(for: .milliseconds(100)) }.value
        drained = true
    }
    nonisolated func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> { invocation(request: request, onStarted: {}).events }
    nonisolated func invocation(request: ModelRequest, onStarted: @escaping @Sendable () -> Void) -> ModelClientInvocation {
        let pair = AsyncThrowingStream<ModelEvent, any Error>.makeStream()
        let task = Task {
            do {
                try Task.checkCancellation(); onStarted(); pair.continuation.yield(.started(descriptor: modelDescriptor))
                let turn = try await generate(request: request)
                pair.continuation.yield(.completed(turn)); pair.continuation.finish()
            } catch { pair.continuation.finish(throwing: error) }
            await finishDrain()
        }
        return .init(events: pair.stream, cancel: { task.cancel() }, waitForCompletion: { await task.value })
    }
}


private actor PreparationProbe {
    private(set) var ready = false
    func prepare() { ready = true }
    func reset() { ready = false }
}
