import Foundation
import Runo
import LanguageModelCore
import LanguageModelRuntime
import RunoSkills

struct AgentPromptSnapshot: Sendable {
  let systemPrompt: String
  let soulDigest: String
}

/// File-first per-Agent workspace under the one `AgentDataStore` root.
///
/// Canonical semantic state is deliberately small:
/// - `SOUL.md`: identity, behavioral invariants and priorities.
/// - `USER.md`: stable user preferences/directives.
/// - `MEMORY.md`: optional curated durable facts/decisions, only for local ownership.
/// - `skills/`: Agent Skills packages and their local state.
///
/// Durable session transcripts/effects remain in `AgentDataStore.storage`; credentials stay in
/// provider/Keychain authority rather than being copied into this workspace.
actor AgentWorkspace {
  static let maximumSoulBytes = 8 * 1_024
  static let maximumUserBytes = 6 * 1_024
  static let maximumMemoryBytes = 12 * 1_024

  let dataStore: AgentDataStore
  private let fileManager: FileManager

  init(dataStore: AgentDataStore, fileManager: FileManager = .default) {
    self.dataStore = dataStore
    self.fileManager = fileManager
  }

  func definitions() throws -> [AgentDefinition] {
    let root = agentsRootURL
    guard fileManager.fileExists(atPath: root.path) else { return [] }
    let entries = try fileManager.contentsOfDirectory(
      at: root,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    )
    var definitions: [AgentDefinition] = []
    for entry in entries where !entry.lastPathComponent.hasPrefix(".creating-") {
      guard try entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
        continue
      }
      definitions.append(try loadDefinition(id: entry.lastPathComponent))
    }
    return definitions.sorted { $0.id < $1.id }
  }

  func create(
    id: String,
    name: String,
    provider: ModelProviderSelection,
    soul: String,
    user: String = "",
    memory: String = "",
    knowledgeOwnership: AgentKnowledgeOwnership = .localCuratedMemory,
    response: AgentResponseConfiguration = .standard,
    allowsAutomaticProviderSelection: Bool = false,
    now: Date = Date()
  ) throws -> AgentDefinition {
    try AgentIdentity.validate(id: id)
    try response.validate()
    try validateDocument(
      soul, name: "SOUL.md", maximumBytes: Self.maximumSoulBytes, allowEmpty: false)
    try validateDocument(
      user, name: "USER.md", maximumBytes: Self.maximumUserBytes, allowEmpty: true)
    switch knowledgeOwnership {
    case .localCuratedMemory:
      try validateDocument(
        memory, name: "MEMORY.md", maximumBytes: Self.maximumMemoryBytes, allowEmpty: true)
    case .conversationOnly, .externalKnowledgeBase:
      guard memory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw ManagedAgentError.localMemoryDisabled
      }
    }

    return try mutationFence.withExclusiveMutation("agent.create") {
      let finalURL = agentRootURL(id: id)
      guard !fileManager.fileExists(atPath: finalURL.path) else {
        throw ManagedAgentError.alreadyExists(id)
      }
      let staging = agentsRootURL.appendingPathComponent(
        ".creating-\(UUID().uuidString)", isDirectory: true)
      try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)

      do {
        let definition = try AgentDefinition(
          id: id,
          name: name,
          provider: provider,
          knowledgeOwnership: knowledgeOwnership,
          allowsAutomaticProviderSelection: allowsAutomaticProviderSelection,
          createdAt: now,
          updatedAt: now
        )
        try writeJSON(definition, to: staging.appendingPathComponent("agent.json"))
        try writeText(soul, to: staging.appendingPathComponent("SOUL.md"))
        try writeText(user, to: staging.appendingPathComponent("USER.md"))
        if knowledgeOwnership == .localCuratedMemory {
          try writeText(memory, to: staging.appendingPathComponent("MEMORY.md"))
        }
        try writeJSON(response, to: staging.appendingPathComponent("RESPONSE.json"))
        try fileManager.createDirectory(
          at: staging.appendingPathComponent("skills", isDirectory: true),
          withIntermediateDirectories: true
        )
        try fileManager.moveItem(at: staging, to: finalURL)
        return definition
      } catch {
        let creationError = error
        if fileManager.fileExists(atPath: staging.path) {
          do {
            try fileManager.removeItem(at: staging)
          } catch {
            throw AgentError.persistenceFailure(
              "Agent creation failed: \(creationError); staging cleanup failed: \(error)"
            )
          }
        }
        throw creationError
      }
    }
  }

  func definition(id: String) throws -> AgentDefinition {
    try loadDefinition(id: id)
  }

  func selectProvider(
    agentID: String,
    provider: ModelProviderSelection,
    allowsAutomaticProviderSelection: Bool = false,
    now: Date = Date()
  ) throws -> AgentDefinition {
    try mutationFence.withExclusiveMutation("agent.selectProvider") {
      let current = try loadDefinition(id: agentID)
      let next = try current.selectingProvider(provider, updatedAt: now, allowsAutomaticProviderSelection: allowsAutomaticProviderSelection)
      try writeJSON(next, to: profileURL(id: agentID), atomic: true)
      return next
    }
  }

  func soul(agentID: String) throws -> String {
    try readText(soulURL(id: agentID), required: true)
  }

  func user(agentID: String) throws -> String {
    try readText(userURL(id: agentID), required: false)
  }

  func memory(agentID: String) throws -> String {
    let definition = try loadDefinition(id: agentID)
    guard definition.knowledgeOwnership == .localCuratedMemory else {
      throw ManagedAgentError.localMemoryDisabled
    }
    return try readText(memoryURL(id: agentID), required: false)
  }

  func setSoul(agentID: String, _ value: String, replacing original: String? = nil) throws {
    try validateDocument(
      value, name: "SOUL.md", maximumBytes: Self.maximumSoulBytes, allowEmpty: false)
    try mutationFence.withExclusiveMutation("agent.setSoul") {
      _ = try loadDefinition(id: agentID)
      try replaceText(value, original: original, at: soulURL(id: agentID), required: true)
    }
  }

  func setUser(agentID: String, _ value: String, replacing original: String? = nil) throws {
    try validateDocument(
      value, name: "USER.md", maximumBytes: Self.maximumUserBytes, allowEmpty: true)
    try mutationFence.withExclusiveMutation("agent.setUser") {
      _ = try loadDefinition(id: agentID)
      try replaceText(value, original: original, at: userURL(id: agentID), required: false)
    }
  }

  func setMemory(agentID: String, _ value: String, replacing original: String? = nil) throws {
    try validateDocument(
      value, name: "MEMORY.md", maximumBytes: Self.maximumMemoryBytes, allowEmpty: true)
    try mutationFence.withExclusiveMutation("agent.setMemory") {
      let definition = try loadDefinition(id: agentID)
      guard definition.knowledgeOwnership == .localCuratedMemory else {
        throw ManagedAgentError.localMemoryDisabled
      }
      try replaceText(value, original: original, at: memoryURL(id: agentID), required: false)
    }
  }

  func responseConfiguration(agentID: String) throws -> AgentResponseConfiguration {
    _ = try loadDefinition(id: agentID)
    let url = agentRootURL(id: agentID).appendingPathComponent("RESPONSE.json")
    let handle = try FileHandle(forReadingFrom: url)
    var closeAttempted = false
    do {
      let data = try handle.read(upToCount: 16 * 1_024 + 1) ?? Data()
      guard data.count <= 16 * 1_024 else {
        throw ManagedAgentError.documentTooLarge("RESPONSE.json")
      }
      let response = try JSONDecoder().decode(AgentResponseConfiguration.self, from: data)
      try response.validate()
      closeAttempted = true
      try handle.close()
      return response
    } catch {
      let primary = error
      guard !closeAttempted else { throw primary }
      closeAttempted = true
      do {
        try handle.close()
      } catch {
        throw AgentError.persistenceFailure(
          "Reading RESPONSE.json failed: \(primary); file descriptor cleanup failed: \(error)"
        )
      }
      throw primary
    }
  }

  func setResponseConfiguration(agentID: String, _ value: AgentResponseConfiguration,
                                replacing original: AgentResponseConfiguration? = nil) throws {
    try value.validate()
    try mutationFence.withExclusiveMutation("agent.setResponseConfiguration") {
      _ = try loadDefinition(id: agentID)
      if let original {
        let current = try responseConfiguration(agentID: agentID)
        if current == value { return }
        guard current == original else { throw AgentError.persistenceFailure("The response settings changed in another editor.") }
      }
      try writeJSON(value, to: agentRootURL(id: agentID).appendingPathComponent("RESPONSE.json"), atomic: true)
      if original != nil, try responseConfiguration(agentID: agentID) != value {
        throw AgentError.persistenceFailure("The saved response settings could not be confirmed.")
      }
    }
  }

  /// Capture the complete baseline under the same fence as cooperating profile writers.
  func conversationProfile(agentID: String) throws -> (AgentPromptSnapshot, AgentResponseConfiguration) {
    try mutationFence.withExclusiveMutation("agent.readProfile") {
      try (promptSnapshot(agentID: agentID), responseConfiguration(agentID: agentID))
    }
  }

  func promptSnapshot(agentID: String) throws -> AgentPromptSnapshot {
    let definition = try loadDefinition(id: agentID)
    let rawSoul = try readText(soulURL(id: agentID), required: true)
    try validateDocument(rawSoul, name: "SOUL.md", maximumBytes: Self.maximumSoulBytes, allowEmpty: false)
    let soul = rawSoul.trimmingCharacters(in: .whitespacesAndNewlines)
    let rawUser = try readText(userURL(id: agentID), required: false)
    try validateDocument(rawUser, name: "USER.md", maximumBytes: Self.maximumUserBytes, allowEmpty: true)
    let user = rawUser.trimmingCharacters(in: .whitespacesAndNewlines)
    let memory: String
    switch definition.knowledgeOwnership {
    case .localCuratedMemory:
      let rawMemory = try readText(memoryURL(id: agentID), required: false)
      try validateDocument(rawMemory, name: "MEMORY.md", maximumBytes: Self.maximumMemoryBytes, allowEmpty: true)
      memory = rawMemory.trimmingCharacters(in: .whitespacesAndNewlines)
    case .conversationOnly, .externalKnowledgeBase:
      memory = ""
    }

    var sections = ["# Soul\n\(soul)"]
    if !user.isEmpty { sections.append("# User\n\(user)") }
    if !memory.isEmpty { sections.append("# Memory\n\(memory)") }
    return AgentPromptSnapshot(
      systemPrompt: sections.joined(separator: "\n\n"),
      soulDigest: SHA256HexDigest.digest(rawSoul)
    )
  }

  func skillWorkspace(agentID: String) throws -> SkillWorkspace {
    _ = try loadDefinition(id: agentID)
    let root = agentRootURL(id: agentID)
    return SkillWorkspace(
      supportRootURL: root,
      userSkillsRootURL: root.appendingPathComponent("skills", isDirectory: true)
    )
  }

  private var agentsRootURL: URL {
    dataStore.rootURL.appendingPathComponent("agents", isDirectory: true)
  }

  private var mutationFence: AgentWorkspaceMutationFence {
    AgentWorkspaceMutationFence(agentsRootURL: agentsRootURL)
  }

  private func agentRootURL(id: String) -> URL {
    agentsRootURL.appendingPathComponent(id, isDirectory: true)
  }

  private func profileURL(id: String) -> URL {
    agentRootURL(id: id).appendingPathComponent("agent.json", isDirectory: false)
  }

  private func soulURL(id: String) -> URL {
    agentRootURL(id: id).appendingPathComponent("SOUL.md", isDirectory: false)
  }

  private func userURL(id: String) -> URL {
    agentRootURL(id: id).appendingPathComponent("USER.md", isDirectory: false)
  }

  private func memoryURL(id: String) -> URL {
    agentRootURL(id: id).appendingPathComponent("MEMORY.md", isDirectory: false)
  }

  private func loadDefinition(id: String) throws -> AgentDefinition {
    try AgentIdentity.validate(id: id)
    let url = profileURL(id: id)
    guard fileManager.fileExists(atPath: url.path) else { throw ManagedAgentError.notFound(id) }
    let data = try Data(contentsOf: url, options: [.mappedIfSafe])
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let definition = try decoder.decode(AgentDefinition.self, from: data)
    guard definition.id == id, definition.schemaVersion == AgentDefinition.currentSchemaVersion
    else {
      throw ManagedAgentError.invalidDefinition
    }
    return definition
  }

  private func validateDocument(
    _ value: String,
    name: String,
    maximumBytes: Int,
    allowEmpty: Bool
  ) throws {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if !allowEmpty, normalized.isEmpty { throw ManagedAgentError.emptySoul }
    guard value.utf8.count <= maximumBytes else { throw ManagedAgentError.documentTooLarge(name) }
  }

  private func readText(_ url: URL, required: Bool) throws -> String {
    guard fileManager.fileExists(atPath: url.path) else {
      if required { throw ManagedAgentError.invalidDefinition }
      return ""
    }
    return try String(contentsOf: url, encoding: .utf8)
  }

  /// The caller holds the workspace mutation fence through comparison, publication and readback.
  private func replaceText(_ value: String, original: String?, at url: URL, required: Bool) throws {
    if let original {
      let current = try readText(url, required: required)
      if current.utf8.elementsEqual(value.utf8) { return }
      guard current.utf8.elementsEqual(original.utf8) else {
        throw AgentError.persistenceFailure("The document changed in another editor.")
      }
    }
    try writeText(value, to: url, atomic: true)
    if original != nil {
      let stored = try readText(url, required: required)
      guard stored.utf8.elementsEqual(value.utf8) else {
        throw AgentError.persistenceFailure("The saved document could not be confirmed.")
      }
    }
  }

  private func writeText(_ value: String, to url: URL, atomic: Bool = false) throws {
    let data = Data(value.utf8)
    if atomic {
      try data.write(to: url, options: [.atomic])
    } else {
      try data.write(to: url)
    }
  }

  private func writeJSON<T: Encodable>(_ value: T, to url: URL, atomic: Bool = false) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    var data = try encoder.encode(value)
    data.append(0x0A)
    try data.write(to: url, options: atomic ? [.atomic] : [])
  }

  func saveExecutionSnapshot(_ snapshot: ManagedExecutionSnapshot, agentID: String) throws -> String {
    let bytes = try snapshot.encoded()
    let digest = SHA256HexDigest.digest(bytes)
    return try mutationFence.withExclusiveMutation("agent.executionSnapshot") {
      let url = try executionSnapshotURL(agentID: agentID, digest: digest)
      if !fileManager.fileExists(atPath: url.path) {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url, options: .atomic)
      }
      _ = try loadExecutionSnapshot(agentID: agentID, digest: digest)
      return digest
    }
  }

  func loadExecutionSnapshot(agentID: String, digest: String) throws -> ManagedExecutionSnapshot {
    let url = try executionSnapshotURL(agentID: agentID, digest: digest)
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true,
      let size = values.fileSize, size <= ManagedExecutionSnapshot.maximumBytes
    else { throw ManagedAgentError.executionSnapshotUnavailable }
    let bytes = try Data(contentsOf: url)
    guard SHA256HexDigest.digest(bytes) == digest else {
      throw ManagedAgentError.executionSnapshotUnavailable
    }
    return try ManagedExecutionSnapshot.decode(bytes)
  }

  private func executionSnapshotURL(agentID: String, digest: String) throws -> URL {
    try AgentIdentity.validate(id: agentID)
    guard digest.utf8.count == 64,
      digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
    else { throw ManagedAgentError.executionSnapshotUnavailable }
    _ = try loadDefinition(id: agentID)
    let root = agentRootURL(id: agentID).standardizedFileURL.resolvingSymlinksInPath()
    let directory = root.appendingPathComponent("runtime/managed-execution-snapshots", isDirectory: true)
    guard directory.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else {
      throw ManagedAgentError.executionSnapshotUnavailable
    }
    return directory.appendingPathComponent(digest + ".json", isDirectory: false)
  }
}
