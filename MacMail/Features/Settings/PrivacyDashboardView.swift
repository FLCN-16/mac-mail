import MailCore
import SwiftUI

/// Privacy dashboard (SEC-09): one exhaustive, readable list of every
/// category of outbound network request MacMail can make, what each one
/// sends, and whether mailbox content leaves the device. Rendered from
/// `OutboundPathCatalog` so the surface cannot drift from the catalog.
struct PrivacyDashboardView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Section {
                Label {
                    Text("Outbound data paths")
                        .font(.headline)
                } icon: {
                    Image(systemName: "arrow.up.doc.fill")
                }
                .accessibilityElement()
                .accessibilityLabel(Text("Outbound data paths"))
                Text(OutboundPathCatalog.onDeviceOnlySummary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
            .padding(.horizontal)
            .padding(.top)

            Divider().padding(.vertical, 10)

            ForEach(OutboundPathCatalog.all) { path in
                OutboundPathRow(path: path)
                Divider().padding(.leading)
            }

            Spacer(minLength: 0)
        }
        .navigationTitle(Text("Privacy Dashboard"))
    }
}

private struct OutboundPathRow: View {
    let path: OutboundPath

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: path.carriesMailboxContent ? "envelope.badge.shield.half.filled" : "checkmark.shield")
                .foregroundStyle(path.carriesMailboxContent ? .orange : .green)
                .font(.body)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(path.title)
                        .font(.body.weight(.medium))
                    if path.carriesMailboxContent {
                        Text("Mail content")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(0.15), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                }
                Text(path.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("\(path.title). \(path.detail)"))
    }
}
