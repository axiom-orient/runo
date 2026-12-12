import Foundation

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
}

/// Presentation only. Availability and authorization still come from the connector.
public struct AgentUIProviderPresentation: Sendable {
    public let showsModelPicker: Bool
    public let preparingReason: String?
    public let unsupportedReason: String?
    public let explanations: [String: String]

    public init(showsModelPicker: Bool = true, preparingReason: String? = nil,
                unsupportedReason: String? = nil, explanations: [String: String] = [:]) {
        self.showsModelPicker = showsModelPicker
        self.preparingReason = preparingReason
        self.unsupportedReason = unsupportedReason
        self.explanations = explanations
    }
}
