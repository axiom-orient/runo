import Foundation
import LanguageModelCore

public protocol ToolExecutor: Sendable {
    var definition: ToolDefinition { get }
    func execute(
        call: ToolCall,
        context: ToolExecutionContext
    ) async throws -> ToolResult
}

/// A dispatcher can resolve different operations behind one advertised tool.
/// Bind the approval identity and the callable together for this invocation only.
package protocol ApprovalBindingExecutor: ToolExecutor {
    func bindForApproval(_ call: ToolCall) async throws -> ClosureToolExecutor
}

public protocol ToolPack: Sendable {
    var packID: String { get }
    func executors() -> [any ToolExecutor]
}

public protocol ApprovalRouter: Sendable {
    func resolve(request: ApprovalRequest) async -> ApprovalDecision
}

/// Minimum non-transactional persistence surface used by the execution kernel.
/// It intentionally excludes broad browsing and non-atomic session creation.
public protocol SessionRuntimePersistence: Sendable {
    func prepare() async throws
    func loadSnapshot(sessionID: String) async throws -> SessionSnapshot?
    func persistArtifact(
        sessionID: String,
        artifact: ArtifactWriteRequest,
        createdAt: Date
    ) async throws -> ArtifactRecord
    /// Removes a staged artifact only when durable session metadata does not
    /// reference it. The operation must be idempotent.
    func discardUnreferencedArtifact(_ artifact: ArtifactRecord) async throws
    func loadArtifact(sessionID: String, artifactID: String) async throws -> Data
    func sandboxRootURL() async throws -> URL
    func sessionDirectoryURL(sessionID: String) async throws -> URL
}

/// The current session's durable model-receipt evidence, not its display status.
public enum ModelInvocationAdmission: Sendable, Equatable {
    /// The owning ledger confirms there is no nonterminal model invocation.
    case clear
    /// The ledger has exactly one started invocation with this persisted effect key.
    case unsettled(key: String)
    /// The store cannot prove either condition (including ambiguous or invalid receipts).
    case unverified
}

/// Cheap durable header used to reject oversized or unsupported sessions
/// before decoding their complete transcript/artifact payloads.
public struct SessionRuntimeAdmission: Sendable, Equatable {
    public let schemaVersion: String
    public let revision: Int64
    public let messageCount: Int
    public let hydrationPayloadBytes: Int
    public let artifactCount: Int
    package let modelInvocationAdmission: ModelInvocationAdmission

    /// This initializer supplies no model-receipt evidence. Resume, send and
    /// generic retry do not advance without durable evidence from the store.
    public init(
        schemaVersion: String,
        revision: Int64,
        messageCount: Int,
        hydrationPayloadBytes: Int,
        artifactCount: Int
    ) {
        self.init(
            schemaVersion: schemaVersion, revision: revision, messageCount: messageCount,
            hydrationPayloadBytes: hydrationPayloadBytes, artifactCount: artifactCount,
            modelInvocationAdmission: .unverified
        )
    }

    /// Read the owning session's effect ledger, including receipts not reflected
    /// in its snapshot. Never infer the key by projecting a fresh model request.
    public init(
        schemaVersion: String,
        revision: Int64,
        messageCount: Int,
        hydrationPayloadBytes: Int,
        artifactCount: Int,
        modelInvocationAdmission: ModelInvocationAdmission
    ) {
        self.schemaVersion = schemaVersion
        self.revision = revision
        self.messageCount = messageCount
        self.hydrationPayloadBytes = hydrationPayloadBytes
        self.artifactCount = artifactCount
        self.modelInvocationAdmission = modelInvocationAdmission
    }

    /// `hydrationPayloadBytes` is the sum of the encoded metadata, context
    /// checkpoint, wait, failure and signal records plus each encoded message
    /// and artifact record, matching the built-in durable store rows.
}

public protocol SessionRuntimeAdmissionStore: Sendable {
    func loadSessionRuntimeAdmission(
        sessionID: String
    ) async throws -> SessionRuntimeAdmission?
}

/// Optional read-optimized boundary for session list screens.
public protocol SessionSummaryStore: Sendable {
    func listSessionSummaries(limit: Int, offset: Int) async throws -> [SessionSummary]
    func latestSessionInScope(_ scope: SessionMetadataScope) async throws -> SessionScopeLookup
}

public extension SessionSummaryStore {
    func latestSessionInScope(_ scope: SessionMetadataScope) async throws -> SessionScopeLookup {
        .unconfirmed
    }
}

/// Optional read-optimized boundary for one session header without loading its transcript.
public protocol SessionSummaryLookupStore: Sendable {
    func loadSessionSummary(sessionID: String) async throws -> SessionSummary?
}

public protocol SessionStateViewStore: Sendable {
    func loadSessionStateView(sessionID: String) async throws -> SessionStateView?
}

/// Optional read-optimized boundary for bounded transcript presentation.
public protocol SessionMessagePageStore: Sendable {
    func loadSessionMessages(
        sessionID: String,
        offset: Int,
        limit: Int
    ) async throws -> SessionMessagePage
}

/// One-query, bounded reads for session lists and cross-session message search.
public protocol SessionQueryStore: Sendable {
    func querySessionList(_ query: SessionListQuery) async throws -> [SessionListItem]
    func searchSessionMessages(
        _ query: SessionMessageSearchQuery
    ) async throws -> SessionMessageSearchPage
}
