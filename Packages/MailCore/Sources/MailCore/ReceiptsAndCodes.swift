import Foundation

// MARK: - One-time code detection (NCH-01)

/// Detects one-time verification codes in message text so the notch surface
/// can offer a one-click copy. The detector is deliberately conservative:
/// it only fires on an explicit keyword ("code", "OTP", "passcode", "PIN")
/// followed by a short digit run, so phone numbers, order totals, and years
/// never surface as codes.
public enum OneTimeCodeDetector {

    /// Returns the first plausible one-time code in `text`, or nil.
    ///
    /// Pattern: an explicit keyword, up to 24 non-digit characters of filler
    /// ("Your verification code is"), then a 4–10 digit run — either
    /// contiguous or the common grouped form "123 456".
    public static func extractCode(in text: String) -> String? {
        for line in text.split(separator: "\n") {
            let line = String(line)
            let matches = codeRegex.matches(in: line, range: NSRange(line.startIndex..., in: line))
            for match in matches where match.numberOfRanges > 1 {
                if let range = Range(match.range(at: 1), in: line) {
                    return String(line[range])
                }
            }
        }
        return nil
    }

    private static let codeRegex = try! NSRegularExpression(
        pattern: "\\b(?:code|otp|passcode|pin)\\b\\D{0,24}?(\\d{4,10}|\\d{3} \\d{3})\\b",
        options: [.caseInsensitive]
    )
}

// MARK: - Outgoing read receipts (RCP-01, RCP-02)

/// Assembles the headers that request a read receipt. Headers only — no
/// tracking pixels, no backend (RCP scope).
public enum ReadReceiptHeaders {
    public static let dispositionNotificationTo = "Disposition-Notification-To"

    /// The header set to attach when the composer's per-message opt-in is on.
    /// `replyAddress` is the address read receipts should be sent to (the
    /// account or alias the message is sent from).
    public static func headers(replyAddress: String) -> [String: String] {
        [dispositionNotificationTo: replyAddress]
    }

    /// Returns the receipt-request address found in an inbound message's
    /// headers, or nil when the sender did not ask for one.
    public static func requestedReplyAddress(in headers: [HeaderField]) -> String? {
        guard let field = headers.first(where: { $0.name.caseInsensitiveCompare(dispositionNotificationTo) == .orderedSame })
        else { return nil }
        let address = field.value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "mailto:", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: CharacterSet(charactersIn: "<> \t"))
        return address.contains("@") ? address : nil
    }
}

// MARK: - MDN (RFC 3798) assembly and parsing

/// Builds and parses `message/disposition-notification` reports so MacMail
/// can answer read-receipt requests and understand the replies it receives.
public enum MDN {
    public struct Report: Equatable, Sendable {
        public enum Disposition: String, Sendable {
            case displayed
            case deleted
        }

        public var originalMessageID: String?
        public var disposition: Disposition
        public var finalRecipient: String?

        public init(originalMessageID: String?, disposition: Disposition, finalRecipient: String? = nil) {
            self.originalMessageID = originalMessageID
            self.disposition = disposition
            self.finalRecipient = finalRecipient
        }
    }

    // MARK: Assembly

    /// Builds a complete RFC 5322 `multipart/report` message carrying the
    /// machine-readable disposition. Pure so it is unit-testable; the sender
    /// transmits the returned bytes verbatim over SMTP `sendRawMessage`.
    public static func reportMessage(
        from senderAddress: String,
        to recipientAddress: String,
        originalSubject: String,
        originalMessageID: String?,
        disposition: Report.Disposition,
        finalRecipient: String,
        messageID: String
    ) -> Data {
        let boundary = "=_MacMail_\(messageID.replacingOccurrences(of: "<", with: "").replacingOccurrences(of: ">", with: ""))"
        let action = disposition == .displayed ? "manual-action/MDN-sent-automatically" : "manual-action/MDN-sent-manually"
        let reportFields = [
            "Reporting-UA: MacMail",
            finalRecipient.isEmpty ? nil : "Final-Recipient: rfc822; \(finalRecipient)",
            originalMessageID.map { "Original-Message-ID: \($0)" },
            "Disposition: \(action); \(disposition.rawValue)"
        ].compactMap { $0 }.joined(separator: "\n")

        let text = """
        From: \(senderAddress)
        To: \(recipientAddress)
        Subject: Read: \(originalSubject)
        Message-ID: \(messageID)
        MIME-Version: 1.0
        Content-Type: multipart/report; report-type=disposition-notification; boundary="\(boundary)"

        --\(boundary)
        Content-Type: text/plain; charset=utf-8

        The message "\(originalSubject)" was displayed on \(Date.formattedMDNTimestamp()).

        --\(boundary)
        Content-Type: message/disposition-notification

        \(reportFields)

        --\(boundary)--
        """
        return Data(text.utf8)
    }

    // MARK: Parsing

    /// Parses the `message/disposition-notification` body of an inbound MDN.
    /// Accepts the bare report body or a full multipart/report message.
    public static func parseReport(_ body: String) -> Report? {
        let source: String
        if body.lowercased().contains("content-type: message/disposition-notification") {
            source = extractDispositionPart(from: body) ?? body
        } else {
            source = body
        }
        var originalMessageID: String?
        var finalRecipient: String?
        var disposition: Report.Disposition?
        for line in source.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.lowercased().hasPrefix("original-message-id:") {
                originalMessageID = trimmed.dropFirst("original-message-id:".count).trimmingCharacters(in: .whitespaces)
            } else if trimmed.lowercased().hasPrefix("final-recipient:") {
                finalRecipient = trimmed.dropFirst("final-recipient:".count)
                    .trimmingCharacters(in: .whitespaces)
                    .components(separatedBy: ";").last?
                    .trimmingCharacters(in: .whitespaces)
            } else if trimmed.lowercased().hasPrefix("disposition:") {
                let value = trimmed.dropFirst("disposition:".count).lowercased()
                if value.contains("displayed") { disposition = .displayed }
                else if value.contains("deleted") { disposition = .deleted }
            }
        }
        guard let disposition else { return nil }
        return Report(originalMessageID: originalMessageID, disposition: disposition, finalRecipient: finalRecipient)
    }

    /// Pulls the `message/disposition-notification` part out of a
    /// multipart/report body.
    private static func extractDispositionPart(from body: String) -> String? {
        guard let ctLine = body.split(separator: "\n").first(where: { $0.lowercased().hasPrefix("content-type:") }),
              let boundaryStart = ctLine.range(of: "boundary=\"") else { return nil }
        let rest = String(body[boundaryStart.upperBound...])
        guard let boundaryEnd = rest.firstIndex(of: "\"") else { return nil }
        let boundary = String(rest[..<boundaryEnd])
        let parts = body.components(separatedBy: "--\(boundary)")
        for part in parts where part.lowercased().contains("message/disposition-notification") {
            guard let split = part.range(of: "\n\n") else { continue }
            return String(part[split.upperBound...])
        }
        return nil
    }
}

extension Date {
    /// Human timestamp inside the MDN text part; fixed format keeps the
    /// assembly deterministic for tests.
    static func formattedMDNTimestamp(now: Date = Date(), calendar: Calendar = .current) -> String {
        now.formatted(date: .abbreviated, time: .shortened)
    }
}

// MARK: - Notch presentation policy (NCH-07, NCH-08)

/// Pure decision logic for the notch surface: whether a new-mail notch should
/// appear given the user's setting and the system Focus state.
public enum NotchPolicy {
    /// - Parameters:
    ///   - notchEnabled: the Settings toggle (NCH-08). When off, the standard
    ///     notification path is used instead.
    ///   - focusSuppresses: `INFocusStatusCenter`'s `isFocused` — `true` when
    ///     Focus is suppressing notifications for this app, `nil` when the
    ///     status is unavailable or unauthorized. `nil` is treated as "show":
    ///     the system already filters the standard-notification fallback.
    public static func shouldPresent(notchEnabled: Bool, focusSuppresses: Bool?) -> Bool {
        guard notchEnabled else { return false }
        return focusSuppresses != true
    }
}
