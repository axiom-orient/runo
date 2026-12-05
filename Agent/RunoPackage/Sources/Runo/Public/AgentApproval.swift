import RunoDomain
import RunoExecution

/// Application-owned approval policy for tools declared with
/// `ApprovalPolicy.requireApproval`.
public struct AgentApproval: Sendable {
    package let router: any ApprovalRouter

    private init(router: any ApprovalRouter) {
        self.router = router
    }

    /// Fail closed when the application has no approval surface.
    public static var denyAll: AgentApproval {
        AgentApproval(router: DenyAllApprovalRouter())
    }

    /// Persist the approval request and return a waiting run. The host submits
    /// the decision later with `resolveApproval`.
    public static var deferToHost: AgentApproval {
        AgentApproval(router: HostApprovalRouter())
    }

    /// Approve every requested tool. Use only for a fully trusted tool set.
    public static var allowAll: AgentApproval {
        AgentApproval(router: AllowAllApprovalRouter())
    }

    /// Resolve approval in application code without coupling Runo to UI state.
    public static func handler(
        _ handler: @escaping @Sendable (ApprovalRequest) async -> ApprovalDecision
    ) -> AgentApproval {
        AgentApproval(router: ClosureApprovalRouter(closure: handler))
    }

    /// Supply an advanced approval router implementation.
    public static func custom(_ router: any ApprovalRouter) -> AgentApproval {
        AgentApproval(router: router)
    }
}
