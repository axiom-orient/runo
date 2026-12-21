import Foundation
import LanguageModelCore
import LanguageModelRuntime
import Runo
@testable import RunoChatUI
import Testing

@MainActor @Suite(.serialized)
struct HostResidentReleaseTests {
    enum HandoffScenario: CaseIterable, Sendable {
        case unchanged, replacedBeforeAcknowledgment, failed
    }

    @Test(arguments: HandoffScenario.allCases)
    func overlappingPressureJoinsTheExactReleaseWhenCallerCancels(scenario: HandoffScenario) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("runo-host-residents-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let probe = AcquisitionProbe()
        let resident = ControlledResidentRelease(firstReleaseFails: scenario == .failed)
        defer { resident.completeFirst() }
        // Only the other resident unloads during handoff; this selected provider never runs.
        let providerID = "selected-fixture"
        let model = ModelDescriptor(id: "fixed", providerID: providerID, capabilities: .textOnly)
        let connector = ClosureModelProviderConnector(
            descriptor: try .init(id: providerID, displayName: "Fixture", kind: .onDevice),
            availability: { .available }, models: { [model] },
            acquireRuntime: { _ in try await probe.acquire() })
        let controller = AgentUIController(
            dataStore: .directory(root), providers: try .init([connector]),
            initialProvider: try .init(providerID: providerID, modelID: model.id),
            residentReleases: ["other-resident": { try await resident.unload() }])
        await controller.open()
        controller.draft = "Keep this request"
        try #require(controller.canSubmit)
        controller.submit()
        try await waitUntil { resident.firstReleaseIsWaiting }

        let pressure = Task { await controller.releaseLocalModels() }
        try await waitUntil { controller.isReleasingLocalModels }
        let repeatedPressure = Task { @MainActor in
            resident.repeatedPressureEntered = true
            await controller.releaseLocalModels()
        }
        try await waitUntil { resident.repeatedPressureEntered }
        #expect(resident.attemptedGenerations == [1])
        #expect(resident.successfulGenerations == (scenario == .failed ? [] : [1]))
        if scenario == .replacedBeforeAcknowledgment { resident.publishNextGeneration() }
        controller.stop()
        #expect(controller.isStopping)
        resident.completeFirst()
        await pressure.value
        await repeatedPressure.value

        #expect(resident.attemptedGenerations == [1])
        #expect(resident.peakInFlight == 1)
        #expect(resident.cancellationAtReturn == [false])
        #expect(await probe.attempts == 0)
        #expect(controller.draft == "Keep this request")
        #expect(!controller.isBusy && !controller.isReleasingLocalModels)
        if scenario == .failed {
            #expect(resident.successfulGenerations.isEmpty)
            #expect(controller.releaseError?.contains("Fixture release failed") == true)
            await controller.releaseLocalModels()
            #expect(resident.attemptedGenerations == [1])
            #expect(resident.successfulGenerations.isEmpty)
            #expect(controller.releaseError?.contains("Fixture release failed") == true)
        } else {
            #expect(controller.releaseError == nil)
            #expect(resident.successfulGenerations == [1])
            #expect(resident.generation == (scenario == .unchanged ? 1 : 2))
            if scenario == .unchanged { resident.publishNextGeneration() }
            await controller.releaseLocalModels()
            #expect(resident.attemptedGenerations == [1, 2])
            #expect(resident.successfulGenerations == [1, 2])
        }
    }

    @Test func deliberateRetryOnlyRepeatsTheFailedOwner() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("runo-host-residents-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let failed = ControlledResidentRelease(firstReleaseFails: true)
        let healthy = ControlledResidentRelease(firstReleaseFails: false)
        failed.completeFirst()
        healthy.completeFirst()
        let controller = AgentUIController(
            dataStore: .directory(root), providers: try .init(),
            residentReleases: [
                "failed": { try await failed.unload() },
                "healthy": { try await healthy.unload() },
            ])
        await controller.releaseLocalModels()
        #expect(failed.attemptedGenerations == [1])
        #expect(failed.successfulGenerations.isEmpty)
        #expect(healthy.successfulGenerations == [1])
        #expect(controller.releaseError?.contains("Fixture release failed") == true)

        await controller.releaseLocalModels(retryingFailure: true)
        #expect(failed.attemptedGenerations == [1, 1])
        #expect(failed.successfulGenerations == [1])
        #expect(healthy.attemptedGenerations == [1])
        #expect(controller.releaseError == nil)

        await controller.releaseLocalModels(retryingFailure: true)
        #expect(failed.attemptedGenerations == [1, 1])
        #expect(healthy.attemptedGenerations == [1])
    }

    @Test func interruptedAttachedTaskResumesOnlyWithTheOriginalAttachment() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("runo-resume-context-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resident = ControlledResidentRelease(firstReleaseFails: false)
        defer { resident.completeFirst() }
        let model = ModelDescriptor(id: "fixed", providerID: "resume-fixture", capabilities: .textOnly)
        let client = ResumeModelProbe(descriptor: model)
        let connector = ClosureModelProviderConnector(
            descriptor: try .init(id: model.providerID, displayName: "Local fixture", kind: .onDevice),
            availability: { .available }, models: { [model] },
            acquireRuntime: { _ in try await client.acquire() })
        let original = AgentUIContext(id: "note-A", revision: "1", title: "A", content: "Synthetic A")
        let later = AgentUIContext(id: original.id, revision: "2", title: "A", content: "Synthetic revision 2")
        let other = AgentUIContext(id: "note-B", revision: "1", title: "B", content: "Synthetic B")
        let controller = AgentUIController(
            dataStore: .directory(root), providers: try .init([connector]),
            initialProvider: try .init(providerID: model.providerID, modelID: model.id), context: original,
            residentReleases: ["other-resident": { try await resident.unload() }])
        await controller.open()
        let seed = try await controller.manager.run(agentID: controller.agentID, input: "Seed",
            metadata: [AgentUIController.contextMetadataKey: original.identity])
        try #require(seed.status == .completed)
        let prompt = "Continue the synthetic plan"
        let queue = try await controller.manager.queue(agentID: controller.agentID, input: prompt, to: seed.sessionID,
            identity: .init(operationID: "queue-resume", expectedRevision: seed.snapshot.revision))
        await controller.openSession(seed.sessionID)
        let queued = try #require(controller.snapshot)
        try #require(queued.status == .running && queued.revision == queue.revision)
        let before = await client.acquisitions
        try #require(await client.prompts == ["Seed"])

        // Pause before AgentManager. A transient attachment change must invalidate
        // the pending click even when the original attachment is back at hand-off.
        controller.resumeInterruptedTask()
        try await waitUntil { resident.firstReleaseIsWaiting }
        controller.context = later
        #expect(controller.isContextStale)
        controller.context = other
        #expect(controller.isContextStale)
        controller.context = original
        #expect(!controller.isContextStale)
        resident.completeFirst()
        try await waitUntil { !controller.isBusy }
        let stillQueued = try await controller.manager.session(agentID: controller.agentID, id: seed.sessionID)
        #expect(await client.acquisitions == before)
        #expect(await client.prompts == ["Seed"])
        #expect(controller.errorMessage == "recovery.resume_context_changed")
        try #require(stillQueued == queued && controller.snapshot == queued)

        controller.context = other
        #expect(controller.isContextStale)
        controller.resumeInterruptedTask()
        try await waitUntil { !controller.isBusy }
        #expect(resident.attemptedGenerations.count == 1)
        #expect(await client.acquisitions == before)
        #expect(await client.prompts == ["Seed"])
        try #require(try await controller.manager.session(agentID: controller.agentID, id: seed.sessionID) == queued)

        // Restoring the exact original context permits one explicit resume.
        controller.context = original
        #expect(!controller.isContextStale)
        controller.resumeInterruptedTask()
        try await waitUntil { !controller.isBusy }
        #expect(await client.acquisitions == before + 1)
        #expect(await client.prompts == ["Seed", prompt])
        let result = try await controller.manager.session(agentID: controller.agentID, id: seed.sessionID)
        #expect(result.status == .completed && result.revision > queued.revision)
        #expect(result.messages.last?.content == "Synthetic continuation")
        #expect(controller.snapshot == result)
    }

    @Test func endingAVisibleModelWaitCannotEndAReplacement() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("runo-end-wait-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = ModelDescriptor(id: "fixed", providerID: "uncertain-fixture", capabilities: .textOnly)
        let client = ResumeModelProbe(descriptor: model, leavesModelOutcomeUnknown: true)
        let connector = ClosureModelProviderConnector(
            descriptor: try .init(id: model.providerID, displayName: "Local fixture", kind: .onDevice),
            availability: { .available }, models: { [model] },
            acquireRuntime: { _ in try await client.acquire() })
        let controller = AgentUIController(dataStore: .directory(root), providers: try .init([connector]),
            initialProvider: try .init(providerID: model.providerID, modelID: model.id))
        await controller.open()
        let manager = controller.manager, agentID = controller.agentID
        let sessionID = "replace-pending-model-wait"
        await #expect(throws: ModelGenerationFailure.self) {
            _ = try await manager.run(agentID: agentID, input: "Synthetic request", sessionID: sessionID)
        }
        await controller.openSession(sessionID)
        let first = try #require(controller.snapshot?.waitState)
        try #require(first.kind == .modelInvocation)

        // The displayed request remains A while another consumer explicitly starts a replacement.
        await #expect(throws: ModelGenerationFailure.self) {
            _ = try await manager.resolveModelInvocation(agentID: agentID, sessionID: sessionID,
                invocationID: first.identifier, resolution: .retry(reason: "Synthetic retry decision"))
        }
        let replacement = try await manager.session(agentID: agentID, id: sessionID)
        let second = try #require(try await manager.pendingModelInvocation(agentID: agentID, sessionID: sessionID))
        try #require(second.id != first.identifier && replacement.waitState?.identifier == second.id)
        try #require(controller.snapshot?.waitState == first)
        let acquisitions = await client.acquisitions
        let prompts = await client.prompts
        #expect(acquisitions == 2 && prompts.count == 2)

        controller.endInterruptedModelRequest(sessionID: sessionID, invocationID: first.identifier)
        try #require(controller.isBusy)
        try await waitUntil { !controller.isBusy }
        #expect(controller.errorMessage != nil)
        #expect(try await manager.session(agentID: agentID, id: sessionID) == replacement)
        #expect(try await manager.pendingModelInvocation(agentID: agentID, sessionID: sessionID) == second)
        try #require(controller.snapshot == replacement)

        // Even after readback, a callback from the old control must no longer enter the owner.
        controller.endInterruptedModelRequest(sessionID: sessionID, invocationID: first.identifier)
        #expect(!controller.isBusy)

        controller.endInterruptedModelRequest(sessionID: sessionID, invocationID: second.id)
        try #require(controller.isBusy)
        try await waitUntil { !controller.isBusy }
        let ended = try await manager.session(agentID: agentID, id: sessionID)
        #expect(ended.status == .failed && ended.revision == replacement.revision + 1)
        #expect(ended.waitState == nil && ended.messages == replacement.messages)
        #expect(try await manager.pendingModelInvocation(agentID: agentID, sessionID: sessionID) == nil)
        #expect(controller.snapshot == ended)
        #expect(await client.acquisitions == acquisitions)
        #expect(await client.prompts == prompts)
    }

    @Test func unavailableReadbackCannotReopenAConsumedApproval() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("runo-session-readback-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let effect = ControlledResidentRelease(firstReleaseFails: false)
        defer { effect.completeFirst() }
        let call = ToolCall(id: "original-effect", name: "fixture.change", arguments: ["step": "apply"])
        let earlierCall = ToolCall(id: "earlier-effect", name: call.name, arguments: ["step": "prepare"])
        let executor = ClosureToolExecutor(
            definition: .init(name: call.name, description: "Synthetic approval", capabilityID: .files,
                              inputSchema: ToolSchema.object(properties: ["step": ToolSchema.string()], required: ["step"]),
                              approvalPolicy: .requireApproval)
        ) { invocation, _ in
            if invocation.id == earlierCall.id {
                return .text(callID: invocation.id, toolName: invocation.name, content: "Synthetic preparation observed.")
            }
            // Only transport acknowledgment is held. No real change is executed.
            try await effect.unload()
            throw EffectFailure.outcomeUnknown(operation: "fixture.change", cause: "Unavailable acknowledgement.")
        }
        let model = ModelDescriptor(id: "fixed", providerID: "readback-fixture", capabilities: .allKnown)
        let client = ResumeModelProbe(descriptor: model, firstToolCalls: [earlierCall, call])
        let connector = ClosureModelProviderConnector(
            descriptor: try .init(id: model.providerID, displayName: "Local fixture", kind: .onDevice),
            availability: { .available }, models: { [model] },
            acquireRuntime: { _ in try await client.acquire() })
        let controller = AgentUIController(
            dataStore: .directory(root), providers: try .init([connector]),
            initialProvider: try .init(providerID: model.providerID, modelID: model.id),
            knowledgeOwnership: .conversationOnly, tools: [executor])
        await controller.open()
        controller.draft = "Ask for a synthetic change"
        try #require(controller.canSubmit)
        controller.context = .init(id: "unread-scope", revision: "1", title: "Fixture", content: "Synthetic attachment")
        #expect(controller.conversationReadback == .history(contextGeneration: 1, offset: 0))
        #expect(!controller.canSubmit)
        controller.submit()
        #expect(!controller.isBusy)
        #expect(await client.acquisitions == 0)
        controller.context = nil
        #expect(controller.conversationReadback == .history(contextGeneration: 2, offset: 0))
        await controller.retryConversationReadback()
        try #require(controller.conversationReadback == nil && controller.canSubmit)
        controller.submit()
        try await waitUntil { !controller.isBusy }
        let earlier = try #require(controller.approval)
        try #require(earlier.toolCall == earlierCall && controller.canApprove)
        controller.decideApproval(approved: true)
        try await waitUntil { !controller.isBusy }

        let old = try #require(controller.snapshot)
        try #require(controller.canApprove && old.waitState?.kind == .approval)
        let original = try #require(controller.approval)
        try #require(original.toolCall == call && original.id != earlier.id)
        #expect(try await controller.manager.toolEffect(
            agentID: controller.agentID, sessionID: old.sessionID, callID: earlierCall.id)?.status == .completed)

        let beforeStaleClick = await client.acquisitions
        for approved in [true, false] {
            controller.decideApproval(earlier, approved: approved)
            try #require(!controller.isBusy)
        }
        #expect(controller.snapshot == old && controller.approval == original)
        #expect(try await controller.manager.session(agentID: controller.agentID, id: old.sessionID) == old)
        #expect(try await controller.manager.toolEffect(
            agentID: controller.agentID, sessionID: old.sessionID, callID: call.id) == nil)
        #expect(await client.acquisitions == beforeStaleClick)
        #expect(effect.attemptedGenerations.isEmpty)
        let snapshots = root.appendingPathComponent("agents").appendingPathComponent(controller.agentID)
            .appendingPathComponent("runtime/managed-execution-snapshots")
        let files = try FileManager.default.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: nil)
        try #require(files.count == 1)
        let archive = try #require(files.first)

        controller.draft = "Keep this next draft"
        controller.decideApproval(original, approved: true)
        try await waitUntil { effect.firstReleaseIsWaiting }
        let held = root.appendingPathComponent("temporarily-unavailable-snapshot")
        try FileManager.default.moveItem(at: archive, to: held)
        controller.stop()
        effect.completeFirst()
        try await waitUntil { !controller.isBusy }
        #expect(controller.conversationReadback == .session(old.sessionID) && controller.needsOutcomeCheck)
        #expect(controller.snapshot == old && controller.approval == original)
        #expect(!controller.canApprove && !controller.canSubmit)
        let stored = try await controller.manager.session(agentID: controller.agentID, id: old.sessionID)
        #expect(stored.revision > old.revision && stored.waitState?.kind != .approval)
        #expect(try await controller.manager.toolEffect(
            agentID: controller.agentID, sessionID: old.sessionID, callID: call.id)?.status == .started)

        let acquisitions = await client.acquisitions
        controller.decideApproval(approved: true)
        #expect(!controller.isBusy)
        controller.newTask()
        #expect(controller.snapshot == old)
        #expect(controller.draft == "Keep this next draft")

        // On cold start, a missing store manifest stops the list before any ID is
        // known. The database and original pending receipt are still in place.
        let manifest = root.appendingPathComponent("config/manifest.json")
        let heldManifest = root.appendingPathComponent("temporarily-unavailable-manifest")
        try FileManager.default.moveItem(at: manifest, to: heldManifest)
        let restarted = AgentUIController(dataStore: .directory(root), providers: try .init([connector]),
                                          knowledgeOwnership: .conversationOnly, tools: [executor])
        await restarted.open()
        restarted.draft = "Ask for a synthetic change"
        try #require(restarted.definition != nil && restarted.availability == .available)
        #expect(restarted.conversationReadback == .history(contextGeneration: 0, offset: 0))
        #expect(restarted.recentSessions.isEmpty && restarted.needsOutcomeCheck && !restarted.canSubmit)
        #expect(restarted.snapshot == nil)
        restarted.submit()
        #expect(!restarted.isBusy)
        #expect(await client.acquisitions == acquisitions)

        // The list can now establish the exact ID, but its archive remains withheld.
        try FileManager.default.moveItem(at: heldManifest, to: manifest)
        await restarted.retryConversationReadback()
        #expect(restarted.recentSessions.first?.sessionID == old.sessionID)
        #expect(restarted.conversationReadback == .session(old.sessionID, restoredIn: 0))
        #expect(!restarted.canSubmit && restarted.snapshot == nil)
        restarted.submit()
        #expect(!restarted.isBusy)
        #expect(await client.acquisitions == acquisitions)

        // A candidate from the list is not a loaded conversation in a different scope.
        restarted.context = .init(id: "different-scope", revision: "1", title: "Fixture", content: "Synthetic attachment")
        #expect(restarted.conversationReadback == .history(contextGeneration: 1, offset: 0))
        #expect(restarted.snapshot == nil && !restarted.canSubmit)
        #expect(await restarted.selectConversation(old.sessionID) == false)
        #expect(await client.acquisitions == acquisitions)
        restarted.context = nil
        #expect(restarted.conversationReadback == .history(contextGeneration: 2, offset: 0))

        try FileManager.default.moveItem(at: held, to: archive)
        for host in [controller, restarted] {
            await host.retryConversationReadback()
            #expect(host.conversationReadback == nil && host.needsOutcomeCheck)
            #expect(host.snapshot == stored && host.approval == nil)
            #expect(host.recovery?.pendingToolEffects.first?.call.id == call.id)
            #expect(host.recovery?.requiresHostReconciliation == true)
        }
        #expect(effect.attemptedGenerations.count == 1)
        #expect(await client.acquisitions == acquisitions)
        #expect(await client.prompts == ["Ask for a synthetic change"])
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !predicate() {
            guard ContinuousClock.now < deadline else { throw ProbeFailure.boundaryNotReached }
            await Task.yield()
        }
    }
}

private enum ProbeFailure: LocalizedError {
    case boundaryNotReached, unexpectedAcquisition, release
    var errorDescription: String? {
        switch self {
        case .boundaryNotReached: "A controlled release boundary was not reached"
        case .unexpectedAcquisition: "The model should not be acquired"
        case .release: "Fixture release failed"
        }
    }
}

private actor ResumeModelProbe: ModelClient {
    nonisolated let descriptor: ModelDescriptor
    nonisolated var providerID: String { descriptor.providerID }
    nonisolated var modelDescriptor: ModelDescriptor? { descriptor }
    private(set) var acquisitions = 0
    private(set) var prompts: [String] = []
    private let firstToolCalls: [ToolCall]
    private let leavesModelOutcomeUnknown: Bool

    init(descriptor: ModelDescriptor, firstToolCalls: [ToolCall] = [], leavesModelOutcomeUnknown: Bool = false) {
        self.descriptor = descriptor
        self.firstToolCalls = firstToolCalls
        self.leavesModelOutcomeUnknown = leavesModelOutcomeUnknown
    }

    func acquire() throws -> ModelRuntimeAccess {
        acquisitions += 1
        return .owned(try ModelRuntime(id: .init(rawValue: UUID().uuidString), client: self, descriptor: descriptor))
    }

    func generate(request: ModelRequest) async throws -> ModelTurn {
        prompts.append(request.messages.last(where: { $0.role == .user })?.content ?? "")
        if leavesModelOutcomeUnknown {
            throw ModelGenerationFailure(.transportFailure, "Synthetic response did not settle.")
        }
        if prompts.count == 1, !firstToolCalls.isEmpty {
            return .init(content: "", toolCalls: firstToolCalls, stopReason: .toolUse)
        }
        return .init(content: "Synthetic continuation")
    }

    nonisolated func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let work = Task {
                continuation.yield(.started(descriptor: descriptor))
                do {
                    continuation.yield(.completed(try await generate(request: request)))
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }
}

private actor AcquisitionProbe {
    private(set) var attempts = 0
    func acquire() throws -> ModelRuntimeAccess {
        attempts += 1
        throw ProbeFailure.unexpectedAcquisition
    }
}

@MainActor private final class ControlledResidentRelease {
    private let firstReleaseFails: Bool
    private var first: CheckedContinuation<Void, Never>?
    private var firstCompleted = false
    private var inFlight = 0
    private(set) var generation = 1
    private(set) var attemptedGenerations: [Int] = []
    private(set) var successfulGenerations: [Int] = []
    private(set) var peakInFlight = 0
    private(set) var cancellationAtReturn: [Bool] = []
    var repeatedPressureEntered = false
    var firstReleaseIsWaiting: Bool { first != nil }

    init(firstReleaseFails: Bool) { self.firstReleaseFails = firstReleaseFails }

    func unload() async throws {
        let initial = attemptedGenerations.isEmpty
        let affected = generation
        attemptedGenerations.append(affected)
        inFlight += 1
        peakInFlight = max(peakInFlight, inFlight)
        defer { inFlight -= 1 }
        try Task.checkCancellation()
        if !initial || !firstReleaseFails { successfulGenerations.append(affected) }
        if initial, !firstCompleted {
            // The controlled native outcome is fixed. Only its acknowledgment is held.
            await withCheckedContinuation { first = $0 }
        }
        cancellationAtReturn.append(Task.isCancelled)
        try Task.checkCancellation()
        if initial, firstReleaseFails { throw ProbeFailure.release }
    }

    func publishNextGeneration() { generation += 1 }

    func completeFirst() {
        firstCompleted = true
        let pending = first
        first = nil
        pending?.resume()
    }
}
