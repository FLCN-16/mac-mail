import MailStorage
import SwiftUI

/// First-time-sender screening (INB-06): review senders seen for the first
/// time and allow or block them. Allow also trusts the sender so future
/// messages load remote content without prompting.
struct ScreeningView: View {
    @Environment(LinkedAccounts.self) private var linked
    @Environment(\.dismiss) private var dismiss

    @State private var pending: [SenderRecord] = []
    @State private var loading = false
    @State private var lastError: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Screening").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(14)

            Divider()

            if loading {
                ProgressView("Loading first-time senders…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if pending.isEmpty {
                ContentUnavailableView("No senders to screen",
                                       systemImage: "checkmark.seal",
                                       description: Text("New senders will appear here for review."))
            } else {
                List(pending) { sender in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(sender.displayName?.isEmpty == false ? sender.displayName! : sender.email)
                                .lineLimit(1)
                            Text(sender.email).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if sender.isVerifiedBIMI {
                            Image(systemName: "checkmark.seal.fill").foregroundStyle(.blue)
                                .help("Verified sender (BIMI)")
                        }
                        Button("Allow") { decide(sender, allowed: true) }
                            .buttonStyle(.glassProminent).controlSize(.small)
                        Button("Block") { decide(sender, allowed: false) }
                            .buttonStyle(.glass).controlSize(.small)
                    }
                }
                .listStyle(.inset)
            }

            if let lastError {
                Divider()
                Text(lastError).font(.caption).foregroundStyle(.red).padding(8)
            }
        }
        .frame(width: 460, height: 380)
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        pending = await linked.localStore.firstTimeSenders(accountIDs: linked.accounts.map(\.id))
    }

    private func decide(_ sender: SenderRecord, allowed: Bool) {
        Task {
            do {
                try await linked.localStore.applySenderPolicy(
                    email: sender.email,
                    accountID: sender.accountID,
                    allowed: allowed
                )
                pending.removeAll { $0.id == sender.id }
                lastError = nil
            } catch {
                lastError = error.localizedDescription
            }
        }
    }
}
