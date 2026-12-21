import Foundation
import RunoSkills

/// Choice issued by the managed owner of an exact selected Skill snapshot.
public struct ManagedAgentSkillChoice: Sendable, Equatable {
  public let name: String
  let agentID: String
  let issuer: UUID
  let skillDigest: String
}

struct AgentSkillSnapshot: Sendable {
  static var emptyDigest: String { SkillExecutionSnapshot.emptyDigest }

  let executionSnapshot: SkillExecutionSnapshot

  var selectedSkills: [ManagedSkill] { executionSnapshot.selectedSkills }
  var digest: String { executionSnapshot.digest }

  static func make(library: SkillLibrary, requiring name: String? = nil,
                   expectedDigest: String? = nil) async throws -> AgentSkillSnapshot {
    do {
      return AgentSkillSnapshot(executionSnapshot: try await library.captureExecutionSnapshot(
        requiring: name, matching: expectedDigest))
    } catch SkillExecutionSnapshotError.unpinnedRemoteSkill(let name) {
      throw ManagedAgentError.unpinnedRemoteSkill(name)
    } catch SkillExecutionSnapshotError.requiredSkillUnavailable {
      throw ManagedAgentError.selectedSkillUnavailable
    } catch SkillExecutionSnapshotError.requiredSnapshotChanged {
      throw ManagedAgentError.skillSnapshotChanged
    }
  }

  static func restore(library: SkillLibrary, snapshot: ManagedExecutionSnapshot) async throws -> AgentSkillSnapshot {
    AgentSkillSnapshot(executionSnapshot: try await library.restoreExecutionSnapshot(
      skills: snapshot.skills, digest: snapshot.skillDigest))
  }
}
