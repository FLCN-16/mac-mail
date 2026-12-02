import MailCore
import MailStorage
import SwiftUI
import WidgetKit

struct InboxEntry: TimelineEntry {
    let date: Date
    let messages: [Conversation]
    let unreadCount: Int
    let isCached: Bool
}

struct InboxProvider: TimelineProvider {
    func placeholder(in context: Context) -> InboxEntry {
        InboxEntry(date: .now, messages: SampleMailbox.conversations, unreadCount: 3, isCached: false)
    }

    func getSnapshot(in context: Context, completion: @escaping (InboxEntry) -> Void) {
        completion(loadLocalEntry() ?? placeholder(in: context))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<InboxEntry>) -> Void) {
        let entry = loadLocalEntry() ?? placeholder(in: context)
        completion(Timeline(entries: [entry], policy: .after(Date().addingTimeInterval(300))))
    }

    private func loadLocalEntry() -> InboxEntry? {
        let dbURL = MailDatabase.defaultContainerURL().appending(path: "mail.sqlite")
        guard FileManager.default.fileExists(atPath: dbURL.path),
              let reader = try? MailDatabaseReader(databaseURL: dbURL) else { return nil }
        guard let threads = try? reader.fetchRecentThreads(limit: 5), !threads.isEmpty else { return nil }
        let unread = (try? reader.totalUnreadCount()) ?? 0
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
        return InboxEntry(date: .now, messages: conversations, unreadCount: unread, isCached: true)
    }
}

@main
struct InboxWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "SampleInbox", provider: InboxProvider()) { entry in
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label(entry.isCached ? "Inbox" : "Sample inbox", systemImage: "tray").font(.headline)
                    Spacer()
                    if entry.unreadCount > 0 {
                        Text("\(entry.unreadCount)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                    }
                }
                ForEach(entry.messages.prefix(3)) { message in
                    Text(message.subject).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Inbox")
        .description("Shows recent messages and unread counts from your local mail store.")
        .supportedFamilies([.systemMedium])
    }
}
