import Foundation

/// Pure follow-up planning (SCH-04/05): which active reminders should a
/// newly arrived message cancel.
///
/// A reminder waits for activity on its thread after our outbound message.
/// An incoming message qualifies as a reply per the reminder's
/// `qualifyingPolicy`; the reminder's own outbound message never counts —
/// it is the thing being waited on, not the reply.
public enum FollowUpPlanner {

    /// The newly arrived message, as the planner may see it.
    public struct Incoming: Equatable, Sendable {
        public var messageID: String
        public var accountID: String
        public var threadID: String
        /// Address of the sender of the incoming message.
        public var fromAddress: String
        /// True when the message was sent by the account owner (e.g. a
        /// synced Sent copy).
        public var isFromMe: Bool

        public init(
            messageID: String,
            accountID: String,
            threadID: String,
            fromAddress: String,
            isFromMe: Bool = false
        ) {
            self.messageID = messageID
            self.accountID = accountID
            self.threadID = threadID
            self.fromAddress = fromAddress
            self.isFromMe = isFromMe
        }
    }

    /// True when `incoming` satisfies `reminder`'s qualifying policy.
    public static func isQualifyingReply(
        reminder: ReminderRecord,
        incoming: Incoming,
        ownAddresses: Set<String>
    ) -> Bool {
        guard reminder.status == "active" else { return false }
        guard reminder.threadID == incoming.threadID else { return false }
        guard reminder.accountID == incoming.accountID else { return false }
        // Our own outbound echo is never the awaited reply.
        if incoming.isFromMe || ownAddresses.contains(normalize(incoming.fromAddress)) {
            return false
        }
        switch reminder.qualifyingPolicy {
        case "any_external_reply":
            return true
        case "any_reply":
            return true
        default:
            // Unknown policies fail closed: the reminder stays armed.
            return false
        }
    }

    /// Reminder IDs that `incoming` cancels, in reminder order.
    public static func plan(
        activeReminders: [ReminderRecord],
        incoming: Incoming,
        ownAddresses: Set<String>
    ) -> [String] {
        activeReminders
            .filter { isQualifyingReply(reminder: $0, incoming: incoming, ownAddresses: ownAddresses) }
            .map(\.id)
    }

    private static func normalize(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespaces).lowercased()
    }
}
