import Foundation
import ChatGPTAccount
import LinoProvider

/// Preparation is performed by the same provider/account owner registered with the registry.
@MainActor
public struct AgentUIProviderActions: Sendable {
    public let prepareTitle: String?
    public let disclosureRecipient: String?
    public let prepare: @MainActor @Sendable (@escaping @MainActor @Sendable (URL) async -> Bool) async throws -> Void
    public let cancelPreparation: @MainActor @Sendable () async throws -> Void
    public let disconnect: (@MainActor @Sendable () async throws -> Void)?

    public init(
        prepare: @escaping @MainActor @Sendable (@escaping @MainActor @Sendable (URL) async -> Bool) async throws -> Void,
        cancelPreparation: @escaping @MainActor @Sendable () async throws -> Void,
        disconnect: (@MainActor @Sendable () async throws -> Void)? = nil,
        prepareTitle: String? = nil, disclosureRecipient: String? = nil
    ) {
        self.prepareTitle = prepareTitle; self.disclosureRecipient = disclosureRecipient
        self.prepare = prepare
        self.cancelPreparation = cancelPreparation
        self.disconnect = disconnect
    }

    public static func freeAI(_ provider: LinoProviderConnector) -> Self {
        Self(prepare: { _ in try await provider.grantConsent() }, cancelPreparation: {},
            disconnect: { try await provider.revokeConsent() }, prepareTitle: "무료 AI 사용",
            disclosureRecipient: provider.configuration.recipient)
    }

    public static func chatGPT(account: ChatGPTAccountSession) -> Self {
        Self(prepare: { openURL in
            let authorization = try await account.beginSignIn()
            do {
                try Task.checkCancellation()
                guard await openURL(authorization.authorizationURL) else { throw CocoaError(.userCancelled) }
                _ = try await account.completeSignIn(authorization)
            } catch {
                let operationError = error
                do { try await account.cancelSignIn() }
                catch { throw AgentUIConnectionFailure(operation: operationError.localizedDescription, cleanup: error.localizedDescription) }
                throw operationError
            }
        }, cancelPreparation: { try await account.cancelSignIn() },
             disconnect: { try await account.signOut() })
    }
}

private struct AgentUIConnectionFailure: Error, LocalizedError {
    let operation: String
    let cleanup: String
    var errorDescription: String? { "\(operation)\n연결 정리를 확인하지 못했습니다: \(cleanup)" }
}
