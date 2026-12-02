import MailStorage
import SwiftUI

/// Full outbox state list with cancel/retry (CMP-10, SCH-02).
struct OutboxView: View {
    @Environment(OutboxDispatcher.self) private var dispatcher

    var body: some View {
        let jobs = dispatcher.jobs
        List {
            if jobs.isEmpty {
                ContentUnavailableView(
                    "Outbox is empty",
                    systemImage: "tray",
                    description: Text("Queued and scheduled messages appear here until they are sent.")
                )
            } else {
                ForEach(jobs) { job in
                    OutboxJobRow(job: job)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let issue = dispatcher.linkedOutboxIssue {
                Text(issue).font(.caption).foregroundStyle(.red).padding(8)
            }
        }
        .task { await dispatcher.runPass() }
    }
}

private struct OutboxJobRow: View {
    let job: OutboxJobRecord
    @Environment(OutboxDispatcher.self) private var dispatcher

    private var statusLabel: String {
        switch job.status {
        case .undoWindow: return "Undo window — sends \(job.undoUntil?.formatted(date: .omitted, time: .shortened) ?? "soon")"
        case .scheduled: return "Scheduled — \(job.scheduledAt?.formatted(date: .abbreviated, time: .shortened) ?? "")"
        case .queued: return "Queued"
        case .sending: return "Sending…"
        case .sent: return "Sent"
        case .failed: return "Failed\(job.lastError.map { " — \($0)" } ?? "")"
        case .unknown: return "Unknown"
        }
    }

    var body: some View {
        HStack {
            Image(systemName: icon)
                .foregroundStyle(job.status == .failed ? .red : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(summary).lineLimit(1)
                Text(statusLabel).font(.caption).foregroundStyle(job.status == .failed ? .red : .secondary)
            }
            Spacer()
            if job.status == .undoWindow || job.status == .queued {
                Button("Cancel") { Task { await dispatcher.cancel(jobID: job.id) } }
            }
            if job.status == .failed {
                Button("Retry") { Task { await dispatcher.retry(jobID: job.id) } }
            }
        }
        .padding(.vertical, 2)
    }

    private var icon: String {
        switch job.status {
        case .failed: return "exclamationmark.triangle"
        case .sent: return "checkmark.circle"
        case .sending: return "paperplane"
        default: return "tray.and.arrow.up"
        }
    }

    private var summary: String {
        // The payload snapshot keeps the draft's subject for display.
        guard let data = job.payloadSnapshotJSON.data(using: .utf8),
              let draft = try? JSONDecoder().decode(OutboxDraftSummary.self, from: data) else {
            return "Queued message"
        }
        return draft.subject?.isEmpty == false ? draft.subject! : "Untitled message"
    }
}

private struct OutboxDraftSummary: Decodable {
    var subject: String?
}
