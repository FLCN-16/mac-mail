import Foundation

// MARK: - EML Import (ACC-07)

/// Parses an `.eml` file into the record shapes `LocalMailStore.persistEnvelopes`
/// consumes, so an imported message round-trips through the same persistence
/// path as synced mail.
public enum MailImport {

    public struct ImportError: LocalizedError, Equatable {
        public let message: String
        public init(_ message: String) { self.message = message }
        public var errorDescription: String? { message }
    }

    /// The pieces `persistEnvelopes` needs: the app-layer envelope plus the
    /// raw source for the blob store.
    public struct ImportedMessage: Sendable {
        public var accountID: String
        public var messageID: String
        public var sender: String
        public var replyAddress: String
        public var subject: String
        public var toAddresses: String
        public var ccAddresses: String
        public var snippet: String
        public var body: String?
        public var htmlBody: String?
        public var received: Date
        public var unread: Bool
        public var flagged: Bool
        public var internetMessageID: String?
        public var inReplyTo: String?
        public var references: [String]
        public var rawHeaders: [HeaderField]
        public var attachments: [EmailAttachment]
        public var source: Data
    }

    /// Parses raw `.eml` bytes into an importable message.
    public static func parse(data: Data, accountID: String, receivedFallback: Date = .now) throws -> ImportedMessage {
        guard !data.isEmpty else {
            throw ImportError("The selected file is empty.")
        }
        let parsed = MIMEParser.parse(rawData: data)
        guard let from = parsed.from, !from.address.isEmpty else {
            throw ImportError("The message has no readable sender header.")
        }
        let headers = parsed.headers
        func header(_ name: String) -> String? {
            headers.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.value
        }
        let snippet = String(prefix((parsed.textBody ?? parsed.htmlBody ?? ""), upTo: 180))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ImportedMessage(
            accountID: accountID,
            messageID: accountID + ":eml:" + UUID().uuidString,
            sender: from.name ?? from.address,
            replyAddress: from.address,
            subject: parsed.subject ?? "(No subject)",
            toAddresses: parsed.to.map(participantLine).joined(separator: ", "),
            ccAddresses: parsed.cc.map(participantLine).joined(separator: ", "),
            snippet: snippet,
            body: parsed.textBody,
            htmlBody: parsed.htmlBody,
            received: parsed.date ?? receivedFallback,
            unread: true,
            flagged: false,
            internetMessageID: header("Message-ID").map { trimmed($0) },
            inReplyTo: header("In-Reply-To").map { trimmed($0) },
            references: (header("References") ?? "").split(separator: " ").map { trimmed(String($0)) },
            rawHeaders: headers,
            attachments: parsed.attachments,
            source: data
        )
    }

    private static func participantLine(_ participant: EmailParticipant) -> String {
        if let name = participant.name, !name.isEmpty {
            return "\(name) <\(participant.address)>"
        }
        return participant.address
    }

    private static func trimmed(_ value: String) -> String {
        // Whitespace-only trim: Message-ID / In-Reply-To values keep their
        // angle brackets so imported mail threads against synced messages,
        // which store the raw header value (EmailHeaderAnalyzer).
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func prefix(_ text: String, upTo length: Int) -> String {
        String(text.prefix(length))
    }
}
