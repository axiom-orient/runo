import Foundation
import Testing
import KnowledgeCore
import KnowledgeRuntime
import SourceCapture

private func tempDir(_ prefix: String) throws -> URL {
    try SimulatorTestSupport.makeTemporaryDirectory(prefix)
}

private func sampleProjectionWrite(slug: String, title: String, body: String, kind: ProjectionKind, space: ProjectionSpace, authorityIDs: [String] = [], generatedAt: String = "2026-04-07T12:00:00Z") -> ProjectionWrite {
    let metadata = ProjectionMetadata(
        projectionKind: kind,
        projectionSpace: space,
        subjectKind: "project",
        subjectID: "swift-ios",
        authorityIDs: authorityIDs,
        sourceIDs: ["src_bridge"],
        claimIDs: [],
        historical: false,
        approvalRequired: space == .playbook
    )
    var document = ProjectionDocument(
        version: projectionDocumentVersion,
        slug: slug,
        title: title,
        bodyMD: body,
        metadata: metadata,
        generatedFromHash: "",
        generatedAt: generatedAt
    )
    document.generatedFromHash = projectionDocumentHash(document)
    return ProjectionWrite(slug: slug, state: .accepted, document: document)
}

@Test func searchToolRoundTripsJSON() async throws {
    let root = try tempDir("ask-bridge")
    let runtime = ASKRuntime(root: root)
    _ = try runtime.ensureVault()
    let write = sampleProjectionWrite(slug: "wiki/current-swift-ios", title: "Current design", body: "Ask remains the truth owner.", kind: .currentSnapshot, space: .wiki, authorityIDs: ["auth_current"])
    let patch = try runtime.planProjectionRefresh(RefreshProjectionRequest(version: refreshProjectionRequestVersion, requestedAt: "2026-04-07T12:10:00Z", trigger: "seed", proposedWrites: [write]))
    let receipt = try runtime.buildReceipt(for: patch.patch, decision: .approved, decidedBy: "reviewer", decidedAt: "2026-04-07T12:11:00Z")
    _ = try runtime.apply(patch.patch, receipt)

    let bridge = ASKJSONToolExecutor(runtime: runtime)
    let json = try await bridge.execute(tool: "ask.search", argumentsJSON: #"{"query":"truth owner","limit":5}"#)
    let result = try CanonicalJSON.decoder().decode(SearchResult.self, from: Data(json.utf8))
    #expect(result.hits.first?.projectionSlug == "wiki/current-swift-ios")
}

@Test func queryToolReturnsFileBackPatchWithoutApplying() async throws {
    let root = try tempDir("ask-bridge-query")
    defer { try? FileManager.default.removeItem(at: root) }
    let runtime = ASKRuntime(root: root)
    _ = try runtime.ensureVault()
    let playbook = sampleProjectionWrite(slug: "playbook/ask-design", title: "Ask design guidance", body: "Use a thin bridge and keep truth ownership in Ask.", kind: .playbookEntry, space: .playbook, authorityIDs: ["auth_current"])
    let patch = try runtime.planProjectionRefresh(RefreshProjectionRequest(version: refreshProjectionRequestVersion, requestedAt: "2026-04-07T12:20:00Z", trigger: "seed", proposedWrites: [playbook]))
    let receipt = try runtime.buildReceipt(for: patch.patch, decision: .approved, decidedBy: "reviewer", decidedAt: "2026-04-07T12:21:00Z")
    _ = try runtime.apply(patch.patch, receipt)

    let question = "How should I design the bridge?"
    let requestedAt = "2026-04-07T12:22:00Z"
    let slug = "query/bridge"
    let arguments = try CanonicalJSON.data(for: [
        "question": question, "requested_at": requestedAt, "file_back_slug": slug
    ])
    let events = root.appendingPathComponent(".ask/journal/events")
    let logID = stableID(prefix: "log", parts: ["query", requestedAt, question])
    let event = events.appendingPathComponent(logID + ".json")
    let priorEvents = try FileManager.default.contentsOfDirectory(atPath: events.path).sorted()
    let storage = ASKStorageHealthIntegration.makeVaultStorageHealthRuntime(root: root)
    let before = try await storage.healthReport()
    #expect(before.derivedFreshness.first?.state == .healthy)
    // The seed writer is closed. A read of an existing WAL database may still
    // use SQLite sidecars; verify the durable files without assuming otherwise.
    let databaseFiles = runtime.rebuildableDatabaseURLs
    let mirror = try #require(databaseFiles.first)
    let sidecars = Set(databaseFiles.dropFirst().map { String($0.path.dropFirst(root.path.count + 1)) })
    func durableFiles(_ paths: Set<String>) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for path in paths.subtracting(sidecars) {
            let url = root.appendingPathComponent(path)
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            files[path] = try Data(contentsOf: url)
        }
        return files
    }
    let pathsBefore = Set(try FileManager.default.subpathsOfDirectory(atPath: root.path))
    let filesBefore = try durableFiles(pathsBefore)

    let bridge = ASKJSONToolExecutor(runtime: runtime)
    let json = try await bridge.execute(tool: "ask.query", argsJSON: arguments)
    let pathsAfter = Set(try FileManager.default.subpathsOfDirectory(atPath: root.path))
    #expect(pathsBefore.symmetricDifference(pathsAfter).isSubset(of: sidecars))
    #expect(try durableFiles(pathsAfter) == filesBefore)
    print("ASK fresh mirror SQLite sidecars: \(pathsBefore.intersection(sidecars).sorted()) -> \(pathsAfter.intersection(sidecars).sorted())")
    let result = try CanonicalJSON.decode(QueryResult.self, from: json)
    #expect(result.fileBackPatch?.projectionWrites.first?.slug == slug)
    #expect(try runtime.snapshot().visibleProjections[slug] == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: events.path).sorted() == priorEvents)
    #expect(try await storage.healthReport() == before)

    // The direct writer still records the same event once. Compare the results
    // before the event can change which search index is fresh.
    let audited = try runtime.query(question, requestedAt: requestedAt, fileBackSlug: slug)
    #expect(audited == result)
    let eventBytes = try Data(contentsOf: event)
    #expect(try CanonicalJSON.decode(OperationLogEntry.self, from: eventBytes) == OperationLogEntry(
        logID: logID, occurredAt: requestedAt, opKind: "query", summary: "query executed: " + question
    ))
    let afterAudit = try await storage.healthReport()
    #expect(afterAudit.canonicalGeneration.value != before.canonicalGeneration.value)
    #expect(afterAudit.derivedFreshness.first?.state == .stale)

    _ = try runtime.query(question, requestedAt: requestedAt, fileBackSlug: slug)
    let expectedEvents = (priorEvents + [event.lastPathComponent]).sorted()
    #expect(try FileManager.default.contentsOfDirectory(atPath: events.path).sorted() == expectedEvents)
    #expect(try Data(contentsOf: event) == eventBytes)

    // Stale and missing mirrors both read the journal without repairing it.
    _ = try await bridge.execute(tool: "ask.query", argsJSON: arguments)
    #expect(try await storage.healthReport() == afterAudit)
    try FileManager.default.removeItem(at: mirror)
    let withoutMirror = try await bridge.execute(tool: "ask.query", argsJSON: arguments)
    #expect(try CanonicalJSON.decode(QueryResult.self, from: withoutMirror).fileBackPatch != nil)
    #expect(!FileManager.default.fileExists(atPath: mirror.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: events.path).sorted() == expectedEvents)
}

@Test func readOnlyQueryDoesNotBootstrapMissingVault() async throws {
    let parent = try tempDir("ask-bridge-query-cold")
    defer { try? FileManager.default.removeItem(at: parent) }
    let root = parent.appendingPathComponent("absent-vault")
    let bridge = ASKJSONToolExecutor(root: root)
    let json = try await bridge.execute(
        tool: "ask.query", argsJSON: Data(#"{"question":"fixture question","requested_at":"2026-04-07T12:22:00Z"}"#.utf8)
    )
    let result = try CanonicalJSON.decode(QueryResult.self, from: json)
    #expect(result.results.isEmpty)
    #expect(result.citations.isEmpty)
    #expect(result.fileBackPatch == nil)
    #expect(!FileManager.default.fileExists(atPath: root.path))

    await #expect(throws: ASKError.self) {
        _ = try await bridge.execute(
            tool: "ask.query", argsJSON: Data(#"{"question":"fixture question","requested_at":"not-a-timestamp"}"#.utf8)
        )
    }
    #expect(!FileManager.default.fileExists(atPath: root.path))
}

@Test func readOnlyQueryPropagatesCorruptMirrorMarker() async throws {
    let root = try tempDir("ask-bridge-query-corrupt")
    defer { try? FileManager.default.removeItem(at: root) }
    let runtime = ASKRuntime(root: root)
    _ = try runtime.ensureVault()
    let mirror = root.appendingPathComponent("mirror/knowledge.sqlite")
    try Data().write(to: mirror)
    let marker = root.appendingPathComponent(".ask/generation/canonical.json")
    let corrupt = Data("{".utf8)
    try corrupt.write(to: marker)

    let bridge = ASKJSONToolExecutor(runtime: runtime)
    await #expect(throws: DecodingError.self) {
        _ = try await bridge.execute(
            tool: "ask.query", argsJSON: Data(#"{"question":"fixture question","requested_at":"2026-04-07T12:22:00Z"}"#.utf8)
        )
    }
    #expect(try Data(contentsOf: marker) == corrupt)
    let events = root.appendingPathComponent(".ask/journal/events")
    #expect(try FileManager.default.contentsOfDirectory(atPath: events.path).isEmpty)
}

@Test func auditedQueryStillPropagatesJournalConflict() async throws {
    let root = try tempDir("ask-bridge-query-conflict")
    defer { try? FileManager.default.removeItem(at: root) }
    let runtime = ASKRuntime(root: root)
    _ = try runtime.ensureVault()
    let question = "fixture question"
    let requestedAt = "2026-04-07T12:22:00Z"
    let logID = stableID(prefix: "log", parts: ["query", requestedAt, question])
    let event = root.appendingPathComponent(".ask/journal/events/" + logID + ".json")
    let conflicting = OperationLogEntry(
        logID: logID, occurredAt: requestedAt, opKind: "query", summary: "a different prior event"
    )
    try CanonicalJSON.dump(conflicting, to: event)
    let original = try Data(contentsOf: event)
    _ = try runtime.rebuild()

    let bridge = ASKJSONToolExecutor(runtime: runtime)
    _ = try await bridge.execute(
        tool: "ask.query", argsJSON: try CanonicalJSON.data(for: ["question": question, "requested_at": requestedAt])
    )
    do {
        _ = try runtime.query(question, requestedAt: requestedAt)
        Issue.record("The audited path lost the journal conflict")
    } catch ASKError.journalConflict(_) {}
    #expect(try Data(contentsOf: event) == original)
}

@Test func verifyToolReturnsVerificationReport() async throws {
    let root = try tempDir("ask-bridge-verify")
    let runtime = ASKRuntime(root: root)
    let write = sampleProjectionWrite(slug: "wiki/current-swift-ios", title: "Current design", body: "Ask remains the truth owner.", kind: .currentSnapshot, space: .wiki, authorityIDs: ["auth_current"])
    let patch = try runtime.planProjectionRefresh(RefreshProjectionRequest(version: refreshProjectionRequestVersion, requestedAt: "2026-04-07T12:30:00Z", trigger: "seed", proposedWrites: [write]))
    let payload = try CanonicalJSON.data(for: ["plan": patch.patch])
    let bridge = ASKJSONToolExecutor(runtime: runtime)
    let json = try await bridge.execute(tool: "ask.verify", argumentsJSON: String(decoding: payload, as: UTF8.self))
    let result = try CanonicalJSON.decoder().decode(VerificationReport.self, from: Data(json.utf8))
    #expect(result.patchID == patch.patch.patchID)
}

@Test func importCollectedToolCopiesStagedCaptureAndPreservesMetadata() async throws {
    let staging = try tempDir("ask-bridge-staging")
    let vault = try tempDir("ask-bridge-vault")
    let bundle = try WebCapture.captureHTMLText(
        "<html><head><title>Bridge Import</title></head><body><main><p>This capture should import through the JSON bridge with enough detail to make one fragment.</p></main></body></html>",
        pageURL: "https://example.com/bridge",
        sourceID: "src_bridge",
        observedAt: "2026-04-07T12:40:00Z",
        rawRelpath: defaultRawRelpath(sourceID: "src_bridge", observedAt: "2026-04-07T12:40:00Z")
    )
    let paths = try CaptureStager.stage(bundle, at: staging)
    let bridge = ASKJSONToolExecutor(root: vault)
    let escaped = paths.manifestPath.path
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    let args = #"{"manifest_path":""# + escaped + #""}"#
    let json = try await bridge.execute(tool: "ask.import_collected", argumentsJSON: args)
    let result = try CanonicalJSON.decoder().decode(ASKImportedCapture.self, from: Data(json.utf8))
    #expect(result.sourceID == "src_bridge")
    #expect(result.rawRelpath == bundle.manifest.rawRelpath)
    #expect(result.contentHash == bundle.manifest.contentHash)
    #expect(FileManager.default.fileExists(atPath: vault.appendingPathComponent(bundle.manifest.rawRelpath).path))
}


@Test func contractListsCanonicalToolNames() async throws {
    let bridge = ASKJSONToolExecutor(root: try tempDir("ask-bridge-contract"))
    let json = try await bridge.execute(tool: "ask.contract")
    let contract = try CanonicalJSON.decoder().decode(ASKJSONBridgeContract.self, from: Data(json.utf8))
    #expect(contract.version == ASKJSONBridgeSchema.version)
    let expected = Set([
        "ask.contract",
        "ask.state.summary",
        "ask.search",
        "ask.read_projection",
        "ask.query",
        "ask.review_queue",
        "ask.pending_patches",
        "ask.read_patch",
        "ask.lint",
        "ask.import_collected",
        "ask.plan_evidence_ingest",
        "ask.verify",
    ])
    let names = contract.tools.map(\.name)
    #expect(Set(names) == expected)
    #expect(Set(names).count == names.count)
    #expect(!names.contains("ask.apply"))
    #expect(!names.contains("ask.rebuild"))
}

@Test func mutationToolsAreRejected() async throws {
    let bridge = ASKJSONToolExecutor(root: try tempDir("ask-bridge-policy"))
    do {
        _ = try await bridge.execute(tool: "ask.apply", argumentsJSON: "{}")
        Issue.record("ask.apply should not be exposed")
    } catch let error as ASKJSONBridgeError {
        #expect(error == .mutationDenied("ask.apply"))
    }
}

@Test func nonCanonicalAliasesAreRejected() async throws {
    let bridge = ASKJSONToolExecutor(root: try tempDir("ask-bridge-aliases"))
    for alias in ["ask.reviewQueue", "ask.importCollected", "ask.planEvidenceIngest"] {
        do {
            _ = try await bridge.execute(tool: alias, argumentsJSON: "{}")
            Issue.record("\(alias) must not bypass the canonical snake_case contract")
        } catch let error as ASKJSONBridgeError {
            #expect(error == .unknownTool(alias))
        }
    }
}

@Test func unknownArgumentsAreRejectedInsteadOfIgnored() async throws {
    let root = try tempDir("ask-bridge-extra-field")
    let bridge = ASKJSONToolExecutor(root: root)
    do {
        _ = try await bridge.execute(tool: "ask.state.summary", argumentsJSON: #"{"unexpected":true}"#)
        Issue.record("unknown arguments must not be ignored")
    } catch let error as ASKJSONBridgeError {
        #expect(error == .invalidArguments(
            tool: "ask.state.summary",
            reason: "unknown fields: unexpected"
        ))
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
}

@Test func missingRequiredArgumentsUseOneExplicitFailure() async throws {
    let bridge = ASKJSONToolExecutor(root: try tempDir("ask-bridge-missing-field"))
    do {
        _ = try await bridge.execute(tool: "ask.search", argumentsJSON: "{}")
        Issue.record("missing query must be rejected")
    } catch let error as ASKJSONBridgeError {
        #expect(error == .invalidArguments(
            tool: "ask.search",
            reason: "missing required fields: query"
        ))
    }
}

@Test func nonObjectArgumentsUseOneExplicitFailure() async throws {
    let bridge = ASKJSONToolExecutor(root: try tempDir("ask-bridge-non-object"))
    do {
        _ = try await bridge.execute(tool: "ask.search", argumentsJSON: "[]")
        Issue.record("array arguments must be rejected")
    } catch let error as ASKJSONBridgeError {
        #expect(error == .invalidArguments(
            tool: "ask.search",
            reason: "arguments must be a JSON object"
        ))
    }
}


@Test func readProjectionToolReturnsProjectionDocument() async throws {
    let root = try tempDir("ask-bridge-read-projection")
    let runtime = ASKRuntime(root: root)
    _ = try runtime.ensureVault()
    let write = sampleProjectionWrite(slug: "current/swift-ios", title: "Current design", body: "ASK remains the truth owner.", kind: .currentSnapshot, space: .wiki, authorityIDs: ["auth_current"])
    let patch = try runtime.planProjectionRefresh(RefreshProjectionRequest(version: refreshProjectionRequestVersion, requestedAt: "2026-04-10T12:50:00Z", trigger: "seed", proposedWrites: [write]))
    let receipt = try runtime.buildReceipt(for: patch.patch, decision: .approved, decidedBy: "reviewer", decidedAt: "2026-04-10T12:51:00Z")
    _ = try runtime.apply(patch.patch, receipt)

    let bridge = ASKJSONToolExecutor(runtime: runtime)
    let json = try await bridge.execute(tool: "ask.read_projection", argumentsJSON: #"{"slug":"current/swift-ios"}"#)
    let result = try CanonicalJSON.decoder().decode(ProjectionDocument?.self, from: Data(json.utf8))
    #expect(result?.slug == "current/swift-ios")
    #expect(result?.title == "Current design")
}

@Test func pendingPatchToolsExposeStagedPlan() async throws {
    let root = try tempDir("ask-bridge-pending-patch")
    let runtime = ASKRuntime(root: root)
    _ = try runtime.ensureVault()

    let rawText = Data("Bridge pending patch".utf8)
    let rawRelpath = "raw/evidence/2026-04-11/src_bridge_pending.txt"
    let rawURL = root.appendingPathComponent(rawRelpath)
    try FileManager.default.createDirectory(at: rawURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try rawText.write(to: rawURL)

    let collected = CollectedSource(
        sourceID: "src_bridge_pending",
        connector: "local-file-import",
        sourceKind: .file,
        title: "Bridge Pending",
        observedAt: "2026-04-11T18:00:00Z",
        capturedAt: "2026-04-11T18:00:00Z",
        rawRelpath: rawRelpath,
        contentHash: ASKSHA256.prefixedDigest(rawText),
        mimeType: "text/plain",
        language: "en",
        tags: ["pending"],
        metadata: [:],
        fragments: [
            CollectedFragment(
                fragmentID: "frag_bridge_pending_0",
                ordinal: 0,
                locator: [:],
                text: "Bridge pending patch",
                fingerprint: stableHash(["Bridge pending patch"])
            )
        ]
    )
    let request = try toIngestEvidenceRequest(collected, domain: "notes/bridge", requestedAt: "2026-04-11T18:01:00Z")
    let outcome = try runtime.planEvidenceIngest(request)
    try runtime.stage(outcome.patch)

    let bridge = ASKJSONToolExecutor(runtime: runtime)
    let pendingJSON = try await bridge.execute(tool: "ask.pending_patches", argumentsJSON: "{}")
    let pending = try CanonicalJSON.decoder().decode([KnowledgePatchPlan].self, from: Data(pendingJSON.utf8))
    #expect(pending.map(\.patchID).contains(outcome.patch.patchID))

    let readJSON = try await bridge.execute(tool: "ask.read_patch", argumentsJSON: #"{"patch_id":"\#(outcome.patch.patchID)"}"#)
    let loaded = try CanonicalJSON.decoder().decode(KnowledgePatchPlan?.self, from: Data(readJSON.utf8))
    #expect(loaded?.patchID == outcome.patch.patchID)
}
