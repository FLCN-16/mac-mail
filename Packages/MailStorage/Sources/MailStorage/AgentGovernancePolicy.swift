import Crypto
import Foundation

/// MCP agent governance policy (MCP-*, per Docs/Low-Level-Architecture.md
/// §7.2 approval flow and §8 tool/policy matrix).
///
/// Pure over its inputs: callers hand in the grant list and the proposed
/// action and get a decision. No agent action ever executes without an
/// active grant covering the account and the action's scope; approval-tier
/// actions always return `.approvalRequired` (the GUI approval prompt owns
/// the `agent_requests` round-trip); prohibited tools do not exist as far
/// as any client is concerned.
public enum AgentGovernancePolicy {

    public enum Decision: Equatable, Sendable {
        /// Execute immediately, but write an `agent_activity` row.
        case allowed
        /// Enqueue an `agent_requests` row (status `pending`), return
        /// `approval_required` with `sideEffectsExecuted: false`.
        case approvalRequired
        /// Refuse: no active grant, scope not granted, or account not
        /// permitted. Log the refusal in `agent_activity`.
        case denied
    }

    // §8 policy tiers.
    public static let prohibitedTools: Set<String> = [
        "delete_message", "trash_message", "empty_trash", "modify_grants"
    ]

    /// Explicit in-app approval required even when granted.
    public static let approvalRequiredTools: Set<String> = [
        "send_draft", "create_rule", "delete_rule", "remove_label",
        "unsubscribe", "block_sender", "create_calendar_event"
    ]

    /// Scoped reversible reads — auto-allowed with the "search" scope.
    public static let searchScopeTools: Set<String> = [
        "list_accounts", "list_threads", "search_messages", "get_thread",
        "get_message", "find_attachments", "get_attachment", "find_people",
        "find_contacts", "list_calendar_events", "list_drafts", "list_rules",
        "list_promises", "get_action_status"
    ]

    /// Draft CRUD — the "draft" scope (part of every default grant).
    /// `send_draft` is draft-scoped but approval-tier: `decide` escalates it
    /// to the GUI approval prompt after the scope check passes.
    public static let draftScopeTools: Set<String> = [
        "create_draft", "update_draft", "delete_draft", "send_draft"
    ]

    /// Reversible mailbox mutations — the "mutate" scope. Approval-tier
    /// tools here (`create_rule`, `delete_rule`, `remove_label`,
    /// `unsubscribe`, `block_sender`, `create_calendar_event`) still escalate
    /// through `decide` after the scope check passes.
    public static let mutateScopeTools: Set<String> = [
        "archive", "move_threads", "set_read_state", "set_flag", "add_label",
        "snooze", "mute_thread", "clear_to_reply", "remind_if_no_reply",
        "create_folder", "mark_done", "undo_action",
        "create_rule", "delete_rule", "remove_label", "unsubscribe",
        "block_sender", "create_calendar_event"
    ]

    /// Bulk threshold: reversible mutations above this many items escalate
    /// to approval (blocks >25 split-batch evasion).
    public static let bulkApprovalThreshold = 25

    public static func requiredScope(forTool tool: String) -> String? {
        if searchScopeTools.contains(tool) { return "search" }
        if draftScopeTools.contains(tool) { return "draft" }
        if mutateScopeTools.contains(tool) { return "mutate" }
        return nil
    }

    /// The grant that governs `tool` for `accountID`, or nil when none does.
    /// A grant is active when enabled, unrevoked, covers the account
    /// (empty `permittedAccountIDs` means all accounts), and carries the
    /// tool's scope. `modify_grants` can never be granted — tool creation
    /// refuses it upstream, and this lookup refuses it here.
    public static func activeGrant(
        grants: [AgentGrantRecord],
        tool: String,
        accountID: String,
        now: Date = .now
    ) -> AgentGrantRecord? {
        guard !prohibitedTools.contains(tool) else { return nil }
        guard let scope = requiredScope(forTool: tool) else { return nil }
        return grants.first { grant in
            grant.enabled
                && grant.revokedAt == nil
                && (grant.permittedAccountIDs.isEmpty || grant.permittedAccountIDs.contains(accountID))
                && grant.scopes.contains(scope)
        }
    }

    /// The policy decision for a proposed agent action.
    public static func decide(
        grants: [AgentGrantRecord],
        tool: String,
        accountID: String,
        bulkCount: Int = 1,
        now: Date = .now
    ) -> Decision {
        guard !prohibitedTools.contains(tool) else { return .denied }
        guard activeGrant(grants: grants, tool: tool, accountID: accountID, now: now) != nil else {
            return .denied
        }
        if approvalRequiredTools.contains(tool) { return .approvalRequired }
        if bulkCount > bulkApprovalThreshold { return .approvalRequired }
        return .allowed
    }

    /// SHA-256 payload binding (§7.2): the approval prompt and the executor
    /// must verify the payload the user approved is the payload executed.
    public static func payloadHash(of payloadJSON: String) -> String {
        SHA256.hash(data: Data(payloadJSON.utf8)).compactMap { String(format: "%02x", $0) }.joined()
    }
}
