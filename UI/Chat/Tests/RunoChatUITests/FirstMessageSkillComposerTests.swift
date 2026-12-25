import Foundation
import PDFKit
import CoreText
import ImageIO
import UniformTypeIdentifiers
import LanguageModelCore
import LanguageModelRuntime
import Runo
import RunoSkills
import RunoSkillsWeb
import RunoDomain
@testable import RunoChatUI
import Testing

@MainActor
struct FirstMessageSkillComposerTests {
    @Test func composerAdvertisesOnlyExplicitlyConnectedSkillActions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentDataStore.directory(root)
        let client = ComposerClient(providerID: "local")
        let model = try #require(client.modelDescriptor)
        let registry = try ModelProviderRegistry([ClosureModelProviderConnector(
            descriptor: .init(id: "local", displayName: "Local", kind: .onDevice),
            availability: { .available }, models: { [model] }, acquireRuntime: { _ in
                throw AgentError.invariantViolation("Catalog inspection must never invoke a model.")
            })])
        let basic = AgentUIController(dataStore: store, providers: registry)
        _ = try await basic.manager.createAgent(id: basic.agentID, name: "Fixture",
            provider: .init(providerID: "local", modelID: model.id))
        let library = try await basic.manager.skillLibrary(agentID: basic.agentID)
        _ = try await library.addCustomTextSkill(name: "check", description: "Check one local item.",
            instructions: "Request verification.", requiresSecret: false, requiresSecretDescription: "",
            homepage: "", capabilityRequirements: .init(hostIntents: ["verify"]))
        _ = try await library.addCustomTextSkill(name: "calculate", description: "Local arithmetic.",
            instructions: "Compute locally.", requiresSecret: false, requiresSecretDescription: "",
            homepage: "", scripts: ["index.html": "<html></html>"])
        let definition = ToolDefinition(name: "verify", description: "Verify one item.", capabilityID: .skills,
            inputSchema: ToolSchema.object(properties: [:]), approvalPolicy: .requireApproval, effect: .mutation)
        let router = SkillIntentRouterService(handlers: [
            "verify": SkillIntentHandler(definition: definition) { _, _ in
                throw AgentError.invariantViolation("Discovery must never dispatch an action.")
            }
        ])
        let connected = AgentUIController(dataStore: store, providers: registry,
            skillScriptRunner: DefaultSkillScriptRunner.make(), skillIntentRouter: router)
        await basic.open()
        await connected.open()
        #expect(Set(basic.tools.map(\.name)) == ["load_skill", "read_skill_file"])
        #expect(Set(connected.tools.map(\.name)) == ["load_skill", "read_skill_file", "run_intent", "run_js"])
        #expect(await client.requests.isEmpty)
    }

    @Test func chosenFirstMessageDoesNotChangeDefaultOrRetryAtAnotherDestination() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("runo-first-composer-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgentDataStore.directory(root.appendingPathComponent("store"))
        let original = ComposerClient(providerID: "original-fixture", rejectOnce: true)
        let alternate = ComposerClient(providerID: "alternate-fixture")
        func connector(_ client: ComposerClient, kind: ModelProviderKind) throws -> ClosureModelProviderConnector {
            let model = try #require(client.modelDescriptor)
            return ClosureModelProviderConnector(
                descriptor: try .init(id: client.providerID, displayName: client.providerID, kind: kind),
                availability: { .available }, models: { [model] }, acquireRuntime: { _ in
                    let scope = await client.acquireScope()
                    return .owned(try ModelRuntime(id: .init(rawValue: UUID().uuidString), client: client, descriptor: model,
                                                    conversationScope: scope))
                })
        }
        let registry = try ModelProviderRegistry([connector(original, kind: .remote), connector(alternate, kind: .onDevice)])
        let destination = try ModelProviderSelection(providerID: original.providerID, modelID: "fixture")
        let anotherDestination = try ModelProviderSelection(providerID: alternate.providerID, modelID: "fixture")
        let controller = AgentUIController(dataStore: store, providers: registry, initialProvider: destination)
        _ = try await controller.manager.createAgent(id: controller.agentID, name: "Fixture", provider: destination,
                                                     allowsAutomaticProviderSelection: true)
        let library = try await controller.manager.skillLibrary(agentID: controller.agentID)
        let marker = "composer-skill-" + UUID().uuidString
        for (name, body, selected) in [("field-card", marker, true), ("disabled-card", "other", false)] {
            let path = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
            try Data("---\nname: \(name)\ndescription: Inspect a local reference.\n---\n\(body)\n".utf8)
                .write(to: path.appendingPathComponent("SKILL.md"))
            _ = try await library.importSkill(fromDirectoryURL: path, selected: selected)
        }

        await controller.open()
        #expect(controller.canChooseFirstTextSkill)
        #expect(controller.firstTextSkillOptions == ["field-card"])
        controller.chooseFirstTextSkill("disabled-card")
        #expect(controller.firstTextSkillName == nil)
        controller.chooseFirstTextSkill("field-card")
        #expect(controller.firstTextSkillName == "field-card")
        controller.context = AgentUIContext(id: "attachment", revision: "1", title: "Synthetic note", content: "Note")
        #expect(!controller.canChooseFirstTextSkill)
        controller.chooseFirstTextSkill("field-card")
        #expect(controller.firstTextSkillName == nil)
        controller.context = nil
        #expect(controller.needsOutcomeCheck && !controller.canChooseFirstTextSkill)
        await controller.retryConversationReadback()
        try #require(controller.canChooseFirstTextSkill)

        let prompt = "확인해 주세요."
        controller.draft = prompt
        controller.chooseFirstTextSkill("field-card")
        // The displayed catalog is deliberately stale; submit must recheck the owner.
        try await library.setSelected(skillName: "field-card", selected: false)
        try #require(controller.canSubmit)
        controller.submit()
        try await settle(controller)
        #expect(controller.errorMessage == "composer.first_skill_invalid")
        #expect(controller.draft == prompt && controller.snapshot == nil && controller.firstTextSkillName == "field-card")
        #expect(await original.acquisitions == 0)
        #expect(await alternate.acquisitions == 0)
        #expect(await original.requests.isEmpty)
        #expect(await alternate.requests.isEmpty)
        #expect(try await store.storage.sessions().isEmpty)

        try await library.setSelected(skillName: "field-card", selected: true)
        controller.submit()
        try await settle(controller)
        let rejected = try #require(controller.snapshot)
        #expect(rejected.failure?.isKnownRateLimitRejection == true)
        #expect(controller.firstTextSkillName == nil && !controller.canChooseFirstTextSkill)
        let rejectedInput = try #require(await original.requests.first)
        let tool = try #require(rejectedInput.messages.first(where: { $0.role == .tool }))
        #expect(tool.toolName == "load_skill" && tool.content.contains(marker))
        #expect(rejected.messages.filter { $0.toolCallID == tool.toolCallID }.count == 1)
        #expect(controller.rejectedRequestRetryProvider?.id == original.providerID)
        #expect(controller.draft == prompt)

        // Read the real stored rejection in a fresh host before checking the retry.
        let reopened = AgentUIController(dataStore: AgentDataStore.directory(store.rootURL), providers: registry)
        await reopened.open()
        #expect(reopened.snapshot == rejected && reopened.rejectedRequestRetryProvider?.id == original.providerID)
        reopened.draft = "Do not consume this newer draft"
        #expect(await reopened.useProvider(anotherDestination, continueRequest: true, openURL: { _ in false }) == false)
        #expect(reopened.connectionError?.contains("original model") == true)
        await #expect(throws: AgentError.invariantViolation(
            "Retry this request with the original model. Start a new conversation to choose another model."
        )) {
            _ = try await reopened.manager.transitionProvider(
                agentID: reopened.agentID, sessionID: rejected.sessionID, to: anotherDestination,
                identity: AgentCommandIdentity(operationID: "wrong-destination", expectedRevision: rejected.revision))
        }
        #expect(await alternate.acquisitions == 0)
        #expect(await alternate.requests.isEmpty)
        #expect(try await reopened.manager.session(agentID: reopened.agentID, id: rejected.sessionID) == rejected)
        #expect(reopened.draft == "Do not consume this newer draft")

        // A refreshed account can advertise the very same provider/model IDs.
        // A deliberately replaced scope must not be acquired or written as a new binding.
        let originalScope = await original.scope
        let acquisitionCount = await original.acquisitions
        await original.replaceScope(UUID())
        await #expect(throws: AgentError.invariantViolation(
            "Retry this request with the original model. Start a new conversation to choose another model."
        )) {
            _ = try await reopened.manager.transitionProvider(
                agentID: reopened.agentID, sessionID: rejected.sessionID, to: destination,
                identity: AgentCommandIdentity(operationID: "same-ids-different-scope", expectedRevision: rejected.revision))
        }
        #expect(await original.acquisitions == acquisitionCount)
        #expect(await original.requests.count == 1)
        await original.replaceScope(originalScope)
        try #require(try await reopened.manager.session(agentID: reopened.agentID, id: rejected.sessionID) == rejected)
        #expect(reopened.draft == "Do not consume this newer draft")

        reopened.retryRejectedRequest()
        try await settle(reopened)
        #expect(reopened.snapshot?.status == .completed && reopened.snapshot?.sessionID == rejected.sessionID)
        #expect(reopened.draft == "Do not consume this newer draft")
        let recovered = try #require(reopened.snapshot)
        #expect(recovered.messages.filter { $0.toolCallID == tool.toolCallID }.count == 1)

        reopened.newTask()
        #expect(reopened.firstTextSkillName == nil)
        reopened.draft = prompt
        reopened.submit()
        try await settle(reopened)
        #expect(reopened.snapshot?.status == .completed)
        let requests = await original.requests
        try #require(requests.count == 3)
        #expect(requests.map { $0.messages.first(where: { $0.role == .user })?.content } == [prompt, prompt, prompt])
        #expect(requests[1].messages.filter { $0.role == .tool }.map(\.toolCallID) == [tool.toolCallID])
        #expect(!requests[2].messages.contains { $0.role == .tool || !$0.toolCalls.isEmpty })
        #expect(await alternate.acquisitions == 0)
        #expect(await alternate.requests.isEmpty)
        #expect(try await library.selectedSkills().map(\.name) == ["field-card"])

        let ordinary = try #require(reopened.snapshot)
        let ordinaryAnswer = try #require(ordinary.messages.last)
        let recordedAnswer = try #require(recovered.messages.last)
        await reopened.openSession(recovered.sessionID)
        let installed = try #require(reopened.skills.first { $0.name == "field-card" })
        #expect(installed.instructions.contains(marker))
        let recordedActivity = try #require(reopened.skillActivity(for: recordedAnswer.id))
        #expect(recordedActivity == .init(loadNames: [installed.name], reads: 0, failures: 0))
        #expect(recordedActivity.loads == 1)

        // Exercise the real package deletion transaction without accessing Apple's
        // app-wide Skill Keychain service. Only this fixture's root is used.
        let fixtureAgent = store.rootURL.appendingPathComponent("agents").appendingPathComponent(reopened.agentID)
        let fixtureWorkspace = SkillWorkspace(supportRootURL: fixtureAgent,
                                              userSkillsRootURL: fixtureAgent.appendingPathComponent("skills"))
        let fileBackedLibrary = SkillLibrary(
            workspace: fixtureWorkspace,
            secretStore: FileSkillSecretStore(fileURL: root.appendingPathComponent("only-fixture-skill-secrets.json")))
        #expect(try await fileBackedLibrary.skill(named: installed.name)?.instructions == installed.instructions)
        try await fileBackedLibrary.removeCustomSkill(named: installed.name)
        try await reopened.refreshCatalog()
        #expect(!reopened.skills.contains { $0.name == installed.name })

        let replacementRoot = root.appendingPathComponent("replacement")
        try FileManager.default.createDirectory(at: replacementRoot, withIntermediateDirectories: true)
        try Data("---\nname: field-card\ndescription: Replacement local reference.\n---\nUnrelated replacement instructions.\n".utf8)
            .write(to: replacementRoot.appendingPathComponent("SKILL.md"))
        await reopened.importSkill(from: replacementRoot)
        let replacement = try #require(reopened.skills.first { $0.name == installed.name })
        #expect(replacement.instructions != installed.instructions && !replacement.selected)
        #expect(reopened.snapshot == recovered)
        // The replacement did not run. Only the old answer retains the recorded load.
        #expect(reopened.skillActivity(for: recordedAnswer.id) == recordedActivity)
        #expect(reopened.skillActivity(for: ordinaryAnswer.id) == nil)

        await reopened.openSession(ordinary.sessionID)
        #expect(reopened.snapshot == ordinary)
        #expect(reopened.skillActivity(for: recordedAnswer.id) == nil)
        #expect(reopened.skillActivity(for: ordinaryAnswer.id) == .init(loadNames: [], reads: 0, failures: 0))

        await reopened.openSession(recovered.sessionID)
        #expect(reopened.snapshot == recovered)
        #expect(reopened.skillActivity(for: recordedAnswer.id) == recordedActivity)
        #expect(reopened.skills.first { $0.name == replacement.name }?.instructions == replacement.instructions)
        #expect(await original.requests.count == 3)

        // A model can choose the installed Skill on an attached turn. Switching
        // only the host context must not reframe that saved reply as new evidence.
        await reopened.setSkill(replacement, selected: true)
        reopened.newTask()
        let attachmentA = AgentUIContext(id: "attachment-A", revision: "1", title: "Synthetic A", content: "Note A")
        let attachmentB = AgentUIContext(id: "attachment-B", revision: "1", title: "Synthetic B", content: "Note B")
        reopened.context = attachmentA
        #expect(reopened.needsOutcomeCheck && !reopened.canSubmit)
        await reopened.retryConversationReadback()
        await original.offerAutomaticLoad(named: replacement.name)
        reopened.draft = "Check the synthetic note."
        try #require(reopened.canSubmit)
        reopened.submit()
        try await settle(reopened)
        let attached = try #require(reopened.snapshot)
        let attachedAnswer = try #require(attached.messages.last)
        #expect(attached.metadata[AgentUIController.contextMetadataKey] == attachmentA.identity)
        let attachedActivity = try #require(reopened.skillActivity(for: attachedAnswer.id))
        #expect(attachedActivity == .init(loadNames: [replacement.name], reads: 0, failures: 0))
        #expect(await original.requests.count == 5)

        reopened.context = attachmentB
        #expect(reopened.isContextStale)
        #expect(reopened.snapshot == attached)
        #expect(reopened.skillActivity(for: attachedAnswer.id) == nil)

        reopened.context = attachmentA
        #expect(!reopened.isContextStale)
        #expect(try await reopened.manager.session(agentID: reopened.agentID, id: attached.sessionID) == attached)
        #expect(reopened.skillActivity(for: attachedAnswer.id) == attachedActivity)
        #expect(await original.requests.count == 5)
    }

    @Test func composerAttachmentsReachTheSelectedAgent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let textFile = root.appendingPathComponent("original.txt")
        try Data("원본 47".utf8).write(to: textFile)
        let file = try ComposerItem.file(textFile)
        #expect(file.excerpt == "원본 47")
        let page = root.appendingPathComponent("note.pdf")
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let pdf = try #require(CGContext(page as CFURL, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.textPosition = CGPoint(x: 30, y: 100)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "pool 47")), pdf)
        pdf.endPDFPage()
        pdf.closePDF()
        let document = try ComposerItem.file(page)
        #expect(document.excerpt.contains("pool 47"))
        let picture = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage())
        let bytes = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(output, picture, nil)
        try #require(CGImageDestinationFinalize(output))
        let photo = try ComposerItem.photo(bytes as Data)
        guard case .image(let image) = photo.part else { Issue.record("Image required"); return }
        #expect(image.mimeType == "image/jpeg" && image.data.starts(with: [0xff, 0xd8]))
        #expect(throws: ComposerItem.Failure.self) { try ComposerItem.text(String(repeating: "x", count: 131073)) }
        let client = ComposerClient(providerID: "local")
        let model = try #require(client.modelDescriptor)
        let provider = ClosureModelProviderConnector(
            descriptor: try .init(id: "local", displayName: "Local", kind: .onDevice),
            availability: { .available }, models: { [model] }, acquireRuntime: { _ in
                let scope = await client.acquireScope()
                return .owned(try ModelRuntime(id: .init(rawValue: UUID().uuidString), client: client,
                                               descriptor: model, conversationScope: scope))
            })
        let target = try ModelProviderSelection(providerID: "local", modelID: model.id)
        let controller = AgentUIController(dataStore: .directory(root.appendingPathComponent("store")),
            providers: try ModelProviderRegistry([provider]), initialProvider: target)
        _ = try await controller.manager.createAgent(id: controller.agentID, name: "Fixture", provider: target)
        await controller.open()
        let draft = ComposerAttachments()
        draft.editingText = true
        draft.text = "비교할 문장"
        func waitForImport() async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while draft.loading {
                guard ContinuousClock.now < deadline else { throw CocoaError(.featureUnsupported) }
                try await Task.sleep(for: .milliseconds(4))
            }
        }
        draft.add { _ in file }
        try await waitForImport()
        draft.add(count: 2) { index in
            if index == 1 { throw ComposerItem.Failure.invalid }
            return photo
        }
        try await waitForImport()
        #expect(draft.items.count == 1 && draft.disabled)
        draft.add(count: 2) { _ in
            ComposerItem(label: "사진", part: .image(.init(mimeType: "image/jpeg", data: Data(count: ComposerItem.maxBytes / 2))))
        }
        try await waitForImport()
        #expect(draft.items.count == 1 && draft.disabled)
        draft.add(count: 2) { [photo, document] index in [photo, document][index] }
        try await waitForImport()
        let first = draft.parts
        #expect(first == [file.part, photo.part, document.part, .text(ComposerItem.prefix + "비교할 문장")])
        #expect(!draft.canAdd && !draft.disabled)
        draft.add { _ in file }
        #expect(draft.disabled && draft.parts == first && !draft.loading)
        draft.notice = nil
        controller.draft = "그대로 보존"
        #expect(!controller.submit(attachments: first + [photo.part]))
        #expect(controller.draft == "그대로 보존")
        #expect(!controller.submit(attachments: [.text(String(repeating: "x", count: ComposerItem.maxBytes + 1))]))
        #expect(await client.requests.isEmpty)
        // Exercise a real decode/re-encode and durable turn above the old 2 MiB ceiling.
        let canvas = try #require(CGContext(data: nil, width: 2560, height: 1920, bitsPerComponent: 8, bytesPerRow: 2560 * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let pixels = try #require(canvas.data?.assumingMemoryBound(to: UInt32.self))
        var state: UInt32 = 47
        for i in 0..<(2560 * 1920) {
            state = 1664525 &* state &+ 1013904223
            pixels[i] = state >> 8
        }
        let original = NSMutableData()
        let encoder = try #require(CGImageDestinationCreateWithData(original, UTType.jpeg.identifier as CFString, 1, nil))
        let bitmap = try #require(canvas.makeImage())
        CGImageDestinationAddImage(encoder, bitmap, [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
        try #require(CGImageDestinationFinalize(encoder))
        let source = original as Data
        try #require(source.count > 2 * 1024 * 1024)
        draft.reset()
        draft.add(count: 4) { _ in try ComposerItem.photo(source) }
        try await waitForImport()
        try #require(draft.items.count == 4 && !draft.disabled)
        let total = draft.items.reduce(0) { $0 + $1.size }
        #expect(total > 2 * 1024 * 1024 && total <= 8 * 1024 * 1024)
        #expect(draft.items.allSatisfy { $0.size <= ComposerItem.maxPhotoBytes })
        print("JPEG bytes per input: \(source.count), four converted: \(total)")
        for (question, parts) in [("읽어줘", first), ("사진 네 장 비교", draft.parts), ("다시 비교", [file.part])] {
            controller.draft = question
            let accepted = controller.submit(attachments: parts)
            try #require(accepted)
            try await settle(controller)
            let request = try #require(await client.requests.last)
            let sent = try #require(request.messages.last { $0.role == .user })
            #expect(sent.contentParts == [.text(question)] + parts)
        }
        #expect(await client.requests.count == 3)
    }

    private func settle(_ controller: AgentUIController) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while controller.isBusy || controller.isConnecting {
            guard ContinuousClock.now < deadline else { throw CocoaError(.featureUnsupported) }
            try await Task.sleep(for: .milliseconds(4))
        }
    }
}

private struct ComposerRejection: ModelClientFailure {
    let modelFailureOutcome = ModelRequestFailureOutcome.failed
    let modelFailureCode = "rateLimited"
    let modelFailureDetails: [String: JSONValue] = ["status": .integer(429)]
    let errorDescription: String? = "Synthetic known rejection"
}

private actor ComposerClient: ModelClient {
    nonisolated let providerID: String
    nonisolated let modelDescriptor: ModelDescriptor?
    private(set) var acquisitions = 0
    private(set) var requests: [ModelRequest] = []
    private(set) var scope = UUID()
    private var rejectOnce: Bool
    private var offeredSkill: String?

    init(providerID: String, rejectOnce: Bool = false) {
        self.providerID = providerID
        self.modelDescriptor = .init(id: "fixture", providerID: providerID, capabilities: .allKnown,
                                     contextWindowTokens: 100_000)
        self.rejectOnce = rejectOnce
    }

    func acquireScope() -> UUID { acquisitions += 1; return scope }
    func replaceScope(_ value: UUID) { scope = value }
    func offerAutomaticLoad(named name: String) { offeredSkill = name }

    func generate(request: ModelRequest) async throws -> ModelTurn {
        requests.append(request)
        if rejectOnce {
            rejectOnce = false
            throw ComposerRejection()
        }
        if let offeredSkill {
            self.offeredSkill = nil
            return .init(content: "", toolCalls: [
                .init(id: "attachment-auto-load", name: "load_skill",
                      arguments: ["skill_name": .string(offeredSkill)]),
            ], stopReason: .toolUse)
        }
        return .init(content: "answer-\(requests.count)")
    }

    nonisolated func stream(request: ModelRequest) -> AsyncThrowingStream<ModelEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.started(descriptor: modelDescriptor))
                do { continuation.yield(.completed(try await generate(request: request))); continuation.finish() }
                catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { if case .cancelled = $0 { task.cancel() } }
        }
    }
}
