import Foundation

/// Extracts RFC 5322 threading headers from a raw header list.
///
/// Fallback path for providers that deliver headers only as strings
/// (e.g. Microsoft Graph `internetMessageHeaders`); the IMAP path reads the
/// typed `MessageInfo` fields instead.
public enum ThreadHeaderScanner {

    public struct ThreadHeaders: Sendable, Equatable {
        public var messageID: String?
        public var inReplyTo: String?
        public var references: [String]

        public init(messageID: String? = nil, inReplyTo: String? = nil, references: [String] = []) {
            self.messageID = messageID
            self.inReplyTo = inReplyTo
            self.references = references
        }
    }

    /// Case-insensitive single header lookup; last value wins on repeats.
    public static func scan(_ rawHeaders: [HeaderField]) -> ThreadHeaders {
        var messageID: String?
        var inReplyTo: String?
        var references: [String] = []
        for field in rawHeaders {
            switch field.name.lowercased() {
            case "message-id":
                messageID = sanitizeID(field.value)
            case "in-reply-to":
                inReplyTo = sanitizeID(field.value)
            case "references":
                references = field.value
                    .split(whereSeparator: { $0.isWhitespace })
                    .map { sanitizeID(String($0)) }
                    .filter { !$0.isEmpty }
            default:
                continue
            }
        }
        return ThreadHeaders(messageID: messageID, inReplyTo: inReplyTo, references: references)
    }

    /// Strips surrounding angle brackets and whitespace so the same
    /// Message-ID compares equal across providers that quote differently.
    public static func sanitizeID(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.hasPrefix("<"), result.hasSuffix(">"), result.count >= 2 {
            result = String(result.dropFirst().dropLast())
        }
        return result
    }
}
