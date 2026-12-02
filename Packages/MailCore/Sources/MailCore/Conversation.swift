import Foundation

public struct Conversation: Identifiable, Sendable {
    public let id: String
    public let sender: String
    public let subject: String
    public let body: String
    public let isUnread: Bool
    public var account = "Work"
    public var category = "Primary"
    public var time = ""
    public var summary = ""
    public var needsReply = false
    public var attachment: String?

    public init(id: String, sender: String, subject: String, body: String, isUnread: Bool,
                account: String = "Work", category: String = "Primary", time: String = "",
                summary: String = "", needsReply: Bool = false, attachment: String? = nil) {
        self.id = id
        self.sender = sender
        self.subject = subject
        self.body = body
        self.isUnread = isUnread
        self.account = account
        self.category = category
        self.time = time
        self.summary = summary
        self.needsReply = needsReply
        self.attachment = attachment
    }
}

public enum SampleMailbox {
    public static let conversations = [
        Conversation(id: "proofs", sender: "Mira Patel", subject: "Q4 print run — revised proofs",
                     body: "Attached the corrected proofs. Here’s page four with the warmer stock and the cyan adjusted.\n\nCan you confirm by Thursday so we can hold the press slot?",
                     isUnread: false, time: "9:41", summary: "Mira sent updated cover proofs and needs your approval by Thursday to hold the press slot.", needsReply: true, attachment: "cover-proof.pdf"),
        Conversation(id: "studio", sender: "Ana Torres", subject: "Friday at the studio",
                     body: "I booked the studio for Friday afternoon. Bring the samples if they’re ready and we can look at them in daylight.", isUnread: true, account: "Studio", time: "9:26", needsReply: true),
        Conversation(id: "weekend", sender: "Theo Park", subject: "Saturday at the gallery",
                     body: "The gallery opens at ten on Saturday. Shall we meet outside for coffee first?", isUnread: true, account: "Personal", time: "9:12", needsReply: true),
        Conversation(id: "notes", sender: "Leah Wong", subject: "Notes from the review",
                     body: "Thanks for walking us through the sketches. The smaller format felt right for the first edition.", isUnread: false, category: "Updates", time: "Yesterday"),
        Conversation(id: "bookshop", sender: "River Books", subject: "The November reading list",
                     body: "Our November selection is on the shelves. Stop by this weekend to see what the team has been reading.", isUnread: true, account: "Personal", category: "Promos", time: "Yesterday")
    ]

    /// Builds rich sample threads (including HTML, `cid:` inline graphic, quoted history, and multi-turn replies)
    /// so both Message Thread view and Email View can be configured and previewed immediately.
    public static func thread(for conversation: Conversation, userReplies: [(text: String, time: String, sender: String)] = []) -> EmailThread {
        let senderEmail = conversation.sender.lowercased().replacingOccurrences(of: " ", with: ".") + "@example.com"
        let senderParticipant = EmailParticipant(name: conversation.sender, address: senderEmail)
        let meParticipant = EmailParticipant(name: "You", address: "\(conversation.account.lowercased())@example.com")

        var messages: [EmailMessage] = []

        switch conversation.id {
        case "proofs":
            messages.append(
                EmailMessage(
                    id: "proofs-0",
                    sender: EmailParticipant(name: "Print Desk", address: "press@example.com"),
                    to: [senderParticipant, meParticipant],
                    subject: conversation.subject,
                    formattedTime: "Yesterday, 17:10",
                    textBody: "Press slot #42 is tentatively held through Thursday 5 PM pending final cover proof sign-off.",
                    rawHeaders: [
                        HeaderField(name: "From", value: "Print Desk <press@example.com>"),
                        HeaderField(name: "Subject", value: conversation.subject),
                        HeaderField(name: "Authentication-Results", value: "mx.example.com; spf=pass; dkim=pass; dmarc=pass")
                    ],
                    authStatus: MessageAuthStatus(spf: "pass", dkim: "pass", dmarc: "pass")
                )
            )
            messages.append(
                EmailMessage(
                    id: "proofs-1",
                    sender: senderParticipant,
                    to: [meParticipant],
                    subject: conversation.subject,
                    formattedTime: conversation.time,
                    isUnread: conversation.isUnread,
                    textBody: conversation.body + "\n\nOn Yesterday at 5:10 PM, Print Desk <press@example.com> wrote:\n> Press slot #42 is tentatively held through Thursday 5 PM.",
                    attachments: conversation.attachment.map {
                        [EmailAttachment(filename: $0, mimeType: "application/pdf", byteSize: 428_120)]
                    } ?? [],
                    rawHeaders: [
                        HeaderField(name: "From", value: senderParticipant.formatted),
                        HeaderField(name: "To", value: meParticipant.formatted),
                        HeaderField(name: "Subject", value: conversation.subject),
                        HeaderField(name: "Authentication-Results", value: "mx.example.com; spf=pass; dkim=pass; dmarc=pass")
                    ],
                    authStatus: MessageAuthStatus(spf: "pass", dkim: "pass", dmarc: "pass")
                )
            )

        case "bookshop":
            let html = """
            <table width="100%" cellpadding="0" cellspacing="0" style="border-radius:12px; overflow:hidden; border:1px solid rgba(128,128,128,0.2);">
              <tr>
                <td style="padding:20px; background:linear-gradient(135deg,#1d3557,#457b9d); color:#ffffff;">
                  <div style="font-size:11px; letter-spacing:1.2px; text-transform:uppercase; opacity:0.85;">River Books · Monthly Dispatch</div>
                  <h2 style="margin:6px 0 0 0; font-size:20px;">The November Reading List</h2>
                </td>
              </tr>
              <tr>
                <td style="padding:18px;">
                  <p>Our November selection is on the shelves. Stop by this weekend to see what the team has been reading:</p>
                  <ul>
                    <li><strong>The Paper Architect</strong> — Essay collection on print craft</li>
                    <li><strong>Harbor Fog</strong> — Small-press coastal photography</li>
                    <li><strong>Notes on Quiet Tools</strong> — Designing calm software</li>
                  </ul>
                  <p><a href="https://example.com/november-list?utm_source=newsletter&utm_campaign=nov">Browse the full shelf &rarr;</a></p>
                  <img src="https://example.com/pixel.gif" width="1" height="1" alt="" />
                </td>
              </tr>
            </table>
            """
            messages.append(
                EmailMessage(
                    id: "bookshop-1",
                    sender: senderParticipant,
                    to: [meParticipant],
                    subject: conversation.subject,
                    formattedTime: conversation.time,
                    isUnread: conversation.isUnread,
                    textBody: conversation.body,
                    htmlBody: html,
                    rawHeaders: [
                        HeaderField(name: "From", value: senderParticipant.formatted),
                        HeaderField(name: "To", value: meParticipant.formatted),
                        HeaderField(name: "List-Unsubscribe", value: "<https://example.com/unsubscribe>"),
                        HeaderField(name: "Authentication-Results", value: "mx.example.com; spf=pass; dkim=pass; dmarc=pass")
                    ],
                    authStatus: MessageAuthStatus(spf: "pass", dkim: "pass", dmarc: "pass"),
                    listUnsubscribeURL: URL(string: "https://example.com/unsubscribe")
                )
            )

        default:
            messages.append(
                EmailMessage(
                    id: conversation.id + "-1",
                    sender: senderParticipant,
                    to: [meParticipant],
                    subject: conversation.subject,
                    formattedTime: conversation.time,
                    isUnread: conversation.isUnread,
                    textBody: conversation.body,
                    attachments: conversation.attachment.map {
                        [EmailAttachment(filename: $0, mimeType: "application/octet-stream", byteSize: 128_000)]
                    } ?? [],
                    rawHeaders: [
                        HeaderField(name: "From", value: senderParticipant.formatted),
                        HeaderField(name: "To", value: meParticipant.formatted),
                        HeaderField(name: "Subject", value: conversation.subject)
                    ]
                )
            )
        }

        for (idx, reply) in userReplies.enumerated() {
            messages.append(
                EmailMessage(
                    id: "\(conversation.id)-reply-\(idx)",
                    sender: EmailParticipant(name: "You", address: "\(reply.sender.lowercased())@example.com"),
                    to: [senderParticipant],
                    subject: "Re: \(conversation.subject)",
                    formattedTime: reply.time,
                    isFromMe: true,
                    textBody: reply.text
                )
            )
        }

        return EmailThread(
            id: conversation.id,
            accountName: conversation.account,
            subject: conversation.subject,
            primarySender: senderParticipant,
            messages: messages,
            summary: conversation.summary.isEmpty ? nil : conversation.summary,
            category: conversation.category,
            isNewsletterLike: conversation.category == "Promos"
        )
    }
}
