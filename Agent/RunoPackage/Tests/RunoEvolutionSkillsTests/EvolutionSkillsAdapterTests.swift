import Foundation
import Testing
@testable import RunoDomain
@testable import RunoEvolution
@testable import RunoEvolutionSkills
@testable import RunoSkills

private func adapterTempRoot() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
}

private func makeProposal(
    sourceID: String = "mobile-skill",
    before: String = "old instructions",
    after: String = "new instructions"
) -> EvolutionApplyProposal {
    EvolutionApplyProposal(
        id: "proposal-1",
        runID: "run-1",
        sourceID: sourceID,
        sourceName: sourceID,
        candidateID: "candidate-1",
        candidateTitle: "Candidate",
        rationale: "improves mobile behavior",
        baselineValidationScore: 0.2,
        candidateValidationScore: 0.9,
        beforeContent: before,
        afterContent: after,
        recommendation: "review_only: selected",
        requiresHostApproval: true,
        status: .pendingHostApproval
    )
}

private func makeLibrary(root: URL) -> SkillLibrary {
    SkillLibrary(
        workspace: SkillWorkspace(
            supportRootURL: root.appendingPathComponent("Support", isDirectory: true),
            userSkillsRootURL: root.appendingPathComponent("Documents/Skills", isDirectory: true)
        )
    )
}

@Test
func approvedEvolutionProposalImportsCustomSkill() async throws {
    let root = adapterTempRoot()
    let library = makeLibrary(root: root)
    let adapter = EvolutionSkillApplyAdapter(library: library)

    let result = try await adapter.applyApprovedProposal(
        makeProposal(sourceID: "Mobile Skill"),
        approval: EvolutionSkillApplyApproval(
            approvalID: "approval-1",
            reviewerID: "host-user",
            approved: true,
            reason: "reviewed"
        )
    )

    #expect(result.operation == .imported)
    #expect(result.skill.name == "mobile-skill")
    #expect(result.skill.instructions == "new instructions")
    #expect(try await library.skill(named: "mobile-skill")?.instructions == "new instructions")
}

@Test
func approvedInstructionsCannotReplaceAnExistingSkillPackage() async throws {
    let root = adapterTempRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = makeLibrary(root: root)
    let source = root.appendingPathComponent("mobile-skill", isDirectory: true)
    let references = source.appendingPathComponent("references", isDirectory: true)
    try FileManager.default.createDirectory(at: references, withIntermediateDirectories: true)
    let markdown = """
        ---
        name: mobile-skill
        description: Existing package.
        compatibility: Requires the mobile host.
        metadata:
          runo-execution-target: mobile-app
          default-selected: false
        ---
        old instructions
        """
    let referencePath = "references/guide.md"
    try Data(markdown.utf8).write(to: source.appendingPathComponent("SKILL.md"))
    try Data("Original reference".utf8).write(to: source.appendingPathComponent(referencePath))

    let imported = try await library.importSkill(fromDirectoryURL: source, selected: false)
    let original = try await library.packageDocument(skillName: imported.name, relativePath: "SKILL.md")
    let reference = try await library.packageDocument(skillName: imported.name, relativePath: referencePath)
    try #require(imported.instructions == "old instructions" && !imported.selected)
    try #require(imported.capabilityRequirements.executionTarget == .mobileApp && imported.defaultSelected == false)
    try #require(original.content == markdown && reference.content == "Original reference")
    let adapter = EvolutionSkillApplyAdapter(library: library)

    do {
        _ = try await adapter.applyApprovedProposal(
            makeProposal(sourceID: imported.name, after: "updated instructions"),
            approval: EvolutionSkillApplyApproval(
                approvalID: "approval-2",
                reviewerID: "host-user",
                approved: true
            )
        )
        Issue.record("An instruction-only proposal must not replace the whole package.")
    } catch let error as EvolutionSkillApplyError {
        guard case let .invalidProposal(message) = error else { throw error }
        #expect(message.contains("SKILL.md editor") && message.contains("execution requirements"))
    }

    #expect(try await library.packageDocument(skillName: imported.name, relativePath: "SKILL.md") == original)
    #expect(try await library.packageDocument(skillName: imported.name, relativePath: referencePath) == reference)
    let unchanged = try #require(try await library.skill(named: imported.name))
    #expect(unchanged.capabilityRequirements == imported.capabilityRequirements)
    #expect(unchanged.defaultSelected == imported.defaultSelected && unchanged.selected == imported.selected)
}

@Test
func evolutionProposalRequiresPositiveHostApproval() async throws {
    let library = makeLibrary(root: adapterTempRoot())
    let adapter = EvolutionSkillApplyAdapter(library: library)

    await #expect(throws: EvolutionSkillApplyError.self) {
        _ = try await adapter.applyApprovedProposal(
            makeProposal(),
            approval: EvolutionSkillApplyApproval(
                approvalID: "approval-denied",
                reviewerID: "host-user",
                approved: false,
                reason: "not safe"
            )
        )
    }
}

@Test
func approvalProposalIDMismatchIsRejected() async throws {
    let library = makeLibrary(root: adapterTempRoot())
    let adapter = EvolutionSkillApplyAdapter(library: library)
    let proposal = makeProposal()

    await #expect(throws: EvolutionSkillApplyError.self) {
        _ = try await adapter.applyApprovedProposal(
            proposal,
            approval: EvolutionSkillApplyApproval(
                approvalID: "approval-mismatch",
                reviewerID: "host-user",
                approved: true,
                proposalID: "other-proposal"
            )
        )
    }
}

@Test
func noOpEvolutionProposalIsRejected() async throws {
    let library = makeLibrary(root: adapterTempRoot())
    let adapter = EvolutionSkillApplyAdapter(library: library)

    await #expect(throws: EvolutionSkillApplyError.self) {
        _ = try await adapter.applyApprovedProposal(
            makeProposal(before: "same", after: "same"),
            approval: EvolutionSkillApplyApproval(
                approvalID: "approval-noop",
                reviewerID: "host-user",
                approved: true,
                proposalID: "proposal-1"
            )
        )
    }
}

@Test
func staleEvolutionProposalCannotOverwriteCurrentImportedSkill() async throws {
    let root = adapterTempRoot()
    let library = makeLibrary(root: root)
    _ = try await library.addCustomTextSkill(
        name: "Mobile Skill",
        description: "Existing",
        instructions: "current instructions",
        requiresSecret: false,
        requiresSecretDescription: "",
        homepage: ""
    )
    let adapter = EvolutionSkillApplyAdapter(library: library)

    await #expect(throws: EvolutionSkillApplyError.self) {
        _ = try await adapter.applyApprovedProposal(
            makeProposal(
                sourceID: "mobile-skill",
                before: "stale instructions",
                after: "candidate instructions"
            ),
            approval: EvolutionSkillApplyApproval(
                approvalID: "approval-stale",
                reviewerID: "host-user",
                approved: true,
                proposalID: "proposal-1"
            )
        )
    }

    #expect(try await library.skill(named: "mobile-skill")?.instructions == "current instructions")
}
