import RunoDomain
import Foundation
import LanguageModelRuntime

extension SessionCoordinator {
  @discardableResult
  public func startSession(
    userPrompt: String,
    systemPrompt: String? = nil,
    title: String? = nil,
    metadata: [String: JSONValue] = [:],
    requestMetadata: [String: JSONValue] = [:],
    responseContinuation: ResponseContinuationPolicy = .disabled
  ) async throws -> SessionSnapshot {
    try await startSession(
      sessionID: idGenerator(),
      userPrompt: userPrompt,
      systemPrompt: systemPrompt,
      title: title,
      metadata: metadata,
      requestMetadata: requestMetadata,
      responseContinuation: responseContinuation
    )
  }

  @discardableResult
  public func startSession(
    sessionID: String,
    userPrompt: String,
    systemPrompt: String? = nil,
    title: String? = nil,
    metadata: [String: JSONValue] = [:],
    requestMetadata: [String: JSONValue] = [:],
    responseContinuation: ResponseContinuationPolicy = .disabled
  ) async throws -> SessionSnapshot {
    try await startSession(
      sessionID: sessionID,
      userMessage: AgentMessage(
        id: idGenerator(),
        role: .user,
        content: userPrompt,
        createdAt: now(),
        metadata: requestMetadata
      ),
      systemPrompt: systemPrompt,
      title: title,
      metadata: metadata,
      responseContinuation: responseContinuation
    )
  }

  @discardableResult
  public func startSession(
    userContentParts: [ModelContentPart],
    systemPrompt: String? = nil,
    title: String? = nil,
    metadata: [String: JSONValue] = [:],
    requestMetadata: [String: JSONValue] = [:],
    responseContinuation: ResponseContinuationPolicy = .disabled
  ) async throws -> SessionSnapshot {
    try await startSession(
      sessionID: idGenerator(),
      userContentParts: userContentParts,
      systemPrompt: systemPrompt,
      title: title,
      metadata: metadata,
      requestMetadata: requestMetadata,
      responseContinuation: responseContinuation
    )
  }

  @discardableResult
  public func startSession(
    sessionID: String,
    userContentParts: [ModelContentPart],
    systemPrompt: String? = nil,
    title: String? = nil,
    metadata: [String: JSONValue] = [:],
    requestMetadata: [String: JSONValue] = [:],
    responseContinuation: ResponseContinuationPolicy = .disabled
  ) async throws -> SessionSnapshot {
    try await startSession(
      sessionID: sessionID,
      userMessage: AgentMessage(
        id: idGenerator(),
        role: .user,
        contentParts: userContentParts,
        createdAt: now(),
        metadata: requestMetadata
      ),
      systemPrompt: systemPrompt,
      title: title,
      metadata: metadata,
      responseContinuation: responseContinuation
    )
  }

  @discardableResult
  public func startSession(
    sessionID: String,
    userMessage: AgentMessage,
    systemPrompt: String? = nil,
    title: String? = nil,
    metadata: [String: JSONValue] = [:],
    responseContinuation: ResponseContinuationPolicy = .disabled
  ) async throws -> SessionSnapshot {
    try await startSession(sessionID: sessionID, userMessage: userMessage, systemPrompt: systemPrompt,
                           title: title, metadata: metadata, responseContinuation: responseContinuation,
                           initialRead: nil)
  }

  package func startSession(
    sessionID: String?, userPrompt: String, systemPrompt: String?, title: String?,
    metadata: [String: JSONValue], requestMetadata: [String: JSONValue], initialRead: ToolCall
  ) async throws -> SessionSnapshot {
    let user = AgentMessage(id: idGenerator(), role: .user, content: userPrompt,
                            createdAt: now(), metadata: requestMetadata)
    return try await startSession(sessionID: sessionID ?? idGenerator(), userMessage: user,
                                  systemPrompt: systemPrompt, title: title, metadata: metadata,
                                  responseContinuation: .disabled, initialRead: initialRead)
  }

  private func startSession(
    sessionID: String, userMessage: AgentMessage, systemPrompt: String?, title: String?,
    metadata: [String: JSONValue], responseContinuation: ResponseContinuationPolicy,
    initialRead: ToolCall?
  ) async throws -> SessionSnapshot {
    guard sessionID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
      throw AgentError.invalidConfiguration("Session identifier must not be empty.")
    }
    try TurnOrigin.validateUserMetadata(metadata)
    let selectedModelID = modelRuntime.modelDescriptor.id
    try resourceValidator.validateUserMessage(userMessage)
    if let initialRead { try InitialTurnRead.validate(initialRead, registry: registry) }
    try await store.prepare()

    return try await withSessionExecution(sessionID: sessionID) {
      guard try await store.loadSessionRuntimeAdmission(sessionID: sessionID) == nil else {
        throw AgentError.invariantViolation(
          "Session identifier already exists: \(sessionID)."
        )
      }
      let timestamp = now()
      var sessionMetadata = ResponseContinuationMetadata.applying(
        policy: responseContinuation,
        to: metadata
      )
      sessionMetadata.removeValue(forKey: ConversationScope.key)
      let augmentedSystemPrompt = try await promptAugmentor.augmentSystemPrompt(
        PromptAugmentationRequest(
          sessionID: sessionID,
          basePrompt: systemPrompt,
          userPrompt: userMessage.content,
          title: title,
          modelID: selectedModelID,
          metadata: sessionMetadata,
          availableTools: registry.definitions
        )
      )

      sessionMetadata[ConversationScope.key] = ConversationScope.value(
        modelRuntime.conversationScope)
      var durableUser = userMessage
      var initialReadMessage: AgentMessage?
      if let initialRead {
        var requestMetadata = userMessage.metadata
        requestMetadata[TurnOrigin.initialReadKey] = .string(initialRead.id)
        durableUser = AgentMessage(id: userMessage.id, role: .user, contentParts: userMessage.contentParts,
                                  createdAt: userMessage.createdAt, metadata: requestMetadata)
        initialReadMessage = AgentLoopSnapshotTransitions(now: now, idGenerator: idGenerator).assistantMessage(
          for: AgentLoopSnapshotTransitions.hostToolTurn(initialRead, isInitialRead: true),
          containsSensitiveToolCall: false)
      }
      let snapshot = SessionSnapshotTransitions.makeStartedSession(
        input: SessionStartInput(
          sessionID: sessionID,
          userMessage: durableUser,
          systemPrompt: augmentedSystemPrompt,
          title: title,
          modelID: selectedModelID,
          metadata: sessionMetadata,
          providerID: modelRuntime.providerID,
          timestamp: timestamp
        ),
        idGenerator: idGenerator,
        initialReadMessage: initialReadMessage
      )
      try await snapshotWriter.create(snapshot, journalEntries: initialReadMessage.map { [.assistantTurn($0)] } ?? [])

      return try await advanceLoadedSnapshot(snapshot)
    }
  }

  @discardableResult
  public func continueSession(
    sessionID: String,
    userPrompt: String,
    requestMetadata: [String: JSONValue] = [:],
    responseContinuation: ResponseContinuationPolicy? = nil
  ) async throws -> SessionSnapshot {
    try await continueSession(sessionID: sessionID, userPrompt: userPrompt, expectedRevision: nil,
                              requestMetadata: requestMetadata, responseContinuation: responseContinuation)
  }

  package func continueSession(
    sessionID: String,
    userPrompt: String,
    expectedRevision: Int64?,
    requestMetadata: [String: JSONValue],
    responseContinuation: ResponseContinuationPolicy? = nil
  ) async throws -> SessionSnapshot {
    try await continueSession(
      sessionID: sessionID,
      userMessage: AgentMessage(
        id: idGenerator(),
        role: .user,
        content: userPrompt,
        createdAt: now(),
        metadata: requestMetadata
      ),
      expectedRevision: expectedRevision,
      responseContinuation: responseContinuation
    )
  }

  @discardableResult
  public func continueSession(
    sessionID: String,
    userContentParts: [ModelContentPart],
    expectedRevision: Int64? = nil,
    requestMetadata: [String: JSONValue] = [:],
    responseContinuation: ResponseContinuationPolicy? = nil
  ) async throws -> SessionSnapshot {
    try await continueSession(
      sessionID: sessionID,
      userMessage: AgentMessage(
        id: idGenerator(),
        role: .user,
        contentParts: userContentParts,
        createdAt: now(),
        metadata: requestMetadata
      ),
      expectedRevision: expectedRevision,
      responseContinuation: responseContinuation
    )
  }

  @discardableResult
  public func continueSession(
    sessionID: String,
    userMessage: AgentMessage,
    responseContinuation: ResponseContinuationPolicy? = nil
  ) async throws -> SessionSnapshot {
    try await continueSession(sessionID: sessionID, userMessage: userMessage, expectedRevision: nil,
                              responseContinuation: responseContinuation)
  }

  private func continueSession(
    sessionID: String,
    userMessage: AgentMessage,
    expectedRevision: Int64?,
    responseContinuation: ResponseContinuationPolicy?
  ) async throws -> SessionSnapshot {
    try resourceValidator.validateUserMessage(userMessage)

    return try await withSessionExecution(sessionID: sessionID) {
      let (snapshot, admission) = try await loadAdmissionCheckedState(sessionID: sessionID)
      try await snapshotWriter.registerLoadedSnapshotForAdvancement(snapshot)
      if let expectedRevision, snapshot.revision != expectedRevision {
        throw AgentError.invariantViolation("The conversation changed. Refresh before sending.")
      }
      try ConversationScope.validate(snapshot, modelRuntime.conversationScope)
      try InitialTurnRead.requireNoPendingRead(in: snapshot)
      if snapshot.waitState?.kind == .modelInvocation {
        throw AgentError.sessionWaiting(sessionID)
      }
      try requireClearModelInvocation(admission, operation: "Sending")
      var loadedSnapshot = try await prepareRunnableSnapshot(snapshot)
      loadedSnapshot = try SessionSnapshotTransitions.replacingMetadata(
        ResponseContinuationMetadata.applying(
          policy: responseContinuation,
          to: loadedSnapshot.metadata
        ),
        in: loadedSnapshot
      )

      let reduction = try SessionSnapshotTransitions.appendingUserMessage(
        userMessage,
        to: loadedSnapshot,
        timestamp: now()
      )
      let persistedSnapshot = try await snapshotWriter.persist(reduction)
      return try await advanceLoadedSnapshot(persistedSnapshot)
    }
  }

  @discardableResult
  public func run(sessionID: String) async throws -> SessionSnapshot {
    try await withSessionExecution(sessionID: sessionID) {
      let (snapshot, admission) = try await loadAdmissionCheckedState(sessionID: sessionID)
      try await snapshotWriter.registerLoadedSnapshotForAdvancement(snapshot)
      if snapshot.waitState?.kind == .modelInvocation {
        throw AgentError.sessionWaiting(sessionID)
      }
      switch admission.modelInvocationAdmission {
      case .clear:
        let runnable = try await prepareRunnableSnapshot(snapshot)
        return try await advanceLoadedSnapshot(runnable)
      case .unsettled(let key):
        guard snapshot.status == .running, snapshot.waitState == nil else {
          throw AgentError.invariantViolation(
            "An unsettled model invocation conflicts with the current session state. Reconcile the original invocation before resuming."
          )
        }
        // The exact stored request, not a newly projected request, owns recovery.
        _ = try await prepareRunnableSnapshot(snapshot)
        let pending = try await ModelInvocationLedger(store: store, now: now)
          .unsettledInvocation(key: key, in: snapshot)
        try Task.checkCancellation()
        return try await snapshotWriter.persistModelInvocationWait(
          pending, in: snapshot, updatedAt: now()
        )
      case .unverified:
        throw AgentError.invariantViolation(
          "Resume is blocked because the session store cannot verify unsettled model invocations."
        )
      }
    }
  }

  /// Only the scoped continuation below may advance without acquiring another claim.
  fileprivate func advanceReviewed(
    _ snapshot: SessionSnapshot, under reader: SessionRecoveryReader,
    confirmTarget: @Sendable () async throws -> Void
  ) async throws -> SessionSnapshot {
    guard executionAuthority === reader.executionAuthority else {
      throw AgentError.invalidConfiguration("The prepared agent belongs to a different session authority.")
    }
    do {
      try Task.checkCancellation()
      try await snapshotWriter.registerLoadedSnapshotForAdvancement(snapshot)
      let runnable = try await prepareRunnableSnapshot(snapshot)
      try await reader.requireReviewedAdmission(sessionID: snapshot.sessionID, expectedRevision: snapshot.revision)
      try Task.checkCancellation()
      try await confirmTarget()
      try Task.checkCancellation()
      return try await advanceLoadedSnapshot(runnable)
    } catch {
      await snapshotWriter.discardValidationIndex(sessionID: snapshot.sessionID)
      throw error
    }
  }

  public func loadSession(sessionID: String) async throws -> SessionSnapshot {
    try await loadExistingSnapshot(sessionID: sessionID)
  }

  public func loadSessionSummary(sessionID: String) async throws -> SessionSummary {
    if let summaryStore = store as? any SessionSummaryLookupStore {
      guard let summary = try await summaryStore.loadSessionSummary(sessionID: sessionID) else {
        throw AgentError.sessionNotFound(sessionID)
      }
      return summary
    }
    return SessionSummary(snapshot: try await loadExistingSnapshot(sessionID: sessionID))
  }

  public func listSessionSummaries(
    limit: Int = 100,
    offset: Int = 0
  ) async throws -> [SessionSummary] {
    try SessionReadLimits.validatePage(limit: limit, offset: offset)
    guard let summaryStore = store as? any SessionSummaryStore else {
      throw AgentError.unsupportedSurface(
        "Bounded session listing requires a SessionSummaryStore."
      )
    }
    return try await summaryStore.listSessionSummaries(
      limit: limit,
      offset: offset
    )
  }

  public func loadSessionMessages(
    sessionID: String,
    offset: Int = 0,
    limit: Int = 100
  ) async throws -> SessionMessagePage {
    try SessionReadLimits.validatePage(limit: limit, offset: offset)
    guard let messageStore = store as? any SessionMessagePageStore else {
      throw AgentError.unsupportedSurface(
        "Bounded session messages require a SessionMessagePageStore."
      )
    }
    return try await messageStore.loadSessionMessages(
      sessionID: sessionID,
      offset: offset,
      limit: limit
    )
  }

  public func loadArtifact(sessionID: String, artifactID: String) async throws -> Data {
    try await store.loadArtifact(sessionID: sessionID, artifactID: artifactID)
  }

  func loadExistingSnapshot(sessionID: String) async throws -> SessionSnapshot {
    guard let snapshot = try await store.loadSnapshot(sessionID: sessionID) else {
      throw AgentError.sessionNotFound(sessionID)
    }
    try resourceValidator.validate(snapshot: snapshot)
    return snapshot
  }

  func loadExistingSnapshotForAdvancement(sessionID: String) async throws -> SessionSnapshot {
    let snapshot = try await loadAdmissionCheckedSnapshot(sessionID: sessionID)
    try await snapshotWriter.registerLoadedSnapshotForAdvancement(snapshot)
    return snapshot
  }

  func loadAdmissionCheckedSnapshot(sessionID: String) async throws -> SessionSnapshot {
    try await loadAdmissionCheckedState(sessionID: sessionID).snapshot
  }

  func loadRuntimeAdmission(
    sessionID: String, expectedRevision: Int64? = nil
  ) async throws -> SessionRuntimeAdmission {
    guard let admission = try await store.loadSessionRuntimeAdmission(sessionID: sessionID) else {
      throw AgentError.sessionNotFound(sessionID)
    }
    try resourceValidator.validate(admission: admission)
    if let expectedRevision, admission.revision != expectedRevision {
      throw AgentError.persistenceFailure(
        "Session \(sessionID) changed before model invocation admission was checked."
      )
    }
    return admission
  }

  /// Call under the same execution claim as the first transcript or wait mutation.
  func requireClearModelInvocation(
    _ admission: SessionRuntimeAdmission, operation: String
  ) throws {
    try admission.requireClearInvocation(for: operation)
  }

  func loadAdmissionCheckedState(sessionID: String) async throws
    -> (snapshot: SessionSnapshot, admission: SessionRuntimeAdmission)
  {
    let admission = try await loadRuntimeAdmission(sessionID: sessionID)
    guard let snapshot = try await store.loadSnapshot(sessionID: sessionID) else {
      throw AgentError.persistenceFailure(
        "Session \(sessionID) disappeared between runtime admission and hydration."
      )
    }
    guard snapshot.revision == admission.revision else {
      throw AgentError.persistenceFailure(
        "Session \(sessionID) changed between runtime admission and hydration."
      )
    }
    return (snapshot, admission)
  }

  func prepareRunnableSnapshot(
    _ snapshot: SessionSnapshot,
    admittingFreshHostToolCall: ToolCall? = nil
  ) async throws -> SessionSnapshot {
    let inspection = try await inspectRecovery(snapshot: snapshot)
    guard inspection.requiresHostReconciliation == false else {
      throw AgentError.invariantViolation(
        "Session advancement is blocked until pending tool effects requiring host reconciliation are resolved."
      )
    }
    if let invalid = inspection.pendingToolEffects.first(where: { $0.disposition == .invalid }) {
      throw AgentError.invariantViolation(invalid.detail)
    }

    guard snapshot.status == .waiting else {
      return snapshot
    }

    guard let waitState = snapshot.waitState else {
      throw AgentError.sessionWaiting(snapshot.sessionID)
    }

    switch waitState.kind {
    case .time:
      guard let resumeAt = waitState.resumeAt, resumeAt <= now() else {
        throw AgentError.sessionWaiting(snapshot.sessionID)
      }
      // Clearing a due wait is already durable. Do not advance it on behalf
      // of a fresh host call that the session reducer would reject.
      if let call = admittingFreshHostToolCall {
        try ToolCallIdentityPolicy.validate([call], against: snapshot.messages)
      }
      return try await clearWait(snapshot)
    case .approval, .modelInvocation, .signal:
      throw AgentError.sessionWaiting(snapshot.sessionID)
    }
  }
}

extension SessionRecoveryReader {
  /// Hold the storage owner's claim across the first evidence check, provider
  /// preparation and advancement. The caller cannot retain the advance callback.
  package func resumeReviewed<Prepared: Sendable>(
    sessionID: String, expectedRevision: Int64,
    coordinator: @escaping @Sendable (Prepared) -> SessionCoordinator,
    confirmTarget: @escaping @Sendable () async throws -> Void,
    withPrepared: @Sendable (
      SessionSnapshot, @Sendable (Prepared) async throws -> SessionSnapshot
    ) async throws -> SessionSnapshot
  ) async throws -> SessionSnapshot {
    try await executionAuthority.withExecution(
      sessionID: sessionID, safety: .sharedClaimRequired, claimStore: executionClaimStore
    ) {
      try await requireReviewedAdmission(sessionID: sessionID, expectedRevision: expectedRevision)
      guard let snapshot = try await store.loadSnapshot(sessionID: sessionID) else {
        throw AgentError.sessionNotFound(sessionID)
      }
      guard snapshot.sessionID == sessionID, snapshot.revision == expectedRevision else {
        throw AgentError.persistenceFailure("The saved conversation no longer matches its admission.")
      }
      try resourceValidator.validate(snapshot: snapshot)
      guard snapshot.status == .running, snapshot.waitState == nil else {
        throw AgentError.invariantViolation("The conversation is no longer ready to resume.")
      }
      try Task.checkCancellation()
      return try await withPrepared(snapshot) { prepared in
        try await coordinator(prepared).advanceReviewed(snapshot, under: self, confirmTarget: confirmTarget)
      }
    }
  }

  fileprivate func requireReviewedAdmission(sessionID: String, expectedRevision: Int64) async throws {
    guard let admission = try await store.loadSessionRuntimeAdmission(sessionID: sessionID) else {
      throw AgentError.sessionNotFound(sessionID)
    }
    try resourceValidator.validate(admission: admission)
    guard admission.revision == expectedRevision else {
      throw AgentError.invariantViolation("The conversation changed. Refresh before resuming.")
    }
    try admission.requireClearInvocation(for: "Resuming the reviewed conversation")
  }
}

private extension SessionRuntimeAdmission {
  func requireClearInvocation(for operation: String) throws {
    switch modelInvocationAdmission {
    case .clear:
      break
    case .unsettled:
      throw AgentError.invariantViolation(
        "\(operation) is blocked until unsettled model invocations in this session are reconciled."
      )
    case .unverified:
      throw AgentError.invariantViolation(
        "\(operation) is blocked because the session store cannot verify unsettled model invocations."
      )
    }
  }
}
