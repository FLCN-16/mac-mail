import MailStorage
import SwiftUI

/// MCP agent governance surface (MCP-*): grant console, pending approval
/// prompts, and the immutable activity log. Shown as a Settings pane.
struct AgentGovernanceView: View {
    @Environment(AgentGovernanceStore.self) private var governance
    @State private var newClientName = ""
    @State private var newScopes: Set<String> = ["search", "draft"]

    private let scopeOptions = ["search", "draft", "mutate"]

    var body: some View {
        List {
            if let error = governance.lastError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.yellow)
            }

            Section("Pending approvals") {
                if governance.pendingRequests.isEmpty {
                    Text("No agent actions are waiting for approval.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(governance.pendingRequests) { request in
                    ApprovalRow(request: request)
                }
            }

            Section {
                ForEach(governance.grants) { grant in
                    GrantRow(grant: grant)
                }
                HStack {
                    TextField("Agent client name", text: $newClientName)
                        .textFieldStyle(.roundedBorder)
                    Menu {
                        ForEach(scopeOptions, id: \.self) { scope in
                            Button {
                                if newScopes.contains(scope) {
                                    newScopes.remove(scope)
                                } else {
                                    newScopes.insert(scope)
                                }
                            } label: {
                                Label(scope, systemImage: newScopes.contains(scope) ? "checkmark" : "circle")
                            }
                        }
                    } label: {
                        Label(newScopes.sorted().joined(separator: ", ") + "  (edit scopes)", systemImage: "scope")
                    }
                    Button("Grant") {
                        Task {
                            await governance.createGrant(clientName: newClientName.trimmingCharacters(in: .whitespaces), scopes: Array(newScopes))
                            newClientName = ""
                            newScopes = ["search", "draft"]
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(newClientName.trimmingCharacters(in: .whitespaces).isEmpty || newScopes.isEmpty)
                }
                Text("New grants default to search and draft. “mutate” allows reversible mailbox changes; destructive tools and grant modification are never available to agents.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Granted agents")
            }

            Section("Activity log (immutable)") {
                if governance.activity.isEmpty {
                    Text("No agent activity recorded yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(governance.activity) { event in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("\(event.actor) · \(event.action)")
                                .font(.callout.weight(.medium))
                            Spacer()
                            Text(event.outcome)
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(outcomeTint(event.outcome).opacity(0.15), in: Capsule())
                                .foregroundStyle(outcomeTint(event.outcome))
                        }
                        Text(event.createdAt.formatted(date: .abbreviated, time: .standard))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task { await governance.refresh() }
    }

    private func outcomeTint(_ outcome: String) -> Color {
        switch outcome {
        case "allowed", "approved": .green
        case "denied", "rejected": .red
        case "approval_required": .orange
        default: .secondary
        }
    }
}

private struct ApprovalRow: View {
    @Environment(AgentGovernanceStore.self) private var governance
    let request: AgentRequestRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Action", value: request.actionType)
            LabeledContent("Target", value: request.targetRef)
            LabeledContent("Expires", value: request.expiresAt.formatted(date: .abbreviated, time: .shortened))
            HStack {
                Button("Approve") {
                    Task { await governance.resolve(request, approved: true) }
                }
                .buttonStyle(.glassProminent)
                Button("Deny", role: .destructive) {
                    Task { await governance.resolve(request, approved: false) }
                }
                .buttonStyle(.glass)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent approval request: \(request.actionType) on \(request.targetRef)")
    }
}

private struct GrantRow: View {
    @Environment(AgentGovernanceStore.self) private var governance
    let grant: AgentGrantRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(grant.clientName).font(.headline)
                Spacer()
                Toggle("Enabled", isOn: Binding(
                    get: { grant.enabled },
                    set: { enabled in Task { await governance.setEnabled(enabled, for: grant) } }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(grant.revokedAt != nil)
            }
            Text("Scopes: \(grant.scopes.sorted().joined(separator: ", ")) · Accounts: \(grant.permittedAccountIDs.isEmpty ? "all" : "\(grant.permittedAccountIDs.count)")")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let revoked = grant.revokedAt {
                Text("Revoked \(revoked.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.red)
            } else {
                Button("Revoke", role: .destructive) {
                    Task { await governance.revoke(grant) }
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent grant \(grant.clientName)")
    }
}
