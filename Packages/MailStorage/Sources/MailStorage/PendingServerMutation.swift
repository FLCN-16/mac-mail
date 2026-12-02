import Foundation

/// A local mail mutation that still needs to reach the IMAP server.
///
/// Mutations apply locally first; the record is the durable spool that makes
/// the server converge on the local truth (INB-07). Failures increment
/// `attemptCount` and keep `lastError` so the next sync can retry and the UI
/// can surface the account as degraded.
public struct PendingServerMutationRecord: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case markFlagged
        case markUnflagged
        case markRead
        case markUnread
        case moveToArchive
        case moveToTrash
        case moveToInbox
        /// Generic move to any provider folder (Phase 2.2); `providerFolderID`
        /// carries the destination mailbox name.
        case moveToFolder
    }

    public var id: String
    public var accountID: String
    /// The app-layer message id (`accountID:uid`).
    public var messageID: String
    /// IMAP UID of the message, when known.
    public var providerUID: UInt32?
    public var uidValidity: UInt32?
    public var kind: Kind
    /// Destination mailbox name for `.moveToFolder` moves.
    public var providerFolderID: String?
    public var createdAt: Date
    public var attemptCount: Int
    public var lastError: String?

    public init(
        id: String = UUID().uuidString,
        accountID: String,
        messageID: String,
        providerUID: UInt32? = nil,
        uidValidity: UInt32? = nil,
        kind: Kind,
        providerFolderID: String? = nil,
        createdAt: Date = .now,
        attemptCount: Int = 0,
        lastError: String? = nil
    ) {
        self.id = id
        self.accountID = accountID
        self.messageID = messageID
        self.providerUID = providerUID
        self.uidValidity = uidValidity
        self.kind = kind
        self.providerFolderID = providerFolderID
        self.createdAt = createdAt
        self.attemptCount = attemptCount
        self.lastError = lastError
    }
}
