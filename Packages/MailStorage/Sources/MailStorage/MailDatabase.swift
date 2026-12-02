#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation
import MailCore

/// Central actor owning the encrypted local SQLite database (`mail.sqlite` via AES-256-GCM VFS)
/// and encrypted attachment blob store. Uses WAL mode for concurrent read-only WidgetKit access.
public actor MailDatabase {
    // Immutable and set during init, so any isolation domain may read it.
    nonisolated public let databaseURL: URL?
    public let blobStore: AttachmentBlobStore
    public let isEncrypted: Bool
    let conn: SQLiteConnection

    /// The app group shared by the MacMail app and the MailWidgets extension
    /// (SYS-01 fix, Docs/SurveyVerification.md finding 3). Both targets carry
    /// the matching entitlement so the widget reads the app's database.
    public static let sharedAppGroupID = "group.com.example.macmail"

    /// Default App Support / App Group directory for `mail.sqlite` and attachment blobs.
    public static func defaultContainerURL(appGroupID: String? = nil) -> URL {
        #if canImport(Darwin)
        if let appGroupID,
           let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID) {
            return groupURL.appending(path: "Library/Application Support/MacMail", directoryHint: .isDirectory)
        }
        return URL.applicationSupportDirectory.appending(path: "MacMail", directoryHint: .isDirectory)
        #else
        // Non-Darwin (local test runs only): XDG-style data directory.
        let dataHome = ProcessInfo.processInfo.environment["XDG_DATA_HOME"]
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/share").path
        return URL(fileURLWithPath: dataHome, isDirectory: true).appending(path: "MacMail", directoryHint: .isDirectory)
        #endif
    }

    public init(directoryURL: URL, filename: String = "mail.sqlite", encryptionKey: SymmetricKey? = nil) throws {
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        let dbURL = directoryURL.appending(path: filename)
        let blobsURL = directoryURL.appending(path: "Blobs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: blobsURL, withIntermediateDirectories: true)

        let resolvedKey = try encryptionKey ?? DatabaseKeyManager.loadOrCreateKey()
        self.databaseURL = dbURL
        self.blobStore = AttachmentBlobStore(rootURL: blobsURL, encryptionKey: resolvedKey)
        self.conn = try SQLiteConnection(path: dbURL.path, readOnly: false, encryptionKey: resolvedKey)
        self.isEncrypted = conn.isEncrypted
        try DatabaseMigrations.migrate(conn)
    }

    /// Creates an in-memory SQLite database (with an encrypted temporary blob directory) for isolated tests.
    public init(inMemoryBlobRoot: URL? = nil, encryptionKey: SymmetricKey = SymmetricKey(size: .bits256)) throws {
        let blobsURL = inMemoryBlobRoot ?? FileManager.default.temporaryDirectory
            .appending(path: "MacMailBlobs-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: blobsURL, withIntermediateDirectories: true)

        self.databaseURL = nil
        self.blobStore = AttachmentBlobStore(rootURL: blobsURL, encryptionKey: encryptionKey)
        self.conn = try SQLiteConnection(path: ":memory:", readOnly: false, encryptionKey: nil)
        self.isEncrypted = true
        try DatabaseMigrations.migrate(conn)
    }

    // MARK: - Maintenance & Diagnostics

    public func appliedMigrationVersions() throws -> [Int] {
        try conn.query("SELECT version FROM schema_migrations ORDER BY version ASC;") {
            try $0.int("version")
        }
    }

    public func vacuum() throws {
        try conn.execute("VACUUM;")
    }

    public func walCheckpoint() throws {
        try conn.execute("PRAGMA wal_checkpoint(TRUNCATE);")
    }

    public func storageStats(forAccount accountID: String) throws -> AccountStorageStats {
        let folderCount = try conn.queryOne(
            "SELECT COUNT(*) AS c FROM folders WHERE account_id = ?;",
            arguments: [.init(accountID)]
        ) { try $0.int("c") } ?? 0

        let threadCount = try conn.queryOne(
            "SELECT COUNT(*) AS c FROM threads WHERE account_id = ?;",
            arguments: [.init(accountID)]
        ) { try $0.int("c") } ?? 0

        let msgStats = try conn.queryOne(
            "SELECT COUNT(*) AS c, COALESCE(SUM(byte_size), 0) AS bytes FROM messages WHERE account_id = ?;",
            arguments: [.init(accountID)]
        ) { row -> (Int, Int64) in
            (try row.int("c"), try row.int64("bytes"))
        } ?? (0, 0)

        let attachmentCount = try conn.queryOne(
            """
            SELECT COUNT(*) AS c FROM attachments a
            JOIN messages m ON m.id = a.message_id
            WHERE m.account_id = ?;
            """,
            arguments: [.init(accountID)]
        ) { try $0.int("c") } ?? 0

        let inlinePictureCount = try conn.queryOne(
            "SELECT COUNT(*) AS c FROM inline_pictures WHERE account_id = ?;",
            arguments: [.init(accountID)]
        ) { try $0.int("c") } ?? 0

        return AccountStorageStats(
            accountID: accountID,
            folderCount: folderCount,
            threadCount: threadCount,
            messageCount: msgStats.0,
            attachmentCount: attachmentCount,
            inlinePictureCount: inlinePictureCount,
            messageBytes: msgStats.1,
            blobBytes: blobStore.totalBytes(forAccount: accountID)
        )
    }

    // MARK: - Shared JSON & FTS Helpers

    static let jsonEncoder: JSONEncoder = {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .secondsSince1970
        return enc
    }()

    static let jsonDecoder: JSONDecoder = {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .secondsSince1970
        return dec
    }()

    static func encodeJSON<T: Encodable>(_ value: T, fallback: String = "[]") -> String {
        guard let data = try? jsonEncoder.encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return fallback
        }
        return str
    }

    static func decodeJSON<T: Decodable>(_ type: T.Type, from json: String?, fallback: T) -> T {
        guard let json, let data = json.data(using: .utf8),
              let value = try? jsonDecoder.decode(T.self, from: data) else {
            return fallback
        }
        return value
    }

    func rebuildFTSIndex(forMessageID messageID: String) throws {
        try conn.run("DELETE FROM messages_fts WHERE message_id = ?;", arguments: [.init(messageID)])

        guard let msgRow = try conn.queryOne(
            """
            SELECT id, account_id, subject, from_name, from_address, to_json, cc_json, text_body, html_body_sanitized
            FROM messages WHERE id = ?;
            """,
            arguments: [.init(messageID)],
            map: { row in
                (
                    id: try row.string("id"),
                    accountID: try row.string("account_id"),
                    subject: try row.string("subject"),
                    fromName: try row.optionalString("from_name"),
                    fromAddress: try row.string("from_address"),
                    toJSON: try row.string("to_json"),
                    ccJSON: try row.string("cc_json"),
                    textBody: try row.optionalString("text_body"),
                    htmlBody: try row.optionalString("html_body_sanitized")
                )
            }
        ) else {
            return
        }

        let toList = Self.decodeJSON([EmailParticipant].self, from: msgRow.toJSON, fallback: [])
        let ccList = Self.decodeJSON([EmailParticipant].self, from: msgRow.ccJSON, fallback: [])
        let recipientsText = (toList + ccList).map(\.formatted).joined(separator: " ")
        let fromText = [msgRow.fromName, msgRow.fromAddress].compactMap { $0 }.joined(separator: " ")

        let bodyText: String
        if let text = msgRow.textBody, !text.isEmpty {
            bodyText = text
        } else if let html = msgRow.htmlBody, !html.isEmpty {
            bodyText = HTMLSanitizer.plainText(from: html)
        } else {
            bodyText = ""
        }

        let attachmentNames = try conn.query(
            "SELECT filename FROM attachments WHERE message_id = ?;",
            arguments: [.init(messageID)]
        ) { try $0.string("filename") }.joined(separator: " ")

        let tagsText = try conn.query(
            """
            SELECT DISTINCT t.name FROM tags t
            LEFT JOIN message_tags mt ON mt.tag_id = t.id AND mt.message_id = ?
            LEFT JOIN thread_tags tt ON tt.tag_id = t.id AND tt.thread_id = (SELECT thread_id FROM messages WHERE id = ?)
            WHERE mt.message_id IS NOT NULL OR tt.thread_id IS NOT NULL;
            """,
            arguments: [.init(messageID), .init(messageID)]
        ) { try $0.string("name") }.joined(separator: " ")

        try conn.run(
            """
            INSERT INTO messages_fts (message_id, account_id, subject, from_text, recipients_text, body_text, attachment_names, tags_text)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            arguments: [
                .init(msgRow.id),
                .init(msgRow.accountID),
                .init(msgRow.subject),
                .init(fromText),
                .init(recipientsText),
                .init(bodyText),
                .init(attachmentNames),
                .init(tagsText)
            ]
        )
    }

    func rebuildFTSIndexForThread(_ threadID: String) throws {
        let messageIDs = try conn.query(
            "SELECT id FROM messages WHERE thread_id = ?;",
            arguments: [.init(threadID)]
        ) { try $0.string("id") }
        for id in messageIDs {
            try rebuildFTSIndex(forMessageID: id)
        }
    }

    func recalculateThread(_ threadID: String) throws {
        guard let agg = try conn.queryOne(
            """
            SELECT
                COUNT(*) AS message_count,
                SUM(CASE WHEN is_unread = 1 THEN 1 ELSE 0 END) AS unread_count,
                MAX(CASE WHEN is_flagged = 1 THEN 1 ELSE 0 END) AS is_flagged,
                MAX(CASE WHEN has_attachments = 1 THEN 1 ELSE 0 END) AS has_attachments,
                MAX(received_at) AS latest_at
            FROM messages
            WHERE thread_id = ?;
            """,
            arguments: [.init(threadID)],
            map: { row in
                (
                    messageCount: try row.int("message_count"),
                    unreadCount: try row.optionalInt("unread_count") ?? 0,
                    isFlagged: (try row.optionalInt("is_flagged") ?? 0) != 0,
                    hasAttachments: (try row.optionalInt("has_attachments") ?? 0) != 0,
                    latestAt: try row.optionalDate("latest_at")
                )
            }
        ), agg.messageCount > 0 else {
            return
        }

        let latestSnippet = try conn.queryOne(
            "SELECT snippet FROM messages WHERE thread_id = ? ORDER BY received_at DESC LIMIT 1;",
            arguments: [.init(threadID)]
        ) { try $0.string("snippet") } ?? ""

        let senderRows = try conn.query(
            "SELECT DISTINCT from_name, from_address FROM messages WHERE thread_id = ? ORDER BY received_at ASC;",
            arguments: [.init(threadID)]
        ) { row in
            EmailParticipant(name: try row.optionalString("from_name"), address: try row.string("from_address"))
        }

        try conn.run(
            """
            UPDATE threads
            SET message_count = ?,
                unread_count = ?,
                is_flagged = ?,
                has_attachments = ?,
                latest_message_at = ?,
                snippet = ?,
                participant_summary_json = ?,
                updated_at = ?
            WHERE id = ?;
            """,
            arguments: [
                .init(agg.messageCount),
                .init(agg.unreadCount),
                .init(agg.isFlagged),
                .init(agg.hasAttachments),
                .init(agg.latestAt ?? .now),
                .init(latestSnippet),
                .init(Self.encodeJSON(senderRows)),
                .init(Date()),
                .init(threadID)
            ]
        )
    }

    func recalculateFolderCounts(_ folderID: String) throws {
        let counts = try conn.queryOne(
            """
            SELECT
                COUNT(*) AS total_count,
                SUM(CASE WHEN m.is_unread = 1 THEN 1 ELSE 0 END) AS unread_count
            FROM message_folders mf
            JOIN messages m ON m.id = mf.message_id
            WHERE mf.folder_id = ?;
            """,
            arguments: [.init(folderID)]
        ) { row in
            (total: try row.int("total_count"), unread: try row.optionalInt("unread_count") ?? 0)
        } ?? (total: 0, unread: 0)

        try conn.run(
            "UPDATE folders SET total_count = ?, unread_count = ?, updated_at = ? WHERE id = ?;",
            arguments: [.init(counts.total), .init(counts.unread), .init(Date()), .init(folderID)]
        )
    }
}

/// Lightweight read-only snapshot reader for WidgetKit (`MailWidgets`) and read-only consumers using WAL mode.
public final class MailDatabaseReader: Sendable {
    public let databaseURL: URL
    private let encryptionKey: SymmetricKey?

    public init(databaseURL: URL, encryptionKey: SymmetricKey? = nil) throws {
        self.databaseURL = databaseURL
        self.encryptionKey = try encryptionKey ?? DatabaseKeyManager.readKey()
    }

    public func fetchRecentThreads(accountID: String? = nil, limit: Int = 10) throws -> [ThreadRecord] {
        let conn = try SQLiteConnection(path: databaseURL.path, readOnly: true, encryptionKey: encryptionKey)
        var sql = """
            SELECT * FROM threads
            WHERE id NOT IN (
                SELECT DISTINCT m.thread_id FROM messages m
                JOIN message_folders mf ON mf.message_id = m.id
                JOIN folders f ON f.id = mf.folder_id
                WHERE f.role IN ('spam', 'trash')
            )
            """
        var args: [SQLiteValue] = []
        if let accountID {
            sql += " AND account_id = ?"
            args.append(.init(accountID))
        }
        sql += " ORDER BY is_pinned DESC, latest_message_at DESC LIMIT ?;"
        args.append(.init(limit))
        return try conn.query(sql, arguments: args, map: MailDatabase.mapThreadRow)
    }

    public func totalUnreadCount(accountID: String? = nil) throws -> Int {
        let conn = try SQLiteConnection(path: databaseURL.path, readOnly: true, encryptionKey: encryptionKey)
        var sql = """
            SELECT COUNT(DISTINCT m.id) AS c
            FROM messages m
            LEFT JOIN message_folders mf ON mf.message_id = m.id
            LEFT JOIN folders f ON f.id = mf.folder_id
            WHERE m.is_unread = 1 AND (f.role IS NULL OR f.role NOT IN ('spam', 'trash'))
            """
        var args: [SQLiteValue] = []
        if let accountID {
            sql += " AND m.account_id = ?"
            args.append(.init(accountID))
        }
        return try conn.queryOne(sql, arguments: args) { try $0.int("c") } ?? 0
    }

    /// Per-account unread totals for widget account summaries (SYS-01).
    public func fetchUnreadCountsByAccount() throws -> [String: Int] {
        let conn = try SQLiteConnection(path: databaseURL.path, readOnly: true, encryptionKey: encryptionKey)
        let sql = """
            SELECT m.account_id AS account, COUNT(DISTINCT m.id) AS c
            FROM messages m
            LEFT JOIN message_folders mf ON mf.message_id = m.id
            LEFT JOIN folders f ON f.id = mf.folder_id
            WHERE m.is_unread = 1 AND (f.role IS NULL OR f.role NOT IN ('spam', 'trash'))
            GROUP BY m.account_id
            ORDER BY account;
            """
        var counts: [String: Int] = [:]
        try conn.query(sql) { row in
            if let account = try row.optionalString("account") {
                counts[account] = try row.int("c")
            }
        }
        return counts
    }
}
