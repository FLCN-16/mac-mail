import Foundation

/// Pure thread-assignment engine for real threading (spec RD-01).
///
/// Groups messages into threads by `References` / `In-Reply-To` header chains,
/// falling back to normalized-subject matching within the same account.
/// Account-scoped by construction: indexes never mix accounts, so identical
/// Message-IDs or subjects in two accounts stay separate threads.
///
/// Stateless and UI-free: `LinkedAccounts`/`LocalMailStore` feed parsed headers
/// in and persist the returned thread IDs.
public enum ThreadAssigner {

    /// One message awaiting a thread decision.
    public struct Incoming: Sendable, Equatable {
        public let messageID: String
        public let accountID: String
        public let subject: String
        /// RFC 5322 `Message-ID` (angle brackets stripped), if advertised.
        public let internetMessageID: String?
        /// RFC 5322 `In-Reply-To` (angle brackets stripped), if present.
        public let inReplyTo: String?
        /// RFC 5322 `References` entries (angle brackets stripped), oldest first.
        public let references: [String]
        public let receivedAt: Date

        public init(
            messageID: String,
            accountID: String,
            subject: String,
            internetMessageID: String? = nil,
            inReplyTo: String? = nil,
            references: [String] = [],
            receivedAt: Date
        ) {
            self.messageID = messageID
            self.accountID = accountID
            self.subject = subject
            self.internetMessageID = internetMessageID
            self.inReplyTo = inReplyTo
            self.references = references
            self.receivedAt = receivedAt
        }
    }

    /// The thread decision for one incoming message.
    public struct Assignment: Sendable, Equatable {
        public let messageID: String
        public let threadID: String
        /// True when the message joined an existing thread rather than starting one.
        public let joinedExistingThread: Bool
    }

    /// Message-ID → thread-ID links for messages already persisted.
    /// Keyed by `"\(accountID)|\(internetMessageID)"`.
    public struct PriorIndexes: Sendable, Equatable {
        public var threadByMessageID: [String: String]
        public var threadByNormalizedSubject: [String: String]

        public init(
            threadByMessageID: [String: String] = [:],
            threadByNormalizedSubject: [String: String] = [:]
        ) {
            self.threadByMessageID = threadByMessageID
            self.threadByNormalizedSubject = threadByNormalizedSubject
        }

        public static let empty = PriorIndexes()
    }

    public struct Result: Sendable, Equatable {
        public var assignments: [Assignment]
        /// Updated indexes including this batch — feed into the next call.
        public var indexes: PriorIndexes
    }

    /// Assigns each incoming message to a thread. Messages are processed in
    /// `receivedAt` order (oldest first) so replies meet their parents; input
    /// order is otherwise irrelevant to the outcome.
    public static func assign(
        _ incoming: [Incoming],
        prior: PriorIndexes = .empty,
        normalizeSubject: (String) -> String = MailCoreSubjectNormalizer.normalize
    ) -> Result {
        var threadByMessageID = prior.threadByMessageID
        var threadByNormalizedSubject = prior.threadByNormalizedSubject
        var assignments: [Assignment] = []
        assignments.reserveCapacity(incoming.count)

        for message in incoming.sorted(by: { $0.receivedAt < $1.receivedAt }) {
            let accountPrefix = "\(message.accountID)|"
            let subjectKey = accountPrefix + normalizeSubject(message.subject)
            let threadID: String?
            if let parent = parentReference(of: message),
               let existing = threadByMessageID[accountPrefix + parent] {
                // Reply chain: join the parent's thread.
                threadID = existing
            } else if let subjectThread = threadByNormalizedSubject[subjectKey] {
                // Subject fallback within the same account.
                threadID = subjectThread
            } else {
                threadID = nil
            }

            let joined = threadID != nil
            let resolvedThread = threadID ?? message.messageID
            assignments.append(Assignment(
                messageID: message.messageID,
                threadID: resolvedThread,
                joinedExistingThread: joined
            ))
            if let internetMessageID = message.internetMessageID, !internetMessageID.isEmpty {
                threadByMessageID[accountPrefix + internetMessageID] = resolvedThread
            }
            threadByNormalizedSubject[subjectKey] = resolvedThread
        }

        return Result(
            assignments: assignments,
            indexes: PriorIndexes(
                threadByMessageID: threadByMessageID,
                threadByNormalizedSubject: threadByNormalizedSubject
            )
        )
    }

    /// Nearest-parent-first reference order: `In-Reply-To`, then `References`
    /// reversed (closest ancestor last in RFC 5322 order).
    static func parentReference(of message: Incoming) -> String? {
        if let inReplyTo = message.inReplyTo?.trimmingCharacters(in: .whitespacesAndNewlines),
           !inReplyTo.isEmpty {
            return inReplyTo
        }
        for reference in message.references.reversed() {
            let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }
}

/// Default subject normalizer: strips leading Re:/Fw:/Fwd: prefixes and
/// lowercases, so "Re: Hello" and "hello" collapse onto one subject key.
public enum MailCoreSubjectNormalizer {
    public static func normalize(_ subject: String) -> String {
        var result = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        while true {
            let lower = result.lowercased()
            if lower.hasPrefix("re:") || lower.hasPrefix("fw:") {
                result = String(result.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else if lower.hasPrefix("fwd:") {
                result = String(result.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                break
            }
        }
        return result.lowercased()
    }
}
