import Foundation
import RunoChatUI
import ChatGPTAccount
import LinoProvider

extension AgentUIProviderActions {
    public static func freeAI(_ provider: LinoProviderConnector) -> Self {
        Self(prepare: { _ in try await provider.grantConsent() }, cancelPreparation: {},
            disconnect: { try await provider.revokeConsent() }, prepareTitle: "무료 AI 사용",
            disclosureRecipient: provider.configuration.recipient)
    }

    public static func chatGPT(account: ChatGPTAccountSession) -> Self {
        Self(prepare: { openURL in
            let authorization = try await account.beginSignIn()
            let signedIn: ChatGPTAccount
            do {
                try Task.checkCancellation()
                guard await openURL(authorization.authorizationURL) else { throw CocoaError(.userCancelled) }
                signedIn = try await account.completeSignIn(authorization)
            } catch {
                let operationError = error
                do { try await account.cancelSignIn() }
                catch { throw AgentUIConnectionFailure(operation: operationError.localizedDescription, cleanup: error.localizedDescription) }
                throw operationError
            }
            try Task.checkCancellation()
            guard case .ready(let current) = try await account.status(),
                  current.accountID == signedIn.accountID else { throw ChatGPTFailure(.signInRequired) }
        }, cancelPreparation: { try await account.cancelSignIn() },
             disconnect: { try await account.signOut() })
    }
}

private struct AgentUIConnectionFailure: Error, LocalizedError {
    let operation: String
    let cleanup: String
    var errorDescription: String? { "\(operation)\n연결 정리를 확인하지 못했습니다: \(cleanup)" }
}
