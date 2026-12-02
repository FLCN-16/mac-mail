import Foundation

// MARK: - Pending Server Mutations (INB-07)

extension MailDatabase {
    private static func mapPendingMutation(row: SQLiteRow) throws -> PendingServerMutationRecord {
        PendingServerMutationRecord(
            id: try row.string("id"),
            accountID: try row.string("account_id"),
            messageID: try row.string("message_id"),
            providerUID: try row.optionalInt64("provider_uid").map { UInt32(clamping: $0) },
            uidValidity: try row.optionalInt64("uid_validity").map { UInt32(clamping: $0) },
            kind: PendingServerMutationRecord.Kind(
                rawValue: try row.string("mutation")
            ) ?? .markFlagged,
            providerFolderID: try row.optionalString("provider_folder_id"),
            createdAt: try row.date("created_at"),
            attemptCount: try row.int("attempt_count"),
            lastError: try row.optionalString("last_error")
        )
    }

    /// Durable spool of local mutations awaiting IMAP propagation.
    public func enqueuePendingServerMutation(_ record: PendingServerMutationRecord) throws {
        try conn.run(
            """
            INSERT INTO pending_server_mutations (id, account_id, message_id, provider_uid, uid_validity, mutation, provider_folder_id, created_at, attempt_count, last_error)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                provider_uid = excluded.provider_uid,
                uid_validity = excluded.uid_validity,
                provider_folder_id = excluded.provider_folder_id,
                attempt_count = excluded.attempt_count,
                last_error = excluded.last_error;
            """,
            arguments: [
                .init(record.id), .init(record.accountID), .init(record.messageID),
                .optional(record.providerUID.map(Int64.init)), .optional(record.uidValidity.map(Int64.init)),
                .init(record.kind.rawValue), .optional(record.providerFolderID), .init(record.createdAt),
                .init(record.attemptCount), .optional(record.lastError)
            ]
        )
    }

    /// Oldest-first queue for one account, for retry on the next sync.
    public func fetchPendingServerMutations(accountID: String) throws -> [PendingServerMutationRecord] {
        try conn.query(
            "SELECT * FROM pending_server_mutations WHERE account_id = ? ORDER BY created_at ASC, id ASC;",
            arguments: [.init(accountID)],
            map: Self.mapPendingMutation
        )
    }

    /// Queue across all accounts, for launch-time reconciliation.
    public func fetchAllPendingServerMutations() throws -> [PendingServerMutationRecord] {
        try conn.query(
            "SELECT * FROM pending_server_mutations ORDER BY created_at ASC, id ASC;",
            map: Self.mapPendingMutation
        )
    }

    public func countPendingServerMutations(accountID: String) throws -> Int {
        try conn.queryOne(
            "SELECT COUNT(*) AS n FROM pending_server_mutations WHERE account_id = ?;",
            arguments: [.init(accountID)]
        ) { try $0.int("n") } ?? 0
    }

    /// Marks a failed attempt and keeps it queued for the next sync.
    public func recordPendingServerMutationFailure(id: String, error: String) throws {
        try conn.run(
            """
            UPDATE pending_server_mutations
            SET attempt_count = attempt_count + 1, last_error = ?
            WHERE id = ?;
            """,
            arguments: [.init(error), .init(id)]
        )
    }

    /// Removes the spool entry after the server accepted the mutation.
    public func dequeuePendingServerMutation(id: String) throws {
        try conn.run("DELETE FROM pending_server_mutations WHERE id = ?;", arguments: [.init(id)])
    }

    /// Drops every spool entry for a message — e.g. when a newer mutation
    /// supersedes the queued ones (trash after flag).
    public func dequeuePendingServerMutations(messageID: String) throws {
        try conn.run("DELETE FROM pending_server_mutations WHERE message_id = ?;", arguments: [.init(messageID)])
    }

    public func deletePendingServerMutations(accountID: String) throws {
        try conn.run("DELETE FROM pending_server_mutations WHERE account_id = ?;", arguments: [.init(accountID)])
    }
}
