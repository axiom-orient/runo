import Foundation
import RunoDomain

struct AgentLoopRequestBuilder: Sendable {
    let outputFormat: ModelOutputFormat
    let systemPromptOverride: AgentMessage?
    let userPromptOverride: AgentMessage?

    init(outputFormat: ModelOutputFormat = .text, systemPromptOverride: AgentMessage? = nil, userPromptOverride: AgentMessage? = nil) {
        self.outputFormat = outputFormat
        self.systemPromptOverride = systemPromptOverride
        self.userPromptOverride = userPromptOverride
    }

    func effectiveRequestMetadata(snapshot: SessionSnapshot) -> [String: JSONValue] {
        var metadata = snapshot.metadata
        if let user = latestUserMessage(in: snapshot.messages) {
            metadata.merge(user.metadata) { _, new in new }
        }
        metadata.removeValue(forKey: PromptAugmentationRequest.localContextKey)
        metadata.removeValue(forKey: ConversationScope.key)
        metadata.removeValue(forKey: TurnOrigin.forkKey)
        metadata.removeValue(forKey: TurnOrigin.forkIntentsKey)
        metadata.removeValue(forKey: TurnOrigin.inheritedCountKey)
        TurnOrigin.removeToolProvenance(from: &metadata)
        return metadata
    }

    func makeRequest(
        snapshot: SessionSnapshot,
        messages: [AgentMessage]? = nil,
        tools: [ToolDefinition]
    ) -> ModelRequest {
        ModelRequest(
            sessionID: snapshot.sessionID,
            modelID: snapshot.modelID,
            messages: applyingTurnPrompt(to: messages ?? snapshot.messages),
            tools: tools.map(\.modelTool),
            metadata: effectiveRequestMetadata(snapshot: snapshot),
            outputFormat: outputFormat
        )
    }

    private func applyingTurnPrompt(to messages: [AgentMessage]) -> [AgentMessage] {
        let rendered = messages.map { message in
            if let userPromptOverride, message.id == userPromptOverride.id { return userPromptOverride.providerMessage }
            return message.providerMessage
        }
        guard let systemPromptOverride else { return rendered }
        return [systemPromptOverride] + rendered.drop(while: { $0.role == .system })
    }

    func makeProjection(
        snapshot: SessionSnapshot,
        messages: [AgentMessage],
        tools: [ToolDefinition],
        checkpointApplied: Bool
    ) throws -> ContextProjection {
        let request = makeRequest(snapshot: snapshot, messages: messages, tools: tools)
        let footprint = try request.inputFootprint()
        return try ContextProjection(
            snapshot: snapshot,
            request: request,
            footprint: footprint,
            checkpointApplied: checkpointApplied
        )
    }

    func requiresHardCompaction(
        snapshot: SessionSnapshot,
        messages: [AgentMessage],
        tools: [ToolDefinition]
    ) throws -> Bool {
        let request = makeRequest(snapshot: snapshot, messages: messages, tools: tools)
        do {
            _ = try request.inputFootprint()
            return false
        } catch let failure as ModelGenerationFailure {
            let transcriptPressure =
                request.messages.count > request.limits.maxMessages
                || failure.code == .limitExceeded
            guard transcriptPressure, messages.count > 1 else {
                throw failure
            }

            // The top-level message-count guard fires before per-message
            // validation. Validate every source message independently so a
            // malformed historical message cannot be hidden inside a summary.
            for message in messages {
                let sourceRequest = ModelRequest(
                    sessionID: request.sessionID,
                    modelID: request.modelID,
                    messages: [message],
                    tools: [],
                    metadata: [:],
                    requiredCapabilities: request.requiredCapabilities,
                    outputFormat: request.outputFormat,
                    maxOutputBytes: request.maxOutputBytes,
                    deadline: request.deadline,
                    limits: request.limits
                )
                do {
                    _ = try sourceRequest.inputFootprint()
                } catch let sourceFailure as ModelGenerationFailure
                    where sourceFailure.code == .invalidRequest
                {
                    throw sourceFailure
                } catch {
                    // Historical size pressure is exactly what compaction may
                    // resolve; structural failures are not.
                }
            }

            // Do not persist a lossy transcript compaction for a limit failure
            // caused solely by tools, metadata, or the newest message. Removing
            // history must make the same request contract valid before compaction
            // is allowed to create a durable checkpoint.
            let minimalRequest = makeRequest(
                snapshot: snapshot,
                messages: [messages[messages.index(before: messages.endIndex)]],
                tools: tools
            )
            do {
                _ = try minimalRequest.inputFootprint()
                return true
            } catch {
                throw failure
            }
        }
    }

    private func latestUserMessage(in messages: [AgentMessage]) -> AgentMessage? {
        for message in messages.reversed() where message.role == .user {
            return message
        }
        return nil
    }
}

extension AgentMessage {
    /// Keep the projection identical for live requests and durable request hydration.
    var providerMessage: AgentMessage {
        let hasInitialReadReference = metadata[TurnOrigin.initialReadKey] != nil
        let hasPrivateUserContext = role == .user
            && (metadata[PromptAugmentationRequest.localContextKey] != nil || metadata[ConversationScope.key] != nil)
        guard hasInitialReadReference || hasPrivateUserContext else { return self }
        var fields = metadata
        fields.removeValue(forKey: PromptAugmentationRequest.localContextKey)
        fields.removeValue(forKey: ConversationScope.key)
        TurnOrigin.removeToolProvenance(from: &fields)
        return AgentMessage(id: id, role: role, contentParts: contentParts, createdAt: createdAt,
                            toolCallID: toolCallID, toolName: toolName, toolCalls: toolCalls, metadata: fields,
                            usage: usage, responseID: responseID, reasoningSummary: reasoningSummary, stopReason: stopReason)
    }
}
