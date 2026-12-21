import Foundation
import RunoDomain
import RunoSkills

struct ManagedExecutionSnapshot: Codable, Sendable {
  static let currentVersion = "native-agent.execution-snapshot/1"
  static let maximumBytes = 32 * 1_024 * 1_024

  let schemaVersion: String
  let systemPrompt: String
  let soulDigest: String
  let response: AgentResponseConfiguration
  let responseDigest: String
  let skills: [ManagedSkill]
  let skillDigest: String
  let tools: [ToolDefinition]

  init(
    prompt: AgentPromptSnapshot,
    response: AgentResponseConfiguration,
    responseDigest: String,
    skillSnapshot: AgentSkillSnapshot,
    tools: [ToolDefinition]
  ) {
    schemaVersion = Self.currentVersion
    systemPrompt = prompt.systemPrompt
    soulDigest = prompt.soulDigest
    self.response = response
    self.responseDigest = responseDigest
    skills = skillSnapshot.selectedSkills
    skillDigest = skillSnapshot.digest
    self.tools = tools
  }

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .millisecondsSince1970
    let bytes = try encoder.encode(self)
    guard bytes.count <= Self.maximumBytes else {
      throw AgentError.budgetExceeded("Managed execution snapshot exceeds its storage limit.")
    }
    return bytes
  }

  static func decode(_ bytes: Data) throws -> Self {
    guard bytes.count <= maximumBytes else {
      throw AgentError.budgetExceeded("Managed execution snapshot exceeds its storage limit.")
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .millisecondsSince1970
    let value = try decoder.decode(Self.self, from: bytes)
    // The workspace verifies the content hash. Policy matching belongs to
    // execution so a change in wording cannot hide an outstanding receipt.
    guard value.schemaVersion == currentVersion, !value.systemPrompt.isEmpty,
      value.responseDigest.utf8.count == 64,
      value.responseDigest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else { throw ManagedAgentError.executionSnapshotUnavailable }
    return value
  }
}
