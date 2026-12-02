import Foundation

/// Plans IMAP propagation for locally-applied mutations (INB-07).
///
/// Pure logic, no I/O: the caller fetches the spool, executes the plan's
/// server operations, then reports outcomes back through the spool API.
public enum ServerMutationPlanner {

    /// A server operation derived from one or more queued records.
    public struct Operation: Equatable, Sendable {
        public let recordID: String
        public let kind: PendingServerMutationRecord.Kind
        public let providerUID: UInt32?
        /// Destination mailbox name for `.moveToFolder` operations.
        public let providerFolderID: String?

        public init(recordID: String, kind: PendingServerMutationRecord.Kind, providerUID: UInt32?, providerFolderID: String? = nil) {
            self.recordID = recordID
            self.kind = kind
            self.providerUID = providerUID
            self.providerFolderID = providerFolderID
        }
    }

    public struct Plan: Equatable, Sendable {
        /// Records whose newest state was folded into a later record for the
        /// same message (e.g. flag then trash) — drop them without touching
        /// the server, the superseding record still carries the state.
        public var supersededRecordIDs: [String]
        /// Server operations to run, oldest queued mutation first.
        public var operations: [Operation]

        public init(supersededRecordIDs: [String] = [], operations: [Operation] = []) {
            self.supersededRecordIDs = supersededRecordIDs
            self.operations = operations
        }
    }

    /// Records with no UID cannot address a server message; they are retried
    /// only if a later sync fills their UID, so the plan keeps them queued.
    public static func plan(for queue: [PendingServerMutationRecord]) -> Plan {
        var superseded: [String] = []
        var operations: [Operation] = []
        var latestByMessage: [String: PendingServerMutationRecord] = [:]

        for record in queue {
            if record.providerUID == nil {
                // Unaddressable for now; a re-enqueue with a UID will replace it.
                operations.append(Operation(recordID: record.id, kind: record.kind, providerUID: nil))
                continue
            }
            // A newer record for the same message supersedes older pending ones:
            // the end state on the server only needs the newest instruction.
            if let existing = latestByMessage[record.messageID] {
                superseded.append(existing.id)
                operations.removeAll { $0.recordID == existing.id }
            }
            latestByMessage[record.messageID] = record
            operations.append(Operation(recordID: record.id, kind: record.kind, providerUID: record.providerUID, providerFolderID: record.providerFolderID))
        }
        return Plan(supersededRecordIDs: superseded, operations: operations)
    }
}
