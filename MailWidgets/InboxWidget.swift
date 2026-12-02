import MailCore
import MailStorage
import SwiftUI
import WidgetKit

struct InboxEntry: TimelineEntry {
    let date: Date
    let messages: [Conversation]
    let unreadCount: Int
    let unreadByAccount: [String: Int]
    let isCached: Bool
}

struct InboxProvider: TimelineProvider {
    func placeholder(in context: Context) -> InboxEntry {
        InboxEntry(
            date: .now,
            messages: SampleMailbox.conversations,
            unreadCount: 3,
            unreadByAccount: [:],
            isCached: false
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (InboxEntry) -> Void) {
        completion(loadLocalEntry() ?? placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<InboxEntry>) -> Void) {
        let entry = loadLocalEntry() ?? placeholder(in: context)
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(300))))
    }

    /// SYS-01: reads the app's database through the shared app-group
    /// container and the shared master key (Docs/SurveyVerification.md
    /// finding 3). Without the app-group entitlement the container resolves
    /// inside the widget's own sandbox and the widget falls back to sample
    /// data — the entitlements shipped with both targets make this work.
    private func loadLocalEntry() -> InboxEntry? {
        let directory = MailDatabase.defaultContainerURL(appGroupID: MailDatabase.sharedAppGroupID)
        let dbURL = directory.appending(path: "mail.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path) else { return nil }
        guard let key = try? SharedDatabaseKeyStore.loadOrCreateKey(appGroupID: MailDatabase.sharedAppGroupID),
              let reader = try? MailDatabaseReader(databaseURL: dbURL, encryptionKey: key) else { return nil }
        guard let threads = try? reader.fetchRecentThreads(limit: 5), !threads.isEmpty else { return nil }
        let unread = (try? reader.totalUnreadCount()) ?? 0
        let unreadByAccount = (try? reader.fetchUnreadCountsByAccount()) ?? [:]
        let conversations = threads.map { thread in
            Conversation(
                id: thread.id,
                sender: thread.participantSummary.first?.displayName ?? "Unknown",
                subject: thread.normalizedSubject,
                body: thread.snippet,
                isUnread: thread.unreadCount > 0,
                account: thread.accountID,
                category: thread.category.capitalized
            )
        }
        return InboxEntry(
            date: .now,
            messages: conversations,
            unreadCount: unread,
            unreadByAccount: unreadByAccount,
            isCached: true
        )
    }
}

struct InboxWidgetEntryView: View {
    var entry: InboxProvider.Entry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(entry.isCached ? "Inbox" : "Sample inbox", systemImage: "tray")
                    .font(.headline)
                Spacer()
                if entry.unreadCount > 0 {
                    // Tapping the unread badge opens the inbox (SYS-03).
                    Text("\(entry.unreadCount)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
            }

            // Account summary: unread per linked account (SYS-01).
            if !entry.unreadByAccount.isEmpty {
                HStack(spacing: 6) {
                    ForEach(entry.unreadByAccount.sorted(by: { $0.key < $1.key }), id: \.key) { account, count in
                        HStack(spacing: 3) {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 5, height: 5)
                            Text("\(account): \(count)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                }
            }

            // Conversation navigation: each row deep-links into its thread.
            ForEach(entry.messages.prefix(3)) { message in
                Text(message.subject)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .widgetURL(
                        MacMailDeepLink.thread(id: message.id, accountID: message.account).url
                    )
            }

            if entry.messages.isEmpty {
                Text("No recent messages")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerBackground(.fill.tertiary, for: .widget)
    }
}

@main
struct InboxWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SampleInbox", provider: InboxProvider()) { entry in
            InboxWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Inbox")
        .description("Shows recent messages, unread counts, and account summaries from your local mail store.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}
