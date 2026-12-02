import MailStorage
import Observation

/// App-layer MCP agent governance (MCP-*, Docs/Low-Level-Architecture.md §7.2):
/// grant console state, the approval-request round-trip, and the immutable
/// activity log.
///
/// Every decision is delegated to the pure `AgentGovernancePolicy`; this
/// store persists the outcomes. No agent action executes without an active
/// grant — the default scopes for a new grant are search + draft only.
@MainActor
@Observable
final class AgentGovernanceStore {
    private(set) var grants: [AgentGrantRecord] = []
    private(set) var pendingRequests: [AgentRequestRecord] = []
    private(set) var activity: [AgentActivityRecord] = []
    private(set) var lastError: String?

    private let linked: LinkedAccounts

    init(linked: LinkedAccounts) {
        self.linked = linked
    }

    func refresh() async {
        guard let database = linked.localStore.database else { return }
        do {
            grants = try await database.fetchAgentGrants()
            pendingRequests = try await database.fetchPendingAgentRequests()
            activity = try await database.fetchAgentActivity(limit: 200)
            lastError = nil
        } catch {
            lastError = "Could not load agent governance state: \(error.localizedDescription)"
        }
    }

    // MARK: - Grant console

    /// Creates a grant with the spec's default scopes: search + draft only.
    func createGrant(clientName: String, scopes: [String] = ["search", "draft"], accountIDs: [String] = []) async {
        guard let database = linked.localStore.database else { return }
        let grant = AgentGrantRecord(clientName: clientName, permittedAccountIDs: accountIDs, scopes: scopes)
        do {
            try await database.upsertAgentGrant(grant)
            try await database.logAgentActivity(
                AgentActivityRecord(
                    actor: "user",
                    action: "create_grant",
                    accountID: nil,
                    targetRefs: [grant.id],
                    outcome: "allowed",
                    redactedMetadataJSON: "{\"client\":\"\(grant.clientName)\",\"scopes\":\(scopesJSON(scopes))}"
                )
            )
            await refresh()
        } catch {
            lastError = "Could not create grant: \(error.localizedDescription)"
        }
    }

    func setEnabled(_ enabled: Bool, for grant: AgentGrantRecord) async {
        guard let database = linked.localStore.database else { return }
        var updated = grant
        updated.enabled = enabled
        do {
            try await database.upsertAgentGrant(updated)
            try await database.logAgentActivity(
                AgentActivityRecord(
                    actor: "user",
                    action: enabled ? "enable_grant" : "disable_grant",
                    targetRefs: [grant.id],
                    outcome: "allowed"
                )
            )
            await refresh()
        } catch {
            lastError = "Could not update grant: \(error.localizedDescription)"
        }
    }

    func revoke(_ grant: AgentGrantRecord) async {
        guard let database = linked.localStore.database else { return }
        var revoked = grant
        revoked.enabled = false
        revoked.revokedAt = .now
        do {
            try await database.upsertAgentGrant(revoked)
            try await database.logAgentActivity(
                AgentActivityRecord(
                    actor: "user",
                    action: "revoke_grant",
                    targetRefs: [grant.id],
                    outcome: "allowed"
                )
            )
            await refresh()
        } catch {
            lastError = "Could not revoke grant: \(error.localizedDescription)"
        }
    }

    // MARK: - Action gate

    /// The policy decision for a proposed agent action, with the required
    /// bookkeeping applied: approvals enqueue a request row (payload-bound by
    /// hash), denials and executions land in the activity log.
    func decide(
        tool: String,
        accountID: String,
        targetRef: String,
        payloadJSON: String,
        bulkCount: Int = 1
    ) async -> AgentGovernancePolicy.Decision {
        guard let database = linked.localStore.database else { return .denied }
        do {
            let grants = try await database.fetchAgentGrants()
            let decision = AgentGovernancePolicy.decide(
                grants: grants,
                tool: tool,
                accountID: accountID,
                bulkCount: bulkCount
            )
            switch decision {
            case .allowed:
                try await database.logAgentActivity(
                    AgentActivityRecord(
                        actor: "agent",
                        action: tool,
                        accountID: accountID,
                        targetRefs: [targetRef],
                        outcome: "allowed"
                    )
                )
            case .approvalRequired:
                guard let grant = AgentGovernancePolicy.activeGrant(grants: grants, tool: tool, accountID: accountID) else {
                    return .denied
                }
                try await database.upsertAgentRequest(
                    AgentRequestRecord(
                        grantID: grant.id,
                        actionType: tool,
                        accountID: accountID,
                        targetRef: targetRef,
                        payloadJSON: payloadJSON,
                        payloadHash: AgentGovernancePolicy.payloadHash(of: payloadJSON),
                        status: "pending",
                        expiresAt: .now.addingTimeInterval(60 * 60 * 24)
                    )
                )
                try await database.logAgentActivity(
                    AgentActivityRecord(
                        actor: "agent",
                        action: tool,
                        accountID: accountID,
                        targetRefs: [targetRef],
                        outcome: "approval_required"
                    )
                )
            case .denied:
                try await database.logAgentActivity(
                    AgentActivityRecord(
                        actor: "agent",
                        action: tool,
                        accountID: accountID,
                        targetRefs: [targetRef],
                        outcome: "denied",
                        redactedMetadataJSON: "{\"reason\":\"no_active_grant\"}"
                    )
                )
            }
            await refresh()
            return decision
        } catch {
            lastError = "Governance check failed: \(error.localizedDescription)"
            return .denied
        }
    }

    /// Resolves a pending approval request. The executor must verify the
    /// payload hash before running anything.
    func resolve(_ request: AgentRequestRecord, approved: Bool) async {
        guard let database = linked.localStore.database else { return }
        var updated = request
        updated.status = approved ? "approved" : "denied"
        updated.resolvedAt = .now
        do {
            try await database.upsertAgentRequest(updated)
            try await database.logAgentActivity(
                AgentActivityRecord(
                    actor: "user",
                    action: request.actionType,
                    accountID: request.accountID,
                    targetRefs: [request.targetRef],
                    outcome: approved ? "approved" : "rejected"
                )
            )
            await refresh()
        } catch {
            lastError = "Could not resolve approval: \(error.localizedDescription)"
        }
    }

    private func scopesJSON(_ scopes: [String]) -> String {
        let quoted = scopes.map { "\"\($0)\"" }.joined(separator: ",")
        return "[\(quoted)]"
    }
}
