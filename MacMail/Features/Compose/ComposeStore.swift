import Foundation
import MailCore
import MailStorage
import SwiftMail
import Observation

struct MailAttachment: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var bytes: Int
}

struct MailDraft: Codable, Identifiable, Equatable {
    var id = UUID()
    enum Kind: String, Codable { case reply, forward }
    var kind: Kind?
    var account = "Personal"
    var to = ""
    var cc = ""
    var bcc = ""
    var subject = ""
    var body = AttributedString()
    var attachments: [MailAttachment] = []
    var queuedFor: Date?
    /// Explicit From address (ACC-04). Empty means the account default.
    var from = ""
    /// RCP-01: per-message read-receipt request (Disposition-Notification-To).
    /// Optional so previously persisted drafts decode unchanged; off by default.
    var requestReadReceipt: Bool?

    var title: String { subject.isEmpty ? "Untitled message" : subject }

    var recipientError: String? {
        var count = 0
        for (label, field) in [("To", to), ("Cc", cc), ("Bcc", bcc)] {
            guard !field.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let entries = AddressParser.parseAddressList(field)
            if entries.contains(where: { if case .invalid = $0 { true } else { false } }) {
                return "Check the address in \(label)."
            }
            let recipients = entries.mailboxes
            guard recipients.allSatisfy({ $0.address.contains("@") }) else {
                return "Check the address in \(label)."
            }
            count += recipients.count
        }
        return count == 0 ? "Add a recipient to To, Cc, or Bcc." : nil
    }
}

@MainActor @Observable
final class ComposeStore {
    private(set) var messages: [MailDraft] = []
    private(set) var addressSuggestions: [AddressRecord] = []
    var error: String?
    private let directory: URL
    private var index: URL { directory.appending(path: "messages.json") }
    private var loaded = true
    private let localStore: LocalMailStore

    /// Recipient autocomplete (CMP-05): the most-messaged addresses matching
    /// the fragment the user just typed, from the `addresses` table.
    func updateSuggestions(for fragment: String, accountID: String?) {
        let trimmed = fragment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            addressSuggestions = []
            return
        }
        let fragment = trimmed
        let accountID = accountID
        Task {
            guard let db = localStore.database else { return }
            let hits = (try? await db.searchAddresses(query: fragment, accountID: accountID, limit: 5)) ?? []
            addressSuggestions = hits
        }
    }

    func clearSuggestions() {
        addressSuggestions = []
    }

    init(directory: URL = URL.applicationSupportDirectory.appending(path: "MacMail/Composer"), localStore: LocalMailStore = .shared) {
        self.directory = directory
        self.localStore = localStore
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: index.path) {
                messages = try JSONDecoder().decode([MailDraft].self, from: Data(contentsOf: index))
            }
        } catch {
            loaded = false
            self.error = "Couldn’t open the draft library. " + error.localizedDescription
        }
        let initialMessages = messages
        Task { await syncDraftsToDatabase(initialMessages) }
    }

    func save(_ message: MailDraft) throws {
        var next = messages
        if let i = next.firstIndex(where: { $0.id == message.id }) { next[i] = message }
        else { next.insert(message, at: 0) }
        try commit(next)
        Task { await persistDraftToDatabase(message) }
    }

    func discard(_ id: UUID) throws {
        try commit(messages.filter { $0.id != id })
        let folder = directory.appending(path: id.uuidString)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        Task { try? await localStore.database?.deleteDraft(id: id.uuidString) }
    }

    private func syncDraftsToDatabase(_ drafts: [MailDraft]) async {
        for draft in drafts {
            await persistDraftToDatabase(draft)
        }
    }

    private func persistDraftToDatabase(_ draft: MailDraft) async {
        guard let db = localStore.database else { return }
        guard (try? await db.fetchAccount(id: draft.account)) != nil else { return }
        let record = DraftRecord(
            id: draft.id.uuidString,
            accountID: draft.account,
            kind: draft.kind?.rawValue,
            to: MIMEParser.parseParticipantList(draft.to),
            cc: MIMEParser.parseParticipantList(draft.cc),
            bcc: MIMEParser.parseParticipantList(draft.bcc),
            subject: draft.subject,
            plainBody: String(draft.body.characters),
            origin: "user",
            queuedFor: draft.queuedFor
        )
        try? await db.saveDraft(record)
    }

    private func commit(_ next: [MailDraft]) throws {
        guard loaded else { throw CocoaError(.fileReadCorruptFile) }
        try JSONEncoder().encode(next).write(to: index, options: .atomic)
        messages = next
    }

    func file(_ attachment: MailAttachment, in id: UUID) -> URL {
        directory.appending(path: id.uuidString).appending(path: attachment.id.uuidString).appending(path: attachment.name)
    }

    func attach(_ url: URL, to id: UUID) throws -> MailAttachment {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
        let attachment = MailAttachment(name: url.lastPathComponent, bytes: values.fileSize ?? 0)
        let destination = file(attachment, in: id)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: url, to: destination)
        return attachment
    }

    func newMessage(for conversation: Conversation? = nil, forward: Bool = false, replyText: String = "", account: String? = nil, subject: String? = nil, to: String? = nil, body: String? = nil) -> UUID? {
        var draft = MailDraft()
        if let account { draft.account = account }
        if let subject { draft.subject = subject }
        if let to { draft.to = to }
        if let body { draft.body = AttributedString(body) }
        if let conversation {
            draft.account = account ?? conversation.account
            draft.kind = forward ? .forward : .reply
            let prefix = forward ? "Fwd:" : "Re:"
            draft.subject = conversation.subject.lowercased().hasPrefix(prefix.lowercased())
                ? conversation.subject : prefix + " " + conversation.subject
            // The built-in mailbox uses fictional sender addresses.
            let sender = conversation.sender.lowercased().replacingOccurrences(of: " ", with: ".") + "@example.com"
            if forward {
                let header = [
                    "Forwarded message",
                    "From: \(conversation.sender) <\(sender)>",
                    conversation.time.isEmpty ? nil : "Sent: \(conversation.time)",
                    "Subject: \(conversation.subject)"
                ].compactMap { $0 }.joined(separator: "\n")
                draft.body = AttributedString("\n\n" + header + "\n\n" + conversation.body)
            } else {
                draft.to = sender
                draft.body = AttributedString(replyText + "\n\n" + conversation.sender + " wrote:\n" + conversation.body)
            }
        }
        do { try save(draft); return draft.id }
        catch { self.error = error.localizedDescription; return nil }
    }
}
