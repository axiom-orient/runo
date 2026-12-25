import Foundation
import LanguageModelCore
import LanguageModelRuntime
import Runo
import RunoDomain
import RunoManager
import RunoMemory
import RunoTestSupport
import Testing

struct ConversationMemoryTests {
  private func registry(_ turns: [ModelTurn]) throws -> (ModelProviderRegistry, ScriptedModelClient) {
    let descriptor = ModelDescriptor(id: "model", providerID: "local", displayName: "Local",
      capabilities: .allKnown, contextWindowTokens: 16_000)
    let client = ScriptedModelClient(providerID: "local", modelDescriptor: descriptor, scriptedTurns: turns)
    let local = ClosureModelProviderConnector(
      descriptor: try .init(id: "local", displayName: "Local", kind: .onDevice),
      availability: { .available }, models: { [descriptor] },
      acquireRuntime: { _ in .owned(try makeTestModelRuntime(client)) })
    let remote = ClosureModelProviderConnector(
      descriptor: try .init(id: "server", displayName: "Server", kind: .remote),
      availability: { Issue.record("Private recall reached a remote provider"); return .available },
      models: { [] }, acquireRuntime: { _ in throw CancellationError() })
    return (try ModelProviderRegistry([local, remote]), client)
  }

  @Test func generalAndCharacterStayPinnedWithoutLongTermMemory() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let (providers, client) = try registry([.init(content: "ok"), .init(content: "hello")])
    let manager = AgentManager(dataStore: .directory(root), providers: providers)
    _ = try await manager.createAgent(id: "guide", name: "Guide",
      provider: .init(providerID: "local"), knowledgeOwnership: .conversationOnly)
    let scene = try AgentCharacterScene(agentID: "guide", sessionID: "general", role: "guide", goal: "listen")
    let options = try AgentResponseOptions(scene: scene)
    await #expect(throws: AgentResponseError.invalidRequest) {
      try await manager.run(agentID: "guide", input: "hi", sessionID: "general", metadata: options.metadata)
    }
    #expect(await client.callCount() == 0)
    _ = try await manager.run(agentID: "guide", input: "hi", sessionID: "general")
    try await manager.setResponseConfiguration(agentID: "guide", .init(character: .init(name: "Nari")))
    _ = try await manager.run(agentID: "guide", input: "hi", sessionID: "role")
    #expect(try await manager.conversationMode(agentID: "guide", sessionID: "general") == .general)
    #expect(try await manager.conversationMode(agentID: "guide", sessionID: "role") == .character)
    await #expect(throws: AgentResponseError.invalidRequest) {
      try await manager.send(agentID: "guide", input: "hi", to: "general", metadata: options.metadata)
    }
    await #expect(throws: ManagedAgentError.localMemoryDisabled) {
      try await manager.setMemory(agentID: "guide", "unexpected")
    }
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("agents/guide/MEMORY.md").path))
    let prompts = await client.recordedRequests().compactMap { $0.messages.first?.content }
    try #require(prompts.count == 2)
    #expect(!prompts[0].contains("Nari") && prompts[1].contains("Nari"))
  }

  @Test func mixedSourcesAndUnboundSearchCannotBeRegisteredForManagedRecall() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let controller = MemoryController(configuration: .init(dataDirectory: root.appendingPathComponent("memory")))
    let (providers, _) = try registry([])
    let first = try await controller.tools(for: .init(agentID: "guide", mode: .general, userID: "one", namespace: "a"))
    let second = try await controller.tools(for: .init(agentID: "guide", mode: .general, userID: "one", namespace: "b"))
    for packs in [[first, second], [MemoryToolPack(memory: controller)]] {
      let manager = AgentManager(dataStore: .directory(root), providers: providers, toolPacks: packs)
      await #expect(throws: AgentError.self) {
        try await manager.createAgent(id: "guide", name: "Guide", provider: .init(providerID: "local"),
                                      knowledgeOwnership: .externalKnowledgeBase)
      }
      #expect(try await manager.agents().isEmpty)
    }
  }

  @Test(arguments: [AgentConversationMode.general, .character])
  func approvedMemoryCrossesSessionsOnlyWithinItsBoundPartition(_ mode: AgentConversationMode) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("memory")
    let controller = MemoryController(configuration: .init(dataDirectory: directory))
    let binding = try AgentMemoryBinding(agentID: "guide", mode: mode, userID: "alice", namespace: "one")
    let pack = try await controller.tools(for: binding)
    let call = ToolCall(id: "find", name: "memory.search", arguments: ["query": "jasmine"])
    let (providers, client) = try registry([.init(content: "invented"),
      .init(content: "", toolCalls: [call]), .init(content: "recall")])
    let data = AgentDataStore.directory(root.appendingPathComponent("agent"))
    let manager = AgentManager(dataStore: data, providers: providers, toolPacks: [pack], approval: .deferToHost)
    let character = try AgentCharacterProfile(name: "Nari")
    let response = try AgentResponseConfiguration(character: mode == .character ? character : nil)
    let provider = try ModelProviderSelection(providerID: "local")
    await #expect(throws: AgentError.self) {
      try await manager.createAgent(id: "other", name: "Other", provider: provider,
        knowledgeOwnership: .externalKnowledgeBase, response: response)
    }
    let created = try await manager.createAgent(id: "guide", name: "Guide", provider: provider, response: response)
    #expect(created.knowledgeOwnership == .externalKnowledgeBase)
    #expect(await manager.providerCatalog().map(\.id) == ["local"])
    await #expect(throws: ModelGenerationFailure.self) {
      try await manager.selectProvider(agentID: "guide", .init(providerID: "server"))
    }
    let first = try await manager.run(agentID: "guide", input: "I like jasmine tea.", sessionID: "first")
    let user = try #require(first.messages.first { $0.role == .user })
    let assistant = try #require(first.messages.first { $0.role == .assistant })
    let revision = first.snapshot.revision
    await #expect(throws: AgentError.self) {
      try await pack.rememberUserMessage(from: data.storage, sessionID: "first",
                                         expectedRevision: revision, messageID: assistant.id)
    }
    await #expect(throws: AgentError.self) {
      try await pack.rememberUserMessage(from: data.storage, sessionID: "first",
                                         expectedRevision: revision - 1, messageID: user.id)
    }
    await #expect(throws: AgentError.self) {
      let opposite = try AgentResponseConfiguration(character: mode == .character ? nil : character)
      try await manager.setResponseConfiguration(agentID: "guide", opposite)
    }
    let saved = try await pack.rememberUserMessage(from: data.storage, sessionID: "first",
                                                   expectedRevision: revision, messageID: user.id)
    #expect(saved.insertedMessages == 1)
    let second = try await manager.run(agentID: "guide", input: "Which tea?", sessionID: "second")
    let approval = try #require(try await manager.pendingApproval(agentID: "guide", sessionID: second.sessionID))
    #expect(approval.definition.name == "memory.search")
    #expect(await client.callCount() == 2)
    let other = try await controller.tools(for: .init(agentID: "guide", mode: mode, userID: "bob", namespace: "one"))
    await #expect(throws: AgentError.self) {
      try await other.rememberUserMessage(from: data.storage, sessionID: "first",
                                          expectedRevision: revision, messageID: user.id)
    }
    let changed = AgentManager(dataStore: data, providers: providers, toolPacks: [other], approval: .deferToHost)
    for unauthorized in [changed, AgentManager(dataStore: data, providers: providers)] {
      await #expect(throws: ManagedAgentError.toolSnapshotChanged) {
        try await unauthorized.session(agentID: "guide", id: "first")
      }
      await #expect(throws: ManagedAgentError.toolSnapshotChanged) {
        try await unauthorized.messages(agentID: "guide", sessionID: "first")
      }
    }
    await #expect(throws: ManagedAgentError.toolSnapshotChanged) {
      try await changed.resolveApproval(agentID: "guide", sessionID: "second", requestID: approval.id,
                                        decision: .approved(reason: nil))
    }
    let result = try await manager.resolveApproval(agentID: "guide", sessionID: "second",
      requestID: approval.id, decision: .approved(reason: nil))
    #expect(result.messages.contains { $0.role == .tool && $0.content.contains("jasmine") })
    let context = ToolExecutionContext(sessionID: "test", sessionDirectoryURL: root, sandboxRootURL: root)
    let otherMode = try await controller.tools(for: .init(agentID: "guide",
      mode: mode == .character ? .general : .character, userID: "alice", namespace: "one"))
    for candidate in [other, otherMode] {
      let reader = try #require(candidate.executors().first)
      #expect(try await reader.execute(call: call, context: context).output["results"] == .array([]))
    }
    try await pack.forget()
    let reader = try #require(pack.executors().first)
    #expect(try await reader.execute(call: call, context: context).output["results"] == .array([]))
    #expect(try await data.storage.session(id: "first").messages.contains(user))
  }

  @Test func aForkKeepsInstructionsAndOnlyItsOwnUserInputCanBeRemembered() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let controller = MemoryController(configuration: .init(dataDirectory: root.appendingPathComponent("memory")))
    let pack = try await controller.tools(for: .init(agentID: "guide", mode: .general, userID: "one", namespace: "private"))
    let (providers, client) = try registry([.init(content: "first"), .init(content: "branch"), .init(content: "new")])
    let data = AgentDataStore.directory(root.appendingPathComponent("agent"))
    let manager = AgentManager(dataStore: data, providers: providers, toolPacks: [pack])
    _ = try await manager.createAgent(id: "guide", name: "Guide", provider: .init(providerID: "local"),
      soul: "Keep my instructions.", knowledgeOwnership: .externalKnowledgeBase)
    let source = try await manager.run(agentID: "guide", input: "Private note", metadata: ["sensitiveData": .bool(true)])
    let fork = try await manager.fork(agentID: "guide", sessionID: source.sessionID,
      throughMessageIndex: source.messages.count, newSessionID: "branch",
      identity: .init(operationID: "split", expectedRevision: source.snapshot.revision))
    _ = try await manager.resume(agentID: "guide", sessionID: fork.sessionID)
    let branch = try await manager.send(agentID: "guide", input: "I like waffles.", to: fork.sessionID)
    let users = branch.messages.filter { $0.role == .user }
    try #require(users.count == 2)
    await #expect(throws: AgentError.self) {
      try await pack.rememberUserMessage(from: data.storage, sessionID: fork.sessionID,
                                         expectedRevision: branch.snapshot.revision, messageID: users[0].id)
    }
    let saved = try await pack.rememberUserMessage(from: data.storage, sessionID: fork.sessionID,
      expectedRevision: branch.snapshot.revision, messageID: users[1].id)
    #expect(saved.insertedMessages == 1)
    let request = try #require(await client.recordedRequests().last)
    #expect(request.messages.first?.content.contains("Keep my instructions.") == true)
    #expect(request.messages.first { $0.role == .user }?.metadata.isEmpty == true)
    #expect(request.metadata[TurnOrigin.forkKey] == nil)
    #expect(request.metadata[TurnOrigin.inheritedCountKey] == nil)
  }

  @Test func sensitiveConversationCannotBeIndexedBySelectingAnOrdinaryLookingMessage() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let controller = MemoryController(configuration: .init(dataDirectory: root.appendingPathComponent("memory")))
    let pack = try await controller.tools(for: .init(agentID: "guide", mode: .general, userID: "one", namespace: "private"))
    let (providers, _) = try registry([.init(content: "ok")])
    let data = AgentDataStore.directory(root.appendingPathComponent("agent"))
    let manager = AgentManager(dataStore: data, providers: providers, toolPacks: [pack])
    _ = try await manager.createAgent(id: "guide", name: "Guide", provider: .init(providerID: "local"),
                                     knowledgeOwnership: .externalKnowledgeBase)
    let run = try await manager.run(agentID: "guide", input: "Private note", metadata: ["sensitiveData": .bool(true)])
    let message = try #require(run.messages.first { $0.role == .user })
    await #expect(throws: AgentError.self) {
      try await pack.rememberUserMessage(from: data.storage, sessionID: run.sessionID,
                                         expectedRevision: run.snapshot.revision, messageID: message.id)
    }
  }
}
