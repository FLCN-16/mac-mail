import Foundation

// MARK: - Typed App Preferences (Phase 2.1)

extension MailDatabase {
    /// Writes one typed preference value; the JSON payload is decoded back into
    /// `T` on read, so a corrupt value surfaces as nil instead of crashing.
    public func setAppPreference<T: Codable & Equatable & Sendable>(key: String, value: T) throws {
        let payload = AppPreferenceRecord(value: value)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)
        try conn.run(
            """
            INSERT INTO app_preferences (key, value_json, updated_at) VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at;
            """,
            arguments: [.init(key), .init(String(data: data, encoding: .utf8) ?? "{}"), .init(Date())]
        )
    }

    public func appPreference<T: Codable & Equatable & Sendable>(key: String, as type: T.Type) throws -> T? {
        let json: String? = try conn.queryOne(
            "SELECT value_json FROM app_preferences WHERE key = ?;",
            arguments: [.init(key)],
            map: { try $0.string("value_json") }
        )
        guard let json else { return nil }
        guard let data = json.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(AppPreferenceRecord<T>.self, from: data).value
    }

    public func deleteAppPreference(key: String) throws {
        try conn.run("DELETE FROM app_preferences WHERE key = ?;", arguments: [.init(key)])
    }
}

// MARK: - Folder Deletion & Rename (Phase 2.2)

extension MailDatabase {
    /// Deletes a custom folder along with its memberships. System-role folders
    /// (inbox/sent/drafts/archive/trash/spam) are protected — deleting the
    /// trash would orphan every trashed thread.
    public func deleteFolder(id: String) throws {
        guard let folder = try fetchFolder(id: id) else { return }
        guard folder.role == .custom || folder.role == .local else {
            throw MailStorageError.invalidData("The “\(folder.name)” mailbox is a system folder and cannot be deleted.")
        }
        try conn.transaction {
            try conn.run("DELETE FROM message_folders WHERE folder_id = ?;", arguments: [.init(id)])
            try conn.run("UPDATE folders SET parent_id = NULL WHERE parent_id = ?;", arguments: [.init(id)])
            try conn.run("DELETE FROM folders WHERE id = ?;", arguments: [.init(id)])
        }
    }

    public func renameFolder(id: String, name: String) throws {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MailStorageError.invalidData("A mailbox needs a name.")
        }
        try conn.run(
            "UPDATE folders SET name = ?, updated_at = ? WHERE id = ?;",
            arguments: [.init(trimmed), .init(Date()), .init(id)]
        )
    }
}
