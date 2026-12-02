import Foundation
import MailCore

extension MailDatabase {
    // MARK: - Accounts, Identities & Addresses

    public func upsertAccount(_ account: AccountRecord) throws {
        let now = Date()
        try conn.run(
            """
            INSERT INTO accounts (
                id, provider, display_name, email, color_rgb, credential_ref, smtp_credential_ref,
                oauth_client_id, username, smtp_username, imap_host, imap_port, imap_tls,
                smtp_host, smtp_port, smtp_tls, jmap_session_url, include_in_unified, enabled,
                capabilities_json, sync_status, last_sync_error, cloud_sync_enabled, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                provider = excluded.provider,
                display_name = excluded.display_name,
                email = excluded.email,
                color_rgb = excluded.color_rgb,
                credential_ref = excluded.credential_ref,
                smtp_credential_ref = excluded.smtp_credential_ref,
                oauth_client_id = excluded.oauth_client_id,
                username = excluded.username,
                smtp_username = excluded.smtp_username,
                imap_host = excluded.imap_host,
                imap_port = excluded.imap_port,
                imap_tls = excluded.imap_tls,
                smtp_host = excluded.smtp_host,
                smtp_port = excluded.smtp_port,
                smtp_tls = excluded.smtp_tls,
                jmap_session_url = excluded.jmap_session_url,
                include_in_unified = excluded.include_in_unified,
                enabled = excluded.enabled,
                capabilities_json = excluded.capabilities_json,
                sync_status = excluded.sync_status,
                last_sync_error = excluded.last_sync_error,
                cloud_sync_enabled = excluded.cloud_sync_enabled,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .init(account.id),
                .init(account.provider.rawValue),
                .init(account.displayName),
                .init(account.email),
                .init(account.colorRGB),
                .init(account.credentialRef),
                .optional(account.smtpCredentialRef),
                .optional(account.oauthClientID),
                .optional(account.username),
                .optional(account.smtpUsername),
                .optional(account.imapHost),
                .optional(account.imapPort),
                .optional(account.imapTLS),
                .optional(account.smtpHost),
                .optional(account.smtpPort),
                .optional(account.smtpTLS),
                .optional(account.jmapSessionURL),
                .init(account.includeInUnified),
                .init(account.enabled),
                .init(account.capabilitiesJSON),
                .init(account.syncStatus),
                .optional(account.lastSyncError),
                .init(account.cloudSyncEnabled),
                .init(account.createdAt),
                .init(now)
            ]
        )
    }

    public func fetchAccounts(onlyEnabled: Bool = false) throws -> [AccountRecord] {
        let sql = onlyEnabled
            ? "SELECT * FROM accounts WHERE enabled = 1 ORDER BY created_at ASC;"
            : "SELECT * FROM accounts ORDER BY created_at ASC;"
        return try conn.query(sql, map: Self.mapAccountRow)
    }

    public func fetchAccount(id: String) throws -> AccountRecord? {
        try conn.queryOne("SELECT * FROM accounts WHERE id = ?;", arguments: [.init(id)], map: Self.mapAccountRow)
    }

    public func updateAccountSyncStatus(accountID: String, status: String, lastError: String? = nil) throws {
        try conn.run(
            "UPDATE accounts SET sync_status = ?, last_sync_error = ?, updated_at = ? WHERE id = ?;",
            arguments: [.init(status), .optional(lastError), .init(Date()), .init(accountID)]
        )
    }

    public func upsertIdentity(_ identity: IdentityRecord) throws {
        try conn.transaction {
            if identity.isDefault {
                try conn.run(
                    "UPDATE identities SET is_default = 0 WHERE account_id = ? AND id != ?;",
                    arguments: [.init(identity.accountID), .init(identity.id)]
                )
            }
            try conn.run(
                """
                INSERT INTO identities (id, account_id, address, display_name, signature_id, is_default, verified, cloud_id, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, address) DO UPDATE SET
                    display_name = excluded.display_name,
                    signature_id = excluded.signature_id,
                    is_default = excluded.is_default,
                    verified = excluded.verified,
                    cloud_id = excluded.cloud_id,
                    updated_at = excluded.updated_at;
                """,
                arguments: [
                    .init(identity.id),
                    .init(identity.accountID),
                    .init(identity.address),
                    .init(identity.displayName),
                    .optional(identity.signatureID),
                    .init(identity.isDefault),
                    .init(identity.verified),
                    .optional(identity.cloudID),
                    .init(identity.updatedAt)
                ]
            )
        }
    }

    public func fetchIdentities(accountID: String) throws -> [IdentityRecord] {
        try conn.query(
            "SELECT * FROM identities WHERE account_id = ? ORDER BY is_default DESC, address ASC;",
            arguments: [.init(accountID)],
            map: Self.mapIdentityRow
        )
    }

    /// Removes an alias. The account's last identity is protected — every
    /// account needs at least one sending address.
    public func deleteIdentity(id: String) throws {
        guard let identity = try conn.queryOne(
            "SELECT * FROM identities WHERE id = ?;",
            arguments: [.init(id)],
            map: Self.mapIdentityRow
        ) else { return }
        let remaining = try conn.queryOne(
            "SELECT COUNT(*) AS n FROM identities WHERE account_id = ? AND id != ?;",
            arguments: [.init(identity.accountID), .init(id)]
        ) { try $0.int("n") } ?? 0
        guard remaining > 0 else {
            throw MailStorageError.invalidData("An account needs at least one sending address.")
        }
        try conn.run("DELETE FROM identities WHERE id = ?;", arguments: [.init(id)])
    }

    public func upsertAddress(_ address: AddressRecord) throws {
        try upsertAddressInternal(address)
    }

    private func upsertAddressInternal(_ address: AddressRecord) throws {
        if let accountID = address.accountID {
            try conn.run(
                """
                INSERT INTO addresses (id, account_id, normalized_address, display_name, source, preferred_identity_id, avatar_ref, message_count, last_seen_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, normalized_address) DO UPDATE SET
                    display_name = COALESCE(excluded.display_name, addresses.display_name),
                    preferred_identity_id = COALESCE(excluded.preferred_identity_id, addresses.preferred_identity_id),
                    avatar_ref = COALESCE(excluded.avatar_ref, addresses.avatar_ref),
                    message_count = addresses.message_count + 1,
                    last_seen_at = MAX(addresses.last_seen_at, excluded.last_seen_at);
                """,
                arguments: [
                    .init(address.id),
                    .init(accountID),
                    .init(address.normalizedAddress),
                    .optional(address.displayName),
                    .init(address.source),
                    .optional(address.preferredIdentityID),
                    .optional(address.avatarRef),
                    .init(address.messageCount),
                    .init(address.lastSeenAt)
                ]
            )
        } else {
            let existingID = try conn.queryOne(
                "SELECT id FROM addresses WHERE account_id IS NULL AND normalized_address = ?;",
                arguments: [.init(address.normalizedAddress)]
            ) { try $0.string("id") }

            if let existingID {
                try conn.run(
                    """
                    UPDATE addresses
                    SET display_name = COALESCE(?, display_name),
                        preferred_identity_id = COALESCE(?, preferred_identity_id),
                        avatar_ref = COALESCE(?, avatar_ref),
                        message_count = message_count + 1,
                        last_seen_at = MAX(last_seen_at, ?)
                    WHERE id = ?;
                    """,
                    arguments: [
                        .optional(address.displayName),
                        .optional(address.preferredIdentityID),
                        .optional(address.avatarRef),
                        .init(address.lastSeenAt),
                        .init(existingID)
                    ]
                )
            } else {
                try conn.run(
                    """
                    INSERT INTO addresses (id, account_id, normalized_address, display_name, source, preferred_identity_id, avatar_ref, message_count, last_seen_at)
                    VALUES (?, NULL, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    arguments: [
                        .init(address.id),
                        .init(address.normalizedAddress),
                        .optional(address.displayName),
                        .init(address.source),
                        .optional(address.preferredIdentityID),
                        .optional(address.avatarRef),
                        .init(address.messageCount),
                        .init(address.lastSeenAt)
                    ]
                )
            }
        }
    }

    public func searchAddresses(query: String, accountID: String? = nil, limit: Int = 20) throws -> [AddressRecord] {
        let pattern = "%\(query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())%"
        var sql = "SELECT * FROM addresses WHERE (LOWER(normalized_address) LIKE ? OR LOWER(COALESCE(display_name, '')) LIKE ?)"
        var args: [SQLiteValue] = [.init(pattern), .init(pattern)]
        if let accountID {
            sql += " AND (account_id = ? OR account_id IS NULL)"
            args.append(.init(accountID))
        }
        sql += " ORDER BY message_count DESC, last_seen_at DESC LIMIT ?;"
        args.append(.init(limit))
        return try conn.query(sql, arguments: args, map: Self.mapAddressRow)
    }

    // MARK: - Senders Table (Sender Images, First Message Received, Metadata)

    public func upsertSender(_ sender: SenderRecord) throws {
        try upsertSenderInternal(sender, incrementCountIfExists: false)
    }

    /// Records or updates a sender profile from an incoming/synced message, automatically preserving
    /// the earliest `first_received_at` and `first_message_id` ever received from that sender.
    public func recordSenderFromMessage(
        _ message: MessageRecord,
        isNewMessage: Bool = true,
        avatarURL: String? = nil,
        avatarMimeType: String? = nil,
        avatarImageData: Data? = nil,
        avatarSourceKind: String? = nil,
        isVerifiedBIMI: Bool = false,
        unsubscribeURL: String? = nil,
        unsubscribeMailto: String? = nil,
        supportsOneClickUnsubscribe: Bool = false,
        listID: String? = nil,
        category: String = "primary"
    ) throws {
        let normalizedEmail = message.fromAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedEmail.isEmpty, normalizedEmail.contains("@") else { return }

        var blobRef: String?
        var inlineData = avatarImageData
        if let data = avatarImageData, data.count > 65_536 {
            let stored = try blobStore.writeBlob(data: data, accountID: message.accountID, preferredID: "sender-\(normalizedEmail)")
            blobRef = stored.relativeRef
            inlineData = nil
        }

        let resolvedUnsubURL = unsubscribeURL ?? message.listUnsubscribe
        let record = SenderRecord(
            accountID: message.accountID,
            email: normalizedEmail,
            displayName: message.fromName,
            avatarURL: avatarURL,
            avatarMimeType: avatarMimeType,
            avatarImageData: inlineData,
            avatarBlobRef: blobRef,
            avatarSourceKind: avatarSourceKind,
            firstMessageID: message.id,
            firstReceivedAt: message.receivedAt,
            lastMessageID: message.id,
            lastReceivedAt: message.receivedAt,
            messageCount: 1,
            isVerifiedBIMI: isVerifiedBIMI,
            isNewsletter: message.isSubscription || resolvedUnsubURL != nil || unsubscribeMailto != nil,
            listUnsubscribe: message.listUnsubscribe ?? resolvedUnsubURL ?? unsubscribeMailto,
            unsubscribeURL: resolvedUnsubURL,
            unsubscribeMailto: unsubscribeMailto,
            supportsOneClickUnsubscribe: supportsOneClickUnsubscribe,
            listID: listID,
            category: category,
            createdAt: message.receivedAt,
            updatedAt: Date()
        )
        try upsertSenderInternal(record, incrementCountIfExists: isNewMessage)
    }

    private func upsertSenderInternal(_ sender: SenderRecord, incrementCountIfExists: Bool) throws {
        let countIncrement = incrementCountIfExists ? 1 : 0
        if let accountID = sender.accountID {
            try conn.run(
                """
                INSERT INTO senders (
                    id, account_id, email, domain, display_name,
                    avatar_url, avatar_mime_type, avatar_image_data, avatar_blob_ref, avatar_source_kind,
                    first_message_id, first_received_at, last_message_id, last_received_at, message_count,
                    is_verified_bimi, is_newsletter, list_unsubscribe,
                    unsubscribe_url, unsubscribe_mailto, supports_one_click_unsubscribe, list_id, unsubscribed_at,
                    screener_state, category, is_trusted, is_blocked, always_load_images,
                    display_mode_override, notes, metadata_json, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, email) DO UPDATE SET
                    display_name = COALESCE(excluded.display_name, senders.display_name),
                    avatar_url = COALESCE(excluded.avatar_url, senders.avatar_url),
                    avatar_mime_type = COALESCE(excluded.avatar_mime_type, senders.avatar_mime_type),
                    avatar_image_data = COALESCE(excluded.avatar_image_data, senders.avatar_image_data),
                    avatar_blob_ref = COALESCE(excluded.avatar_blob_ref, senders.avatar_blob_ref),
                    avatar_source_kind = COALESCE(excluded.avatar_source_kind, senders.avatar_source_kind),
                    first_message_id = CASE
                        WHEN excluded.first_received_at < senders.first_received_at THEN excluded.first_message_id
                        ELSE COALESCE(senders.first_message_id, excluded.first_message_id)
                    END,
                    first_received_at = MIN(senders.first_received_at, excluded.first_received_at),
                    last_message_id = CASE
                        WHEN excluded.last_received_at >= senders.last_received_at THEN excluded.last_message_id
                        ELSE senders.last_message_id
                    END,
                    last_received_at = MAX(senders.last_received_at, excluded.last_received_at),
                    message_count = senders.message_count + ?,
                    is_verified_bimi = senders.is_verified_bimi OR excluded.is_verified_bimi,
                    is_newsletter = senders.is_newsletter OR excluded.is_newsletter,
                    list_unsubscribe = COALESCE(excluded.list_unsubscribe, senders.list_unsubscribe),
                    unsubscribe_url = COALESCE(excluded.unsubscribe_url, senders.unsubscribe_url),
                    unsubscribe_mailto = COALESCE(excluded.unsubscribe_mailto, senders.unsubscribe_mailto),
                    supports_one_click_unsubscribe = senders.supports_one_click_unsubscribe OR excluded.supports_one_click_unsubscribe,
                    list_id = COALESCE(excluded.list_id, senders.list_id),
                    unsubscribed_at = COALESCE(excluded.unsubscribed_at, senders.unsubscribed_at),
                    updated_at = excluded.updated_at;
                """,
                arguments: [
                    .init(sender.id),
                    .init(accountID),
                    .init(sender.email),
                    .init(sender.domain),
                    .optional(sender.displayName),
                    .optional(sender.avatarURL),
                    .optional(sender.avatarMimeType),
                    .optional(sender.avatarImageData),
                    .optional(sender.avatarBlobRef),
                    .optional(sender.avatarSourceKind),
                    .optional(sender.firstMessageID),
                    .init(sender.firstReceivedAt),
                    .optional(sender.lastMessageID),
                    .init(sender.lastReceivedAt),
                    .init(sender.messageCount),
                    .init(sender.isVerifiedBIMI),
                    .init(sender.isNewsletter),
                    .optional(sender.listUnsubscribe),
                    .optional(sender.unsubscribeURL),
                    .optional(sender.unsubscribeMailto),
                    .init(sender.supportsOneClickUnsubscribe),
                    .optional(sender.listID),
                    .optional(sender.unsubscribedAt),
                    .init(sender.screenerState.rawValue),
                    .init(sender.category),
                    .init(sender.isTrusted),
                    .init(sender.isBlocked),
                    .init(sender.alwaysLoadImages),
                    .optional(sender.displayModeOverride),
                    .optional(sender.notes),
                    .init(sender.metadataJSON),
                    .init(sender.createdAt),
                    .init(sender.updatedAt),
                    .init(countIncrement)
                ]
            )
        } else {
            let existingID = try conn.queryOne(
                "SELECT id FROM senders WHERE account_id IS NULL AND email = ?;",
                arguments: [.init(sender.email)]
            ) { try $0.string("id") }

            if let existingID {
                try conn.run(
                    """
                    UPDATE senders
                    SET display_name = COALESCE(?, display_name),
                        avatar_url = COALESCE(?, avatar_url),
                        avatar_mime_type = COALESCE(?, avatar_mime_type),
                        avatar_image_data = COALESCE(?, avatar_image_data),
                        avatar_blob_ref = COALESCE(?, avatar_blob_ref),
                        avatar_source_kind = COALESCE(?, avatar_source_kind),
                        first_message_id = CASE
                            WHEN ? < first_received_at THEN ?
                            ELSE COALESCE(first_message_id, ?)
                        END,
                        first_received_at = MIN(first_received_at, ?),
                        last_message_id = CASE
                            WHEN ? >= last_received_at THEN ?
                            ELSE last_message_id
                        END,
                        last_received_at = MAX(last_received_at, ?),
                        message_count = message_count + ?,
                        is_verified_bimi = is_verified_bimi OR ?,
                        is_newsletter = is_newsletter OR ?,
                        list_unsubscribe = COALESCE(?, list_unsubscribe),
                        unsubscribe_url = COALESCE(?, unsubscribe_url),
                        unsubscribe_mailto = COALESCE(?, unsubscribe_mailto),
                        supports_one_click_unsubscribe = supports_one_click_unsubscribe OR ?,
                        list_id = COALESCE(?, list_id),
                        unsubscribed_at = COALESCE(?, unsubscribed_at),
                        updated_at = ?
                    WHERE id = ?;
                    """,
                    arguments: [
                        .optional(sender.displayName),
                        .optional(sender.avatarURL),
                        .optional(sender.avatarMimeType),
                        .optional(sender.avatarImageData),
                        .optional(sender.avatarBlobRef),
                        .optional(sender.avatarSourceKind),
                        .init(sender.firstReceivedAt),
                        .optional(sender.firstMessageID),
                        .optional(sender.firstMessageID),
                        .init(sender.firstReceivedAt),
                        .init(sender.lastReceivedAt),
                        .optional(sender.lastMessageID),
                        .init(sender.lastReceivedAt),
                        .init(countIncrement),
                        .init(sender.isVerifiedBIMI),
                        .init(sender.isNewsletter),
                        .optional(sender.listUnsubscribe),
                        .optional(sender.unsubscribeURL),
                        .optional(sender.unsubscribeMailto),
                        .init(sender.supportsOneClickUnsubscribe),
                        .optional(sender.listID),
                        .optional(sender.unsubscribedAt),
                        .init(sender.updatedAt),
                        .init(existingID)
                    ]
                )
            } else {
                try conn.run(
                    """
                    INSERT INTO senders (
                        id, account_id, email, domain, display_name,
                        avatar_url, avatar_mime_type, avatar_image_data, avatar_blob_ref, avatar_source_kind,
                        first_message_id, first_received_at, last_message_id, last_received_at, message_count,
                        is_verified_bimi, is_newsletter, list_unsubscribe,
                        unsubscribe_url, unsubscribe_mailto, supports_one_click_unsubscribe, list_id, unsubscribed_at,
                        screener_state, category, is_trusted, is_blocked, always_load_images,
                        display_mode_override, notes, metadata_json, created_at, updated_at
                    ) VALUES (?, NULL, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    arguments: [
                        .init(sender.id),
                        .init(sender.email),
                        .init(sender.domain),
                        .optional(sender.displayName),
                        .optional(sender.avatarURL),
                        .optional(sender.avatarMimeType),
                        .optional(sender.avatarImageData),
                        .optional(sender.avatarBlobRef),
                        .optional(sender.avatarSourceKind),
                        .optional(sender.firstMessageID),
                        .init(sender.firstReceivedAt),
                        .optional(sender.lastMessageID),
                        .init(sender.lastReceivedAt),
                        .init(sender.messageCount),
                        .init(sender.isVerifiedBIMI),
                        .init(sender.isNewsletter),
                        .optional(sender.listUnsubscribe),
                        .optional(sender.unsubscribeURL),
                        .optional(sender.unsubscribeMailto),
                        .init(sender.supportsOneClickUnsubscribe),
                        .optional(sender.listID),
                        .optional(sender.unsubscribedAt),
                        .init(sender.screenerState.rawValue),
                        .init(sender.category),
                        .init(sender.isTrusted),
                        .init(sender.isBlocked),
                        .init(sender.alwaysLoadImages),
                        .optional(sender.displayModeOverride),
                        .optional(sender.notes),
                        .init(sender.metadataJSON),
                        .init(sender.createdAt),
                        .init(sender.updatedAt)
                    ]
                )
            }
        }
    }

    public func markSenderUnsubscribed(email: String, accountID: String?, at date: Date = .now) throws {
        let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        if let accountID {
            try conn.run(
                "UPDATE senders SET unsubscribed_at = ?, updated_at = ? WHERE account_id = ? AND email = ?;",
                arguments: [.init(date), .init(date), .init(accountID), .init(normalized)]
            )
        } else {
            try conn.run(
                "UPDATE senders SET unsubscribed_at = ?, updated_at = ? WHERE email = ?;",
                arguments: [.init(date), .init(date), .init(normalized)]
            )
        }
    }

    public func saveSenderAvatar(
        email: String,
        accountID: String?,
        url: String? = nil,
        mimeType: String,
        imageData: Data,
        sourceKind: String
    ) throws {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalizedEmail.isEmpty else { return }

        var blobRef: String?
        var inlineData: Data? = imageData
        if let accountID, imageData.count > 65_536 {
            let stored = try blobStore.writeBlob(data: imageData, accountID: accountID, preferredID: "sender-\(normalizedEmail)")
            blobRef = stored.relativeRef
            inlineData = nil
        }

        if let accountID {
            try conn.run(
                """
                UPDATE senders
                SET avatar_url = COALESCE(?, avatar_url),
                    avatar_mime_type = ?,
                    avatar_image_data = ?,
                    avatar_blob_ref = ?,
                    avatar_source_kind = ?,
                    updated_at = ?
                WHERE account_id = ? AND email = ?;
                """,
                arguments: [
                    .optional(url),
                    .init(mimeType),
                    .optional(inlineData),
                    .optional(blobRef),
                    .init(sourceKind),
                    .init(Date()),
                    .init(accountID),
                    .init(normalizedEmail)
                ]
            )
        } else {
            try conn.run(
                """
                UPDATE senders
                SET avatar_url = COALESCE(?, avatar_url),
                    avatar_mime_type = ?,
                    avatar_image_data = ?,
                    avatar_blob_ref = ?,
                    avatar_source_kind = ?,
                    updated_at = ?
                WHERE email = ?;
                """,
                arguments: [
                    .optional(url),
                    .init(mimeType),
                    .optional(inlineData),
                    .optional(blobRef),
                    .init(sourceKind),
                    .init(Date()),
                    .init(normalizedEmail)
                ]
            )
        }
    }

    public func fetchSender(email: String, accountID: String? = nil) throws -> SenderRecord? {
        let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let accountID {
            if let exact = try conn.queryOne(
                "SELECT * FROM senders WHERE account_id = ? AND email = ?;",
                arguments: [.init(accountID), .init(normalized)],
                map: Self.mapSenderRow
            ) {
                return exact
            }
        }
        return try conn.queryOne(
            "SELECT * FROM senders WHERE email = ? ORDER BY updated_at DESC LIMIT 1;",
            arguments: [.init(normalized)],
            map: Self.mapSenderRow
        )
    }

    public func fetchSenders(accountID: String? = nil, search: String? = nil, limit: Int = 200) throws -> [SenderRecord] {
        var clauses: [String] = []
        var args: [SQLiteValue] = []
        if let accountID {
            clauses.append("(account_id = ? OR account_id IS NULL)")
            args.append(.init(accountID))
        }
        if let search, !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let pat = "%\(search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())%"
            clauses.append("(email LIKE ? OR LOWER(COALESCE(display_name, '')) LIKE ? OR domain LIKE ?)")
            args.append(contentsOf: [.init(pat), .init(pat), .init(pat)])
        }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        args.append(.init(limit))
        return try conn.query(
            "SELECT * FROM senders \(whereClause) ORDER BY last_received_at DESC LIMIT ?;",
            arguments: args,
            map: Self.mapSenderRow
        )
    }

    public func fetchFirstTimeSenders(accountID: String? = nil, since: Date? = nil, limit: Int = 100) throws -> [SenderRecord] {
        var clauses: [String] = []
        var args: [SQLiteValue] = []
        if let accountID {
            clauses.append("account_id = ?")
            args.append(.init(accountID))
        }
        if let since {
            clauses.append("first_received_at >= ?")
            args.append(.init(since))
        }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        args.append(.init(limit))
        return try conn.query(
            "SELECT * FROM senders \(whereClause) ORDER BY first_received_at DESC LIMIT ?;",
            arguments: args,
            map: Self.mapSenderRow
        )
    }

    public func readSenderAvatarData(email: String, accountID: String? = nil) throws -> (mimeType: String, data: Data)? {
        guard let sender = try fetchSender(email: email, accountID: accountID) else { return nil }
        let mime = sender.avatarMimeType ?? "image/png"
        if let data = sender.avatarImageData, !data.isEmpty {
            return (mime, data)
        }
        if let ref = sender.avatarBlobRef {
            return (mime, try blobStore.readBlob(relativeRef: ref))
        }
        return nil
    }

    public func updateSenderPolicy(
        email: String,
        accountID: String?,
        screenerState: ScreenerState? = nil,
        isTrusted: Bool? = nil,
        isBlocked: Bool? = nil,
        alwaysLoadImages: Bool? = nil,
        category: String? = nil,
        displayModeOverride: String? = nil,
        notes: String? = nil
    ) throws {
        let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let existing = try fetchSender(email: normalized, accountID: accountID) else { return }
        try conn.run(
            """
            UPDATE senders
            SET screener_state = ?,
                is_trusted = ?,
                is_blocked = ?,
                always_load_images = ?,
                category = ?,
                display_mode_override = ?,
                notes = ?,
                updated_at = ?
            WHERE id = ?;
            """,
            arguments: [
                .init((screenerState ?? existing.screenerState).rawValue),
                .init(isTrusted ?? existing.isTrusted),
                .init(isBlocked ?? existing.isBlocked),
                .init(alwaysLoadImages ?? existing.alwaysLoadImages),
                .init((category ?? existing.category).lowercased()),
                .optional(displayModeOverride ?? existing.displayModeOverride),
                .optional(notes ?? existing.notes),
                .init(Date()),
                .init(existing.id)
            ]
        )
    }

    /// Atomic account purge (`DAT-05`): revokes MCP grants, expires pending requests, clears FTS5,
    /// cascades all SQLite rows for the account, and deletes attachment/inline blobs from disk.
    public func purgeAccount(id accountID: String) throws {
        let now = Date()
        try conn.transaction {
            // 1. Revoke/prune account from active agent grants
            let grants = try conn.query("SELECT * FROM agent_grants;", map: Self.mapAgentGrantRow)
            for var grant in grants where grant.permittedAccountIDs.contains(accountID) {
                grant.permittedAccountIDs.removeAll { $0 == accountID }
                if grant.permittedAccountIDs.isEmpty {
                    grant.enabled = false
                    grant.revokedAt = grant.revokedAt ?? now
                }
                try conn.run(
                    """
                    UPDATE agent_grants
                    SET permitted_account_ids_json = ?, enabled = ?, revoked_at = ?
                    WHERE id = ?;
                    """,
                    arguments: [
                        .init(Self.encodeJSON(grant.permittedAccountIDs)),
                        .init(grant.enabled),
                        .optional(grant.revokedAt),
                        .init(grant.id)
                    ]
                )
            }

            // 2. Expire pending agent approval requests for this account
            try conn.run(
                """
                UPDATE agent_requests
                SET status = 'expired', resolved_at = ?
                WHERE account_id = ? AND status = 'pending';
                """,
                arguments: [.init(now), .init(accountID)]
            )

            // 3. Remove FTS5 entries
            try conn.run("DELETE FROM messages_fts WHERE account_id = ?;", arguments: [.init(accountID)])

            // 4. Delete account (ON DELETE CASCADE cleans identities, folders, threads, messages,
            //    message_folders, attachments, inline_pictures, drafts, outbox_jobs, sent_drafts,
            //    snoozes, reminders, promises, autopilot_items, sender_categories, muted_threads,
            //    jmap_ids, sync_state, agent_trust_replies, sent_tracking, message_opens,
            //    message_receipts, read_notices, message_reactions, writing_profiles, writing_learned)
            try conn.run("DELETE FROM accounts WHERE id = ?;", arguments: [.init(accountID)])
        }

        // 5. Remove on-disk attachment & inline blobs
        try blobStore.deleteAccountBlobs(accountID: accountID)
    }

    // MARK: - Folders (Mailboxes) & Memberships

    public func upsertFolder(_ folder: FolderRecord) throws {
        if let accountID = folder.accountID {
            try conn.run(
                """
                INSERT INTO folders (
                    id, account_id, provider_id, name, role, parent_id, is_local, is_hidden_from_agents,
                    uid_validity, highest_modseq, sync_cursor, unread_count, total_count, sort_order, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, provider_id) DO UPDATE SET
                    name = excluded.name,
                    role = excluded.role,
                    parent_id = excluded.parent_id,
                    is_local = excluded.is_local,
                    is_hidden_from_agents = excluded.is_hidden_from_agents,
                    uid_validity = COALESCE(excluded.uid_validity, folders.uid_validity),
                    highest_modseq = COALESCE(excluded.highest_modseq, folders.highest_modseq),
                    sync_cursor = COALESCE(excluded.sync_cursor, folders.sync_cursor),
                    sort_order = excluded.sort_order,
                    updated_at = excluded.updated_at;
                """,
                arguments: [
                    .init(folder.id),
                    .init(accountID),
                    .init(folder.providerID),
                    .init(folder.name),
                    .init(folder.role.rawValue),
                    .optional(folder.parentID),
                    .init(folder.isLocal),
                    .init(folder.isHiddenFromAgents),
                    .optional(folder.uidValidity),
                    .optional(folder.highestModseq),
                    .optional(folder.syncCursor),
                    .init(folder.unreadCount),
                    .init(folder.totalCount),
                    .init(folder.sortOrder),
                    .init(folder.updatedAt)
                ]
            )
        } else {
            let existingID = try conn.queryOne(
                "SELECT id FROM folders WHERE account_id IS NULL AND provider_id = ?;",
                arguments: [.init(folder.providerID)]
            ) { try $0.string("id") }

            if let existingID {
                try conn.run(
                    """
                    UPDATE folders
                    SET name = ?, role = ?, parent_id = ?, is_local = 1, is_hidden_from_agents = ?,
                        sort_order = ?, updated_at = ?
                    WHERE id = ?;
                    """,
                    arguments: [
                        .init(folder.name),
                        .init(folder.role.rawValue),
                        .optional(folder.parentID),
                        .init(folder.isHiddenFromAgents),
                        .init(folder.sortOrder),
                        .init(folder.updatedAt),
                        .init(existingID)
                    ]
                )
            } else {
                try conn.run(
                    """
                    INSERT INTO folders (
                        id, account_id, provider_id, name, role, parent_id, is_local, is_hidden_from_agents,
                        uid_validity, highest_modseq, sync_cursor, unread_count, total_count, sort_order, updated_at
                    ) VALUES (?, NULL, ?, ?, ?, ?, 1, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    arguments: [
                        .init(folder.id),
                        .init(folder.providerID),
                        .init(folder.name),
                        .init(folder.role.rawValue),
                        .optional(folder.parentID),
                        .init(folder.isHiddenFromAgents),
                        .optional(folder.uidValidity),
                        .optional(folder.highestModseq),
                        .optional(folder.syncCursor),
                        .init(folder.unreadCount),
                        .init(folder.totalCount),
                        .init(folder.sortOrder),
                        .init(folder.updatedAt)
                    ]
                )
            }
        }
    }

    public func fetchFolders(accountID: String? = nil, includeLocal: Bool = true) throws -> [FolderRecord] {
        var conditions: [String] = []
        var args: [SQLiteValue] = []
        if let accountID {
            if includeLocal {
                conditions.append("(account_id = ? OR account_id IS NULL)")
            } else {
                conditions.append("account_id = ?")
            }
            args.append(.init(accountID))
        } else if !includeLocal {
            conditions.append("is_local = 0")
        }
        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        return try conn.query(
            "SELECT * FROM folders \(whereClause) ORDER BY sort_order ASC, name ASC;",
            arguments: args,
            map: Self.mapFolderRow
        )
    }

    public func fetchFolder(id: String) throws -> FolderRecord? {
        try conn.queryOne("SELECT * FROM folders WHERE id = ?;", arguments: [.init(id)], map: Self.mapFolderRow)
    }

    public func findFolder(accountID: String?, providerID: String) throws -> FolderRecord? {
        if let accountID {
            return try conn.queryOne(
                "SELECT * FROM folders WHERE account_id = ? AND provider_id = ?;",
                arguments: [.init(accountID), .init(providerID)],
                map: Self.mapFolderRow
            )
        }
        return try conn.queryOne(
            "SELECT * FROM folders WHERE account_id IS NULL AND provider_id = ?;",
            arguments: [.init(providerID)],
            map: Self.mapFolderRow
        )
    }

    public func findFolder(accountID: String, role: FolderRole) throws -> FolderRecord? {
        try conn.queryOne(
            "SELECT * FROM folders WHERE account_id = ? AND role = ? ORDER BY sort_order ASC LIMIT 1;",
            arguments: [.init(accountID), .init(role.rawValue)],
            map: Self.mapFolderRow
        )
    }

    public func updateFolderSyncCursor(folderID: String, uidValidity: Int64?, highestModseq: Int64?, syncCursor: String?) throws {
        try conn.run(
            """
            UPDATE folders
            SET uid_validity = COALESCE(?, uid_validity),
                highest_modseq = COALESCE(?, highest_modseq),
                sync_cursor = COALESCE(?, sync_cursor),
                updated_at = ?
            WHERE id = ?;
            """,
            arguments: [.optional(uidValidity), .optional(highestModseq), .optional(syncCursor), .init(Date()), .init(folderID)]
        )
    }

    /// Handles IMAP `UIDVALIDITY` reset (`T04`) by clearing stale UID memberships for the folder
    /// while keeping already-downloaded `messages` intact so re-indexing matches by RFC Message-ID.
    public func resetFolderUIDValidity(folderID: String, newUIDValidity: Int64) throws {
        try conn.transaction {
            try conn.run("DELETE FROM message_folders WHERE folder_id = ?;", arguments: [.init(folderID)])
            try conn.run(
                """
                UPDATE folders
                SET uid_validity = ?, highest_modseq = NULL, sync_cursor = NULL, total_count = 0, unread_count = 0, updated_at = ?
                WHERE id = ?;
                """,
                arguments: [.init(newUIDValidity), .init(Date()), .init(folderID)]
            )
        }
    }

    public func assignMessage(_ messageID: String, toFolder folderID: String, providerUID: Int64? = nil, uidValidity: Int64? = nil, flagsBitmask: Int = 0) throws {
        try conn.transaction {
            try assignMessageInternal(messageID, toFolder: folderID, providerUID: providerUID, uidValidity: uidValidity, flagsBitmask: flagsBitmask)
            try recalculateFolderCounts(folderID)
        }
    }

    private func assignMessageInternal(_ messageID: String, toFolder folderID: String, providerUID: Int64?, uidValidity: Int64?, flagsBitmask: Int) throws {
        try conn.run(
            """
            INSERT INTO message_folders (message_id, folder_id, provider_uid, uid_validity, flags_bitmask, change_version, added_at)
            VALUES (?, ?, ?, ?, ?, 1, ?)
            ON CONFLICT(message_id, folder_id) DO UPDATE SET
                provider_uid = COALESCE(excluded.provider_uid, message_folders.provider_uid),
                uid_validity = COALESCE(excluded.uid_validity, message_folders.uid_validity),
                flags_bitmask = excluded.flags_bitmask,
                change_version = message_folders.change_version + 1;
            """,
            arguments: [.init(messageID), .init(folderID), .optional(providerUID), .optional(uidValidity), .init(flagsBitmask), .init(Date())]
        )
    }

    public func removeMessage(_ messageID: String, fromFolder folderID: String) throws {
        try conn.transaction {
            try conn.run(
                "DELETE FROM message_folders WHERE message_id = ? AND folder_id = ?;",
                arguments: [.init(messageID), .init(folderID)]
            )
            try recalculateFolderCounts(folderID)
        }
    }

    public func moveThread(_ threadID: String, fromFolderID: String?, toFolderID: String) throws {
        try conn.transaction {
            let msgIDs = try conn.query(
                "SELECT id FROM messages WHERE thread_id = ?;",
                arguments: [.init(threadID)]
            ) { try $0.string("id") }

            for msgID in msgIDs {
                if let fromFolderID {
                    try conn.run(
                        "DELETE FROM message_folders WHERE message_id = ? AND folder_id = ?;",
                        arguments: [.init(msgID), .init(fromFolderID)]
                    )
                }
                try assignMessageInternal(msgID, toFolder: toFolderID, providerUID: nil, uidValidity: nil, flagsBitmask: 0)
            }
            if let fromFolderID {
                try recalculateFolderCounts(fromFolderID)
            }
            try recalculateFolderCounts(toFolderID)
        }
    }

    public func fetchFolders(forMessageID messageID: String) throws -> [FolderRecord] {
        try conn.query(
            """
            SELECT f.* FROM folders f
            JOIN message_folders mf ON mf.folder_id = f.id
            WHERE mf.message_id = ?
            ORDER BY f.sort_order ASC, f.name ASC;
            """,
            arguments: [.init(messageID)],
            map: Self.mapFolderRow
        )
    }

    // MARK: - Categories, Inbox Tabs, Tags & Sender Policies

    public func upsertInboxTab(_ tab: InboxTabRecord) throws {
        if let accountID = tab.accountID {
            try conn.run(
                """
                INSERT INTO inbox_tabs (id, account_id, name, slug, query_predicate, sort_order, is_system, enabled, cloud_id, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, slug) DO UPDATE SET
                    name = excluded.name,
                    query_predicate = excluded.query_predicate,
                    sort_order = excluded.sort_order,
                    enabled = excluded.enabled,
                    cloud_id = excluded.cloud_id,
                    updated_at = excluded.updated_at;
                """,
                arguments: [
                    .init(tab.id), .init(accountID), .init(tab.name), .init(tab.slug),
                    .optional(tab.queryPredicate), .init(tab.sortOrder), .init(tab.isSystem),
                    .init(tab.enabled), .optional(tab.cloudID), .init(tab.updatedAt)
                ]
            )
        } else {
            try conn.run(
                """
                INSERT INTO inbox_tabs (id, account_id, name, slug, query_predicate, sort_order, is_system, enabled, cloud_id, updated_at)
                VALUES (?, NULL, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    slug = excluded.slug,
                    query_predicate = excluded.query_predicate,
                    sort_order = excluded.sort_order,
                    enabled = excluded.enabled,
                    cloud_id = excluded.cloud_id,
                    updated_at = excluded.updated_at;
                """,
                arguments: [
                    .init(tab.id), .init(tab.name), .init(tab.slug),
                    .optional(tab.queryPredicate), .init(tab.sortOrder), .init(tab.isSystem),
                    .init(tab.enabled), .optional(tab.cloudID), .init(tab.updatedAt)
                ]
            )
        }
    }

    public func fetchInboxTabs(accountID: String? = nil, enabledOnly: Bool = true) throws -> [InboxTabRecord] {
        var clauses: [String] = []
        var args: [SQLiteValue] = []
        if enabledOnly { clauses.append("enabled = 1") }
        if let accountID {
            clauses.append("(account_id = ? OR account_id IS NULL)")
            args.append(.init(accountID))
        }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        return try conn.query(
            "SELECT * FROM inbox_tabs \(whereClause) ORDER BY sort_order ASC, name ASC;",
            arguments: args,
            map: Self.mapInboxTabRow
        )
    }

    /// Removes a user-defined smart tab (INB-03). System tabs are protected.
    public func deleteInboxTab(id: String) throws {
        try conn.run("DELETE FROM inbox_tabs WHERE id = ? AND is_system = 0;", arguments: [.init(id)])
    }

    public func upsertTag(_ tag: TagRecord) throws {
        if let accountID = tag.accountID {
            try conn.run(
                """
                INSERT INTO tags (id, account_id, name, normalized_name, provider_label_id, color_rgb, icon_name, is_system, sort_order, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, normalized_name) DO UPDATE SET
                    name = excluded.name,
                    provider_label_id = COALESCE(excluded.provider_label_id, tags.provider_label_id),
                    color_rgb = excluded.color_rgb,
                    icon_name = excluded.icon_name,
                    sort_order = excluded.sort_order,
                    updated_at = excluded.updated_at;
                """,
                arguments: [
                    .init(tag.id), .init(accountID), .init(tag.name), .init(tag.normalizedName),
                    .optional(tag.providerLabelID), .init(tag.colorRGB), .optional(tag.iconName),
                    .init(tag.isSystem), .init(tag.sortOrder), .init(tag.createdAt), .init(tag.updatedAt)
                ]
            )
        } else {
            let existingID = try conn.queryOne(
                "SELECT id FROM tags WHERE account_id IS NULL AND normalized_name = ?;",
                arguments: [.init(tag.normalizedName)]
            ) { try $0.string("id") }

            if let existingID {
                try conn.run(
                    """
                    UPDATE tags
                    SET name = ?, provider_label_id = COALESCE(?, provider_label_id),
                        color_rgb = ?, icon_name = ?, sort_order = ?, updated_at = ?
                    WHERE id = ?;
                    """,
                    arguments: [
                        .init(tag.name), .optional(tag.providerLabelID), .init(tag.colorRGB),
                        .optional(tag.iconName), .init(tag.sortOrder), .init(tag.updatedAt), .init(existingID)
                    ]
                )
            } else {
                try conn.run(
                    """
                    INSERT INTO tags (id, account_id, name, normalized_name, provider_label_id, color_rgb, icon_name, is_system, sort_order, created_at, updated_at)
                    VALUES (?, NULL, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    arguments: [
                        .init(tag.id), .init(tag.name), .init(tag.normalizedName),
                        .optional(tag.providerLabelID), .init(tag.colorRGB), .optional(tag.iconName),
                        .init(tag.isSystem), .init(tag.sortOrder), .init(tag.createdAt), .init(tag.updatedAt)
                    ]
                )
            }
        }
    }

    public func fetchTags(accountID: String? = nil) throws -> [TagRecord] {
        if let accountID {
            return try conn.query(
                "SELECT * FROM tags WHERE account_id = ? OR account_id IS NULL ORDER BY sort_order ASC, name ASC;",
                arguments: [.init(accountID)],
                map: Self.mapTagRow
            )
        }
        return try conn.query("SELECT * FROM tags ORDER BY sort_order ASC, name ASC;", map: Self.mapTagRow)
    }

    public func deleteTag(id: String) throws {
        try conn.transaction {
            let threadIDs = try conn.query("SELECT thread_id FROM thread_tags WHERE tag_id = ?;", arguments: [.init(id)]) {
                try $0.string("thread_id")
            }
            let messageIDs = try conn.query("SELECT message_id FROM message_tags WHERE tag_id = ?;", arguments: [.init(id)]) {
                try $0.string("message_id")
            }
            try conn.run("DELETE FROM tags WHERE id = ?;", arguments: [.init(id)])
            for tid in threadIDs { try rebuildFTSIndexForThread(tid) }
            for mid in messageIDs { try rebuildFTSIndex(forMessageID: mid) }
        }
    }

    public func assignTag(_ tagID: String, toThread threadID: String, assignedBy: String = "user") throws {
        try conn.transaction {
            try conn.run(
                """
                INSERT INTO thread_tags (thread_id, tag_id, assigned_by, created_at)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(thread_id, tag_id) DO UPDATE SET assigned_by = excluded.assigned_by;
                """,
                arguments: [.init(threadID), .init(tagID), .init(assignedBy), .init(Date())]
            )
            try rebuildFTSIndexForThread(threadID)
        }
    }

    public func removeTag(_ tagID: String, fromThread threadID: String) throws {
        try conn.transaction {
            try conn.run(
                "DELETE FROM thread_tags WHERE thread_id = ? AND tag_id = ?;",
                arguments: [.init(threadID), .init(tagID)]
            )
            try rebuildFTSIndexForThread(threadID)
        }
    }

    public func fetchTags(forThreadID threadID: String) throws -> [TagRecord] {
        try conn.query(
            """
            SELECT t.* FROM tags t
            JOIN thread_tags tt ON tt.tag_id = t.id
            WHERE tt.thread_id = ?
            ORDER BY t.sort_order ASC, t.name ASC;
            """,
            arguments: [.init(threadID)],
            map: Self.mapTagRow
        )
    }

    public func assignTag(_ tagID: String, toMessage messageID: String, assignedBy: String = "user") throws {
        try conn.transaction {
            try conn.run(
                """
                INSERT INTO message_tags (message_id, tag_id, assigned_by, created_at)
                VALUES (?, ?, ?, ?)
                ON CONFLICT(message_id, tag_id) DO UPDATE SET assigned_by = excluded.assigned_by;
                """,
                arguments: [.init(messageID), .init(tagID), .init(assignedBy), .init(Date())]
            )
            try rebuildFTSIndex(forMessageID: messageID)
        }
    }

    public func removeTag(_ tagID: String, fromMessage messageID: String) throws {
        try conn.transaction {
            try conn.run(
                "DELETE FROM message_tags WHERE message_id = ? AND tag_id = ?;",
                arguments: [.init(messageID), .init(tagID)]
            )
            try rebuildFTSIndex(forMessageID: messageID)
        }
    }

    public func fetchTags(forMessageID messageID: String) throws -> [TagRecord] {
        try conn.query(
            """
            SELECT DISTINCT t.* FROM tags t
            LEFT JOIN message_tags mt ON mt.tag_id = t.id AND mt.message_id = ?
            LEFT JOIN thread_tags tt ON tt.tag_id = t.id AND tt.thread_id = (SELECT thread_id FROM messages WHERE id = ?)
            WHERE mt.message_id IS NOT NULL OR tt.thread_id IS NOT NULL
            ORDER BY t.sort_order ASC, t.name ASC;
            """,
            arguments: [.init(messageID), .init(messageID)],
            map: Self.mapTagRow
        )
    }

    public func upsertSenderPolicy(_ policy: SenderCategoryPolicy) throws {
        if let accountID = policy.accountID {
            try conn.run(
                """
                INSERT INTO sender_categories (
                    id, account_id, address_or_domain, scope, category, screener_state,
                    is_trusted, is_blocked, display_mode_override, always_load_images, user_override, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(account_id, scope, address_or_domain) DO UPDATE SET
                    category = excluded.category,
                    screener_state = excluded.screener_state,
                    is_trusted = excluded.is_trusted,
                    is_blocked = excluded.is_blocked,
                    display_mode_override = excluded.display_mode_override,
                    always_load_images = excluded.always_load_images,
                    user_override = excluded.user_override,
                    updated_at = excluded.updated_at;
                """,
                arguments: [
                    .init(policy.id), .init(accountID), .init(policy.addressOrDomain), .init(policy.scope),
                    .init(policy.category), .init(policy.screenerState.rawValue),
                    .init(policy.isTrusted), .init(policy.isBlocked),
                    .optional(policy.displayModeOverride), .init(policy.alwaysLoadImages),
                    .init(policy.userOverride), .init(policy.updatedAt)
                ]
            )
        } else {
            let existingID = try conn.queryOne(
                "SELECT id FROM sender_categories WHERE account_id IS NULL AND scope = ? AND address_or_domain = ?;",
                arguments: [.init(policy.scope), .init(policy.addressOrDomain)]
            ) { try $0.string("id") }

            if let existingID {
                try conn.run(
                    """
                    UPDATE sender_categories
                    SET category = ?, screener_state = ?, is_trusted = ?, is_blocked = ?,
                        display_mode_override = ?, always_load_images = ?, user_override = ?, updated_at = ?
                    WHERE id = ?;
                    """,
                    arguments: [
                        .init(policy.category), .init(policy.screenerState.rawValue),
                        .init(policy.isTrusted), .init(policy.isBlocked),
                        .optional(policy.displayModeOverride), .init(policy.alwaysLoadImages),
                        .init(policy.userOverride), .init(policy.updatedAt), .init(existingID)
                    ]
                )
            } else {
                try conn.run(
                    """
                    INSERT INTO sender_categories (
                        id, account_id, address_or_domain, scope, category, screener_state,
                        is_trusted, is_blocked, display_mode_override, always_load_images, user_override, updated_at
                    ) VALUES (?, NULL, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    arguments: [
                        .init(policy.id), .init(policy.addressOrDomain), .init(policy.scope),
                        .init(policy.category), .init(policy.screenerState.rawValue),
                        .init(policy.isTrusted), .init(policy.isBlocked),
                        .optional(policy.displayModeOverride), .init(policy.alwaysLoadImages),
                        .init(policy.userOverride), .init(policy.updatedAt)
                    ]
                )
            }
        }
    }

    public func fetchSenderPolicy(address: String, accountID: String?) throws -> SenderCategoryPolicy? {
        let normalized = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let domain = normalized.split(separator: "@").last.map(String.init)
        if let accountID {
            if let exact = try conn.queryOne(
                "SELECT * FROM sender_categories WHERE account_id = ? AND scope = 'address' AND address_or_domain = ?;",
                arguments: [.init(accountID), .init(normalized)],
                map: Self.mapSenderPolicyRow
            ) { return exact }
            if let domain, let domPolicy = try conn.queryOne(
                "SELECT * FROM sender_categories WHERE account_id = ? AND scope = 'domain' AND address_or_domain = ?;",
                arguments: [.init(accountID), .init(domain)],
                map: Self.mapSenderPolicyRow
            ) { return domPolicy }
        }
        if let globalExact = try conn.queryOne(
            "SELECT * FROM sender_categories WHERE account_id IS NULL AND scope = 'address' AND address_or_domain = ?;",
            arguments: [.init(normalized)],
            map: Self.mapSenderPolicyRow
        ) { return globalExact }
        if let domain {
            return try conn.queryOne(
                "SELECT * FROM sender_categories WHERE account_id IS NULL AND scope = 'domain' AND address_or_domain = ?;",
                arguments: [.init(domain)],
                map: Self.mapSenderPolicyRow
            )
        }
        return nil
    }

    public func fetchSenderPolicies(accountID: String? = nil, screenerState: ScreenerState? = nil) throws -> [SenderCategoryPolicy] {
        var clauses: [String] = []
        var args: [SQLiteValue] = []
        if let accountID {
            clauses.append("(account_id = ? OR account_id IS NULL)")
            args.append(.init(accountID))
        }
        if let screenerState {
            clauses.append("screener_state = ?")
            args.append(.init(screenerState.rawValue))
        }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        return try conn.query(
            "SELECT * FROM sender_categories \(whereClause) ORDER BY updated_at DESC;",
            arguments: args,
            map: Self.mapSenderPolicyRow
        )
    }

    // MARK: - Threads, Messages, Attachments & Inline Pictures

    public func upsertThread(_ thread: ThreadRecord, preserveManualCategory: Bool = true) throws {
        try upsertThreadInternal(thread, preserveManualCategory: preserveManualCategory)
    }

    private func upsertThreadInternal(_ thread: ThreadRecord, preserveManualCategory: Bool) throws {
        let existingCategory = preserveManualCategory
            ? try conn.queryOne("SELECT category, category_override FROM threads WHERE id = ?;", arguments: [.init(thread.id)]) { row in
                (category: try row.string("category"), isOverride: try row.bool("category_override"))
            }
            : nil

        let resolvedCategory: String
        let resolvedOverride: Bool
        if let existingCategory, existingCategory.isOverride, !thread.categoryOverride {
            resolvedCategory = existingCategory.category
            resolvedOverride = true
        } else {
            resolvedCategory = thread.category
            resolvedOverride = thread.categoryOverride
        }

        try conn.run(
            """
            INSERT INTO threads (
                id, account_id, provider_thread_id, normalized_subject, participant_summary_json,
                snippet, latest_message_at, message_count, unread_count, is_flagged, is_pinned,
                is_muted, has_attachments, category, category_override, needs_reply,
                waiting_on_them, display_mode_override, is_local, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                provider_thread_id = COALESCE(excluded.provider_thread_id, threads.provider_thread_id),
                normalized_subject = excluded.normalized_subject,
                participant_summary_json = excluded.participant_summary_json,
                snippet = excluded.snippet,
                latest_message_at = MAX(threads.latest_message_at, excluded.latest_message_at),
                is_muted = threads.is_muted OR excluded.is_muted,
                category = excluded.category,
                category_override = excluded.category_override,
                display_mode_override = COALESCE(threads.display_mode_override, excluded.display_mode_override),
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .init(thread.id),
                .init(thread.accountID),
                .optional(thread.providerThreadID),
                .init(thread.normalizedSubject),
                .init(Self.encodeJSON(thread.participantSummary)),
                .init(thread.snippet),
                .init(thread.latestMessageAt),
                .init(thread.messageCount),
                .init(thread.unreadCount),
                .init(thread.isFlagged),
                .init(thread.isPinned),
                .init(thread.isMuted),
                .init(thread.hasAttachments),
                .init(resolvedCategory),
                .init(resolvedOverride),
                .init(thread.needsReply),
                .init(thread.waitingOnThem),
                .optional(thread.displayModeOverride),
                .init(thread.isLocal),
                .init(thread.updatedAt)
            ]
        )
    }

    /// Stores a message together with its thread (creating one if needed), folder memberships,
    /// attachments, inline pictures, known sender addresses, and FTS5 index in one transaction.
    public func saveMessage(
        _ message: MessageRecord,
        threadCategory: String = "primary",
        providerThreadID: String? = nil,
        folderMemberships: [(folderID: String, providerUID: Int64?, uidValidity: Int64?, flagsBitmask: Int)] = [],
        attachments: [(record: AttachmentRecord, data: Data?)] = [],
        inlinePictures: [InlinePictureRecord] = []
    ) throws {
        try conn.transaction {
            try saveMessageInternal(
                message,
                threadCategory: threadCategory,
                providerThreadID: providerThreadID,
                folderMemberships: folderMemberships,
                attachments: attachments,
                inlinePictures: inlinePictures
            )
        }
    }

    /// Saves a batch of messages and updates sender metadata + fetches affected senders/tags in one transaction.
    public func saveMessagesBatch(_ items: [PersistedMessageBatchItem]) throws -> (senders: [SenderRecord], tagsByThreadID: [String: [TagRecord]]) {
        guard !items.isEmpty else { return ([], [:]) }
        return try conn.transaction {
            var threadIDs: [String] = []
            var seenThreads = Set<String>()
            var senderKeys: [(accountID: String, email: String)] = []
            var seenSenders = Set<String>()

            for item in items {
                try saveMessageInternal(
                    item.message,
                    threadCategory: item.threadCategory,
                    providerThreadID: nil,
                    folderMemberships: item.folderMemberships,
                    attachments: item.attachments,
                    inlinePictures: item.inlinePictures
                )
                try recordSenderFromMessage(
                    item.message,
                    isNewMessage: false,
                    avatarURL: item.senderAvatarURL,
                    avatarMimeType: item.senderAvatarMimeType,
                    avatarImageData: item.senderAvatarData,
                    avatarSourceKind: item.senderAvatarSourceKind,
                    isVerifiedBIMI: item.isVerifiedBIMI,
                    unsubscribeURL: item.unsubscribeURL,
                    unsubscribeMailto: item.unsubscribeMailto,
                    supportsOneClickUnsubscribe: item.supportsOneClickUnsubscribe,
                    listID: item.listID,
                    category: item.threadCategory
                )
                if seenThreads.insert(item.message.threadID).inserted {
                    threadIDs.append(item.message.threadID)
                }
                let senderKey = "\(item.message.accountID)|\(item.message.fromAddress.lowercased())"
                if !item.message.fromAddress.isEmpty && seenSenders.insert(senderKey).inserted {
                    senderKeys.append((item.message.accountID, item.message.fromAddress.lowercased()))
                }
            }

            var updatedSenders: [SenderRecord] = []
            updatedSenders.reserveCapacity(senderKeys.count)
            for (accountID, email) in senderKeys {
                if let sender = try fetchSender(email: email, accountID: accountID) {
                    updatedSenders.append(sender)
                }
            }
            let tagsByThread = try fetchTagsByThreadIDs(threadIDs)
            return (updatedSenders, tagsByThread)
        }
    }

    private func saveMessageInternal(
        _ message: MessageRecord,
        threadCategory: String,
        providerThreadID: String?,
        folderMemberships: [(folderID: String, providerUID: Int64?, uidValidity: Int64?, flagsBitmask: Int)],
        attachments: [(record: AttachmentRecord, data: Data?)],
        inlinePictures: [InlinePictureRecord]
    ) throws {
            let existingMessageExists = (try conn.queryOne(
                "SELECT 1 AS ok FROM messages WHERE id = ?;",
                arguments: [.init(message.id)]
            ) { _ in true }) ?? false

            let threadExists = try conn.queryOne(
                "SELECT 1 AS ok FROM threads WHERE id = ?;",
                arguments: [.init(message.threadID)]
            ) { _ in true } ?? false

            if !threadExists {
                let normalizedSubject = Self.normalizeSubject(message.subject)
                let thread = ThreadRecord(
                    id: message.threadID,
                    accountID: message.accountID,
                    providerThreadID: providerThreadID,
                    normalizedSubject: normalizedSubject,
                    participantSummary: [message.senderParticipant],
                    snippet: message.snippet,
                    latestMessageAt: message.receivedAt,
                    messageCount: 1,
                    unreadCount: message.isUnread ? 1 : 0,
                    isFlagged: message.isFlagged,
                    hasAttachments: message.hasAttachments || !attachments.isEmpty,
                    category: threadCategory,
                    isLocal: message.isLocal
                )
                try upsertThreadInternal(thread, preserveManualCategory: true)
            }

            let hasAttachmentsFlag = message.hasAttachments || !attachments.isEmpty
            try conn.run(
                """
                INSERT INTO messages (
                    id, account_id, thread_id, provider_message_id, internet_message_id, in_reply_to,
                    references_json, from_name, from_address, reply_to_json, to_json, cc_json, bcc_json,
                    subject, snippet, text_body, html_body_sanitized, raw_headers_json, raw_source_blob_ref,
                    auth_results_json, list_unsubscribe, is_from_me, is_unread, is_flagged, is_draft,
                    is_subscription, is_local, is_body_downloaded, has_attachments, byte_size, sent_at, received_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    provider_message_id = COALESCE(excluded.provider_message_id, messages.provider_message_id),
                    internet_message_id = COALESCE(excluded.internet_message_id, messages.internet_message_id),
                    subject = excluded.subject,
                    snippet = CASE
                        WHEN excluded.is_body_downloaded = 1 OR messages.is_body_downloaded = 0 OR messages.snippet = ''
                        THEN excluded.snippet ELSE messages.snippet
                    END,
                    text_body = CASE
                        WHEN excluded.is_body_downloaded = 1 THEN excluded.text_body
                        WHEN messages.is_body_downloaded = 1 THEN messages.text_body
                        ELSE COALESCE(excluded.text_body, messages.text_body)
                    END,
                    html_body_sanitized = CASE
                        WHEN excluded.is_body_downloaded = 1 THEN excluded.html_body_sanitized
                        WHEN messages.is_body_downloaded = 1 THEN messages.html_body_sanitized
                        ELSE COALESCE(excluded.html_body_sanitized, messages.html_body_sanitized)
                    END,
                    raw_headers_json = CASE
                        WHEN excluded.is_body_downloaded = 1 OR messages.is_body_downloaded = 0 THEN excluded.raw_headers_json
                        ELSE messages.raw_headers_json
                    END,
                    auth_results_json = COALESCE(excluded.auth_results_json, messages.auth_results_json),
                    list_unsubscribe = COALESCE(excluded.list_unsubscribe, messages.list_unsubscribe),
                    is_unread = excluded.is_unread,
                    is_flagged = excluded.is_flagged,
                    is_subscription = messages.is_subscription OR excluded.is_subscription,
                    is_body_downloaded = messages.is_body_downloaded OR excluded.is_body_downloaded,
                    has_attachments = messages.has_attachments OR excluded.has_attachments,
                    byte_size = CASE
                        WHEN excluded.is_body_downloaded = 1 THEN excluded.byte_size
                        ELSE MAX(messages.byte_size, excluded.byte_size)
                    END,
                    updated_at = excluded.updated_at;
                """,
                arguments: [
                    .init(message.id),
                    .init(message.accountID),
                    .init(message.threadID),
                    .optional(message.providerMessageID),
                    .optional(message.internetMessageID),
                    .optional(message.inReplyTo),
                    .init(Self.encodeJSON(message.references)),
                    .optional(message.fromName),
                    .init(message.fromAddress),
                    .init(Self.encodeJSON(message.replyTo)),
                    .init(Self.encodeJSON(message.to)),
                    .init(Self.encodeJSON(message.cc)),
                    .init(Self.encodeJSON(message.bcc)),
                    .init(message.subject),
                    .init(message.snippet),
                    .optional(message.textBody),
                    .optional(message.htmlBodySanitized),
                    .init(Self.encodeJSON(message.rawHeaders)),
                    .optional(message.rawSourceBlobRef),
                    .optional(message.authResults.map { Self.encodeJSON($0, fallback: "{}") }),
                    .optional(message.listUnsubscribe),
                    .init(message.isFromMe),
                    .init(message.isUnread),
                    .init(message.isFlagged),
                    .init(message.isDraft),
                    .init(message.isSubscription),
                    .init(message.isLocal),
                    .init(message.isBodyDownloaded),
                    .init(hasAttachmentsFlag),
                    .init(message.byteSize),
                    .optional(message.sentAt),
                    .init(message.receivedAt),
                    .init(message.updatedAt)
                ]
            )

            for membership in folderMemberships {
                try assignMessageInternal(
                    message.id,
                    toFolder: membership.folderID,
                    providerUID: membership.providerUID,
                    uidValidity: membership.uidValidity,
                    flagsBitmask: membership.flagsBitmask
                )
            }

            for item in attachments {
                var record = item.record
                record.messageID = message.id
                if let data = item.data, record.localBlobRef == nil {
                    let stored = try blobStore.writeBlob(data: data, accountID: message.accountID, preferredID: record.id)
                    record.localBlobRef = stored.relativeRef
                    record.sha256 = stored.sha256
                    record.byteSize = data.count
                    record.downloadStatus = "ready"
                }
                try upsertAttachmentInternal(record)
            }

            for var picture in inlinePictures {
                picture.messageID = message.id
                picture.accountID = message.accountID
                if let data = picture.blobData, picture.localBlobRef == nil {
                    let stored = try blobStore.writeBlob(data: data, accountID: message.accountID, preferredID: picture.id)
                    picture.localBlobRef = stored.relativeRef
                    picture.sha256 = stored.sha256
                    picture.byteSize = data.count
                }
                try upsertInlinePictureInternal(picture)
            }

            if !message.fromAddress.isEmpty {
                try upsertAddressInternal(
                    AddressRecord(
                        accountID: message.accountID,
                        normalizedAddress: message.fromAddress,
                        displayName: message.fromName,
                        source: "message",
                        lastSeenAt: message.receivedAt
                    )
                )
                try recordSenderFromMessage(
                    message,
                    isNewMessage: !existingMessageExists,
                    category: threadCategory
                )
            }

            try recalculateThread(message.threadID)
            for membership in folderMemberships {
                try recalculateFolderCounts(membership.folderID)
            }
            try rebuildFTSIndex(forMessageID: message.id)
    }

    private func upsertAttachmentInternal(_ attachment: AttachmentRecord) throws {
        try conn.run(
            """
            INSERT INTO attachments (
                id, message_id, draft_id, filename, mime_type, byte_size,
                content_id, is_inline, sha256, local_blob_ref, download_status
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                filename = excluded.filename,
                mime_type = excluded.mime_type,
                byte_size = excluded.byte_size,
                content_id = excluded.content_id,
                is_inline = excluded.is_inline,
                sha256 = COALESCE(excluded.sha256, attachments.sha256),
                local_blob_ref = COALESCE(excluded.local_blob_ref, attachments.local_blob_ref),
                download_status = excluded.download_status;
            """,
            arguments: [
                .init(attachment.id),
                .optional(attachment.messageID),
                .optional(attachment.draftID),
                .init(attachment.filename),
                .init(attachment.mimeType),
                .init(attachment.byteSize),
                .optional(attachment.contentID),
                .init(attachment.isInline),
                .optional(attachment.sha256),
                .optional(attachment.localBlobRef),
                .init(attachment.downloadStatus)
            ]
        )
    }

    private func upsertInlinePictureInternal(_ picture: InlinePictureRecord) throws {
        try conn.run(
            """
            INSERT INTO inline_pictures (
                id, account_id, message_id, content_id, mime_type, byte_size, sha256, blob_data, local_blob_ref, created_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(message_id, content_id) DO UPDATE SET
                mime_type = excluded.mime_type,
                byte_size = excluded.byte_size,
                sha256 = excluded.sha256,
                blob_data = COALESCE(excluded.blob_data, inline_pictures.blob_data),
                local_blob_ref = COALESCE(excluded.local_blob_ref, inline_pictures.local_blob_ref);
            """,
            arguments: [
                .init(picture.id),
                .init(picture.accountID),
                .init(picture.messageID),
                .init(picture.contentID),
                .init(picture.mimeType),
                .init(picture.byteSize),
                .init(picture.sha256),
                .optional(picture.blobData),
                .optional(picture.localBlobRef),
                .init(picture.createdAt)
            ]
        )
    }

    public func fetchThreads(filter: ThreadListFilter = ThreadListFilter()) throws -> [ThreadRecord] {
        var clauses: [String] = []
        var args: [SQLiteValue] = []

        if let accountIDs = filter.accountIDs {
            if accountIDs.isEmpty { return [] }
            let placeholders = accountIDs.map { _ in "?" }.joined(separator: ", ")
            clauses.append("t.account_id IN (\(placeholders))")
            args.append(contentsOf: accountIDs.map(SQLiteValue.init))
        }
        if let folderID = filter.folderID {
            clauses.append("""
                EXISTS (
                    SELECT 1 FROM messages m
                    JOIN message_folders mf ON mf.message_id = m.id
                    WHERE m.thread_id = t.id AND mf.folder_id = ?
                )
                """)
            args.append(.init(folderID))
        }
        if let folderRole = filter.folderRole {
            clauses.append("""
                EXISTS (
                    SELECT 1 FROM messages m
                    JOIN message_folders mf ON mf.message_id = m.id
                    JOIN folders f ON f.id = mf.folder_id
                    WHERE m.thread_id = t.id AND f.role = ?
                )
                """)
            args.append(.init(folderRole.rawValue))
        }
        if filter.excludeSpamAndTrash && filter.folderRole != .spam && filter.folderRole != .trash {
            clauses.append("""
                NOT EXISTS (
                    SELECT 1 FROM messages m
                    JOIN message_folders mf ON mf.message_id = m.id
                    JOIN folders f ON f.id = mf.folder_id
                    WHERE m.thread_id = t.id AND f.role IN ('spam', 'trash')
                )
                """)
        }
        if let category = filter.category {
            clauses.append("LOWER(t.category) = ?")
            args.append(.init(category.lowercased()))
        }
        if let tagID = filter.tagID {
            clauses.append("""
                (
                    EXISTS (SELECT 1 FROM thread_tags tt WHERE tt.thread_id = t.id AND tt.tag_id = ?)
                    OR EXISTS (
                        SELECT 1 FROM messages m
                        JOIN message_tags mt ON mt.message_id = m.id
                        WHERE m.thread_id = t.id AND mt.tag_id = ?
                    )
                )
                """)
            args.append(.init(tagID))
            args.append(.init(tagID))
        }
        if filter.onlyUnread { clauses.append("t.unread_count > 0") }
        if filter.onlyFlagged { clauses.append("t.is_flagged = 1") }
        if filter.onlyNeedsReply { clauses.append("t.needs_reply = 1") }
        if filter.onlyWaitingOnThem { clauses.append("t.waiting_on_them = 1") }
        if !filter.includeMuted { clauses.append("t.is_muted = 0") }

        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
            SELECT t.* FROM threads t
            \(whereClause)
            ORDER BY t.is_pinned DESC, t.latest_message_at DESC
            LIMIT ? OFFSET ?;
            """
        args.append(.init(filter.limit))
        args.append(.init(filter.offset))
        return try conn.query(sql, arguments: args, map: Self.mapThreadRow)
    }

    /// Fetches threads along with their latest message, attachments, and tags in a single batched actor call.
    public func fetchThreadListSnapshots(filter: ThreadListFilter = ThreadListFilter()) throws -> [ThreadListSnapshot] {
        let threads = try fetchThreads(filter: filter)
        guard !threads.isEmpty else { return [] }

        let threadIDs = threads.map(\.id)
        let threadPlaceholders = threadIDs.map { _ in "?" }.joined(separator: ", ")
        let threadArgs = threadIDs.map(SQLiteValue.init)

        let latestMessages = try conn.query(
            """
            SELECT * FROM (
                SELECT m.*, ROW_NUMBER() OVER (PARTITION BY m.thread_id ORDER BY m.received_at DESC) AS rn
                FROM messages m
                WHERE m.thread_id IN (\(threadPlaceholders))
            ) WHERE rn = 1;
            """,
            arguments: threadArgs,
            map: Self.mapMessageRow
        )
        let messageByThreadID = Dictionary(uniqueKeysWithValues: latestMessages.map { ($0.threadID, $0) })

        let attachmentMessageIDs = latestMessages.filter(\.hasAttachments).map(\.id)
        var attachmentsByMessageID: [String: [AttachmentRecord]] = [:]
        if !attachmentMessageIDs.isEmpty {
            let msgPlaceholders = attachmentMessageIDs.map { _ in "?" }.joined(separator: ", ")
            let allAttachments = try conn.query(
                "SELECT * FROM attachments WHERE message_id IN (\(msgPlaceholders));",
                arguments: attachmentMessageIDs.map(SQLiteValue.init),
                map: Self.mapAttachmentRow
            )
            for att in allAttachments {
                if let mid = att.messageID {
                    attachmentsByMessageID[mid, default: []].append(att)
                }
            }
        }

        let tagsByThreadID = try fetchTagsByThreadIDs(threadIDs)

        var snapshots: [ThreadListSnapshot] = []
        snapshots.reserveCapacity(threads.count)
        for thread in threads {
            guard let latest = messageByThreadID[thread.id] else { continue }
            snapshots.append(
                ThreadListSnapshot(
                    thread: thread,
                    latestMessage: latest,
                    attachments: attachmentsByMessageID[latest.id] ?? [],
                    tags: tagsByThreadID[thread.id] ?? []
                )
            )
        }
        return snapshots
    }

    private func fetchTagsByThreadIDs(_ threadIDs: [String]) throws -> [String: [TagRecord]] {
        guard !threadIDs.isEmpty else { return [:] }
        let placeholders = threadIDs.map { _ in "?" }.joined(separator: ", ")
        let rows = try conn.query(
            """
            SELECT tt.thread_id AS joined_thread_id, t.*
            FROM tags t
            JOIN thread_tags tt ON tt.tag_id = t.id
            WHERE tt.thread_id IN (\(placeholders))
            ORDER BY t.sort_order ASC, t.name ASC;
            """,
            arguments: threadIDs.map(SQLiteValue.init)
        ) { row in
            (try row.string("joined_thread_id"), try Self.mapTagRow(row))
        }
        var grouped: [String: [TagRecord]] = [:]
        for (threadID, tag) in rows {
            grouped[threadID, default: []].append(tag)
        }
        return grouped
    }

    public func fetchThread(id: String) throws -> ThreadRecord? {
        try conn.queryOne("SELECT * FROM threads WHERE id = ?;", arguments: [.init(id)], map: Self.mapThreadRow)
    }

    public func fetchMessages(threadID: String) throws -> [MessageRecord] {
        try conn.query(
            "SELECT * FROM messages WHERE thread_id = ? ORDER BY received_at ASC;",
            arguments: [.init(threadID)],
            map: Self.mapMessageRow
        )
    }

    public func fetchMessage(id: String) throws -> MessageRecord? {
        try conn.queryOne("SELECT * FROM messages WHERE id = ?;", arguments: [.init(id)], map: Self.mapMessageRow)
    }

    /// All messages of the thread containing `messageID`, oldest first —
    /// the viewer's grouped-thread source (RD-01).
    public func fetchThreadMessages(containingMessageID messageID: String) throws -> [MessageRecord] {
        let threadID: String? = try conn.queryOne(
            "SELECT thread_id FROM messages WHERE id = ?;",
            arguments: [.init(messageID)]
        ) { row in try row.string("thread_id") }
        guard let threadID else {
            return []
        }
        return try fetchMessages(threadID: threadID)
    }

    // MARK: - Thread Assignment (RD-01)

    /// Threading indexes for one account, feeding `ThreadAssigner` so inbound
    /// messages adopt threads persisted by earlier sync batches.
    /// Message-ID keys are angle-bracket-stripped; subject keys are lowercased
    /// normalized subjects (the `threads.normalized_subject` column keeps case).
    public func fetchThreadingIndexes(accountID: String) throws -> ThreadAssigner.PriorIndexes {
        let messageLinks = try conn.query(
            """
            SELECT internet_message_id, thread_id FROM messages
            WHERE account_id = ? AND internet_message_id IS NOT NULL AND internet_message_id != '';
            """,
            arguments: [.init(accountID)]
        ) { row in
            (internetMessageID: try row.string("internet_message_id"), threadID: try row.string("thread_id"))
        }
        var threadByMessageID: [String: String] = [:]
        for link in messageLinks {
            threadByMessageID["\(accountID)|\(link.internetMessageID)"] = link.threadID
        }

        let subjectLinks = try conn.query(
            "SELECT id, normalized_subject FROM threads WHERE account_id = ?;",
            arguments: [.init(accountID)]
        ) { row in
            (threadID: try row.string("id"), normalizedSubject: try row.string("normalized_subject"))
        }
        var threadByNormalizedSubject: [String: String] = [:]
        for link in subjectLinks {
            threadByNormalizedSubject["\(accountID)|\(link.normalizedSubject.lowercased())"] = link.threadID
        }

        return ThreadAssigner.PriorIndexes(
            threadByMessageID: threadByMessageID,
            threadByNormalizedSubject: threadByNormalizedSubject
        )
    }

    /// Moves every message of one thread onto another thread and refreshes the
    /// aggregates of both, so a late-arriving parent can absorb its reply.
    public func reassignThread(from fromThreadID: String, to toThreadID: String) throws {
        guard fromThreadID != toThreadID else { return }
        let movedCount = try conn.queryOne(
            "SELECT COUNT(*) AS n FROM messages WHERE thread_id = ?;",
            arguments: [.init(fromThreadID)]
        ) { try $0.int("n") } ?? 0
        guard movedCount > 0 else { return }
        try conn.run("UPDATE messages SET thread_id = ? WHERE thread_id = ?;", arguments: [.init(toThreadID), .init(fromThreadID)])
        try conn.run("DELETE FROM threads WHERE id = ?;", arguments: [.init(fromThreadID)])
        try recalculateThread(toThreadID)
    }

    /// Repairs chain inversions where a reply was persisted before its parent
    /// (RD-01): moves the orphan reply's thread onto the parent's thread.
    /// Bounded loop — each pass merges at least one thread.
    public func reconcileThreadChains(accountID: String) throws {
        for _ in 0..<50 {
            let pair = try conn.queryOne(
                """
                SELECT child.thread_id AS child_thread, parent.thread_id AS parent_thread
                FROM messages child
                JOIN messages parent ON parent.account_id = child.account_id
                    AND parent.internet_message_id = child.in_reply_to
                WHERE child.account_id = ? AND child.in_reply_to IS NOT NULL
                  AND child.thread_id != parent.thread_id
                LIMIT 1;
                """,
                arguments: [.init(accountID)]
            ) { (childThread: try $0.string("child_thread"), parentThread: try $0.string("parent_thread")) }
            guard let pair else { break }
            try reassignThread(from: pair.childThread, to: pair.parentThread)
        }
    }

    public func fetchAttachments(messageID: String) throws -> [AttachmentRecord] {
        try conn.query("SELECT * FROM attachments WHERE message_id = ?;", arguments: [.init(messageID)], map: Self.mapAttachmentRow)
    }

    public func fetchInlinePictures(messageID: String) throws -> [InlinePictureRecord] {
        try conn.query("SELECT * FROM inline_pictures WHERE message_id = ?;", arguments: [.init(messageID)], map: Self.mapInlinePictureRow)
    }

    public func readAttachmentData(attachmentID: String) throws -> Data? {
        guard let record = try conn.queryOne(
            "SELECT * FROM attachments WHERE id = ?;",
            arguments: [.init(attachmentID)],
            map: Self.mapAttachmentRow
        ), let ref = record.localBlobRef else {
            return nil
        }
        return try blobStore.readBlob(relativeRef: ref)
    }

    public func readInlinePictureData(messageID: String, contentID: String) throws -> (mimeType: String, data: Data)? {
        guard let pic = try conn.queryOne(
            "SELECT * FROM inline_pictures WHERE message_id = ? AND content_id = ?;",
            arguments: [.init(messageID), .init(contentID)],
            map: Self.mapInlinePictureRow
        ) else {
            return nil
        }
        if let blobData = pic.blobData {
            return (pic.mimeType, blobData)
        }
        if let ref = pic.localBlobRef {
            return (pic.mimeType, try blobStore.readBlob(relativeRef: ref))
        }
        return nil
    }

    // MARK: - Thread & Message State Mutations

    public func setThreadUnread(threadID: String, unread: Bool) throws {
        try conn.transaction {
            try conn.run(
                "UPDATE messages SET is_unread = ?, updated_at = ? WHERE thread_id = ?;",
                arguments: [.init(unread), .init(Date()), .init(threadID)]
            )
            try recalculateThread(threadID)
            let folderIDs = try conn.query(
                """
                SELECT DISTINCT mf.folder_id FROM message_folders mf
                JOIN messages m ON m.id = mf.message_id
                WHERE m.thread_id = ?;
                """,
                arguments: [.init(threadID)]
            ) { try $0.string("folder_id") }
            for fid in folderIDs {
                try recalculateFolderCounts(fid)
            }
        }
    }

    public func setThreadFlagged(threadID: String, flagged: Bool) throws {
        try conn.transaction {
            try conn.run(
                "UPDATE messages SET is_flagged = ?, updated_at = ? WHERE thread_id = ?;",
                arguments: [.init(flagged), .init(Date()), .init(threadID)]
            )
            try conn.run(
                "UPDATE threads SET is_flagged = ?, updated_at = ? WHERE id = ?;",
                arguments: [.init(flagged), .init(Date()), .init(threadID)]
            )
        }
    }

    public func setThreadPinned(threadID: String, pinned: Bool) throws {
        try conn.run(
            "UPDATE threads SET is_pinned = ?, updated_at = ? WHERE id = ?;",
            arguments: [.init(pinned), .init(Date()), .init(threadID)]
        )
    }

    public func setThreadNeedsReply(threadID: String, needsReply: Bool) throws {
        try conn.run(
            "UPDATE threads SET needs_reply = ?, updated_at = ? WHERE id = ?;",
            arguments: [.init(needsReply), .init(Date()), .init(threadID)]
        )
    }

    public func setThreadWaitingOnThem(threadID: String, waiting: Bool) throws {
        try conn.run(
            "UPDATE threads SET waiting_on_them = ?, updated_at = ? WHERE id = ?;",
            arguments: [.init(waiting), .init(Date()), .init(threadID)]
        )
    }

    public func setThreadCategory(threadID: String, category: String, isManualOverride: Bool) throws {
        try conn.run(
            """
            UPDATE threads
            SET category = ?,
                category_override = CASE WHEN ? = 1 THEN 1 ELSE category_override END,
                updated_at = ?
            WHERE id = ? AND (? = 1 OR category_override = 0);
            """,
            arguments: [
                .init(category.lowercased()),
                .init(isManualOverride),
                .init(Date()),
                .init(threadID),
                .init(isManualOverride)
            ]
        )
    }

    public func setThreadMuted(threadID: String, accountID: String, muted: Bool, reason: String? = nil) throws {
        try conn.transaction {
            try conn.run(
                "UPDATE threads SET is_muted = ?, updated_at = ? WHERE id = ?;",
                arguments: [.init(muted), .init(Date()), .init(threadID)]
            )
            if muted {
                try conn.run(
                    """
                    INSERT INTO muted_threads (thread_id, account_id, muted_at, reason)
                    VALUES (?, ?, ?, ?)
                    ON CONFLICT(thread_id) DO UPDATE SET muted_at = excluded.muted_at, reason = excluded.reason;
                    """,
                    arguments: [.init(threadID), .init(accountID), .init(Date()), .optional(reason)]
                )
            } else {
                try conn.run("DELETE FROM muted_threads WHERE thread_id = ?;", arguments: [.init(threadID)])
            }
        }
    }

    // MARK: - FTS5 Search

    public func searchMessages(query: MailSearchQuery) throws -> [SearchMatch] {
        var clauses: [String] = []
        var args: [SQLiteValue] = []
        let trimmedText = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let ftsMatchExpression = Self.buildFTSMatchExpression(from: trimmedText)

        var fromClause = "FROM messages m JOIN threads t ON t.id = m.thread_id"
        var orderBy = "m.received_at DESC"
        var selectSnippet = "m.snippet AS match_snippet"

        if let ftsExpr = ftsMatchExpression {
            fromClause = "FROM messages_fts fts JOIN messages m ON m.id = fts.message_id JOIN threads t ON t.id = m.thread_id"
            clauses.append("messages_fts MATCH ?")
            args.append(.init(ftsExpr))
            selectSnippet = "snippet(messages_fts, 5, '[', ']', '…', 18) AS match_snippet"
            orderBy = "bm25(messages_fts), m.received_at DESC"
        }

        if let accountIDs = query.accountIDs {
            if accountIDs.isEmpty { return [] }
            let placeholders = accountIDs.map { _ in "?" }.joined(separator: ", ")
            clauses.append("m.account_id IN (\(placeholders))")
            args.append(contentsOf: accountIDs.map(SQLiteValue.init))
        }
        if let folderID = query.folderID {
            clauses.append("EXISTS (SELECT 1 FROM message_folders mf WHERE mf.message_id = m.id AND mf.folder_id = ?)")
            args.append(.init(folderID))
        }
        if let folderRole = query.folderRole {
            clauses.append("""
                EXISTS (
                    SELECT 1 FROM message_folders mf
                    JOIN folders f ON f.id = mf.folder_id
                    WHERE mf.message_id = m.id AND f.role = ?
                )
                """)
            args.append(.init(folderRole.rawValue))
        }
        if query.excludeSpamAndTrash && query.folderRole != .spam && query.folderRole != .trash {
            clauses.append("""
                NOT EXISTS (
                    SELECT 1 FROM message_folders mf
                    JOIN folders f ON f.id = mf.folder_id
                    WHERE mf.message_id = m.id AND f.role IN ('spam', 'trash')
                )
                """)
        }
        if let category = query.category {
            clauses.append("LOWER(t.category) = ?")
            args.append(.init(category.lowercased()))
        }
        if let tagIDs = query.tagIDs, !tagIDs.isEmpty {
            let placeholders = tagIDs.map { _ in "?" }.joined(separator: ", ")
            clauses.append("""
                (
                    EXISTS (SELECT 1 FROM message_tags mt WHERE mt.message_id = m.id AND mt.tag_id IN (\(placeholders)))
                    OR EXISTS (SELECT 1 FROM thread_tags tt WHERE tt.thread_id = m.thread_id AND tt.tag_id IN (\(placeholders)))
                )
                """)
            args.append(contentsOf: tagIDs.map(SQLiteValue.init))
            args.append(contentsOf: tagIDs.map(SQLiteValue.init))
        }
        if let from = query.from, !from.isEmpty {
            clauses.append("(LOWER(m.from_address) LIKE ? OR LOWER(COALESCE(m.from_name, '')) LIKE ?)")
            let pat = "%\(from.lowercased())%"
            args.append(.init(pat))
            args.append(.init(pat))
        }
        if let to = query.to, !to.isEmpty {
            clauses.append("(LOWER(m.to_json) LIKE ? OR LOWER(m.cc_json) LIKE ?)")
            let pat = "%\(to.lowercased())%"
            args.append(.init(pat))
            args.append(.init(pat))
        }
        if let subject = query.subject, !subject.isEmpty {
            clauses.append("LOWER(m.subject) LIKE ?")
            args.append(.init("%\(subject.lowercased())%"))
        }
        if let isUnread = query.isUnread {
            clauses.append("m.is_unread = ?")
            args.append(.init(isUnread))
        }
        if let isFlagged = query.isFlagged {
            clauses.append("m.is_flagged = ?")
            args.append(.init(isFlagged))
        }
        if let hasAttachment = query.hasAttachment {
            clauses.append("m.has_attachments = ?")
            args.append(.init(hasAttachment))
        }
        if let after = query.after {
            clauses.append("m.received_at >= ?")
            args.append(.init(after))
        }
        if let before = query.before {
            clauses.append("m.received_at <= ?")
            args.append(.init(before))
        }

        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
            SELECT m.*, \(selectSnippet)
            \(fromClause)
            \(whereClause)
            ORDER BY \(orderBy)
            LIMIT ?;
            """
        args.append(.init(query.limit))

        let rows = try conn.query(sql, arguments: args) { row -> (MessageRecord, String) in
            let msg = try Self.mapMessageRow(row)
            let snip = try row.optionalString("match_snippet") ?? msg.snippet
            return (msg, snip)
        }

        return try rows.map { msg, snip in
            let tags = try fetchTags(forMessageID: msg.id)
            let folderIDs = try conn.query(
                "SELECT folder_id FROM message_folders WHERE message_id = ?;",
                arguments: [.init(msg.id)]
            ) { try $0.string("folder_id") }
            return SearchMatch(message: msg, highlightedSnippet: snip, tags: tags, folderIDs: folderIDs)
        }
    }

    static func buildFTSMatchExpression(from text: String) -> String? {
        let words = text
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !words.isEmpty else { return nil }
        return words.map { "\"\($0)\"*" }.joined(separator: " AND ")
    }

    static func normalizeSubject(_ subject: String) -> String {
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
        return result.isEmpty ? "(No subject)" : result
    }

    // MARK: - Row Mappers

    static func mapAccountRow(_ row: SQLiteRow) throws -> AccountRecord {
        let providerRaw = try row.string("provider")
        return AccountRecord(
            id: try row.string("id"),
            provider: MailProviderKind(rawValue: providerRaw) ?? .imap,
            displayName: try row.string("display_name"),
            email: try row.string("email"),
            colorRGB: try row.int("color_rgb"),
            credentialRef: try row.string("credential_ref"),
            smtpCredentialRef: try row.optionalString("smtp_credential_ref"),
            oauthClientID: try row.optionalString("oauth_client_id"),
            username: try row.optionalString("username"),
            smtpUsername: try row.optionalString("smtp_username"),
            imapHost: try row.optionalString("imap_host"),
            imapPort: try row.optionalInt("imap_port"),
            imapTLS: try row.optionalString("imap_tls"),
            smtpHost: try row.optionalString("smtp_host"),
            smtpPort: try row.optionalInt("smtp_port"),
            smtpTLS: try row.optionalString("smtp_tls"),
            jmapSessionURL: try row.optionalString("jmap_session_url"),
            includeInUnified: try row.bool("include_in_unified"),
            enabled: try row.bool("enabled"),
            capabilitiesJSON: try row.string("capabilities_json"),
            syncStatus: try row.string("sync_status"),
            lastSyncError: try row.optionalString("last_sync_error"),
            cloudSyncEnabled: try row.bool("cloud_sync_enabled"),
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    static func mapIdentityRow(_ row: SQLiteRow) throws -> IdentityRecord {
        IdentityRecord(
            id: try row.string("id"),
            accountID: try row.string("account_id"),
            address: try row.string("address"),
            displayName: try row.string("display_name"),
            signatureID: try row.optionalString("signature_id"),
            isDefault: try row.bool("is_default"),
            verified: try row.bool("verified"),
            cloudID: try row.optionalString("cloud_id"),
            updatedAt: try row.date("updated_at")
        )
    }

    static func mapAddressRow(_ row: SQLiteRow) throws -> AddressRecord {
        AddressRecord(
            id: try row.string("id"),
            accountID: try row.optionalString("account_id"),
            normalizedAddress: try row.string("normalized_address"),
            displayName: try row.optionalString("display_name"),
            source: try row.string("source"),
            preferredIdentityID: try row.optionalString("preferred_identity_id"),
            avatarRef: try row.optionalString("avatar_ref"),
            messageCount: try row.int("message_count"),
            lastSeenAt: try row.date("last_seen_at")
        )
    }

    static func mapSenderRow(_ row: SQLiteRow) throws -> SenderRecord {
        SenderRecord(
            id: try row.string("id"),
            accountID: try row.optionalString("account_id"),
            email: try row.string("email"),
            domain: try row.string("domain"),
            displayName: try row.optionalString("display_name"),
            avatarURL: try row.optionalString("avatar_url"),
            avatarMimeType: try row.optionalString("avatar_mime_type"),
            avatarImageData: try row.optionalData("avatar_image_data"),
            avatarBlobRef: try row.optionalString("avatar_blob_ref"),
            avatarSourceKind: try row.optionalString("avatar_source_kind"),
            firstMessageID: try row.optionalString("first_message_id"),
            firstReceivedAt: try row.date("first_received_at"),
            lastMessageID: try row.optionalString("last_message_id"),
            lastReceivedAt: try row.date("last_received_at"),
            messageCount: try row.int("message_count"),
            isVerifiedBIMI: try row.bool("is_verified_bimi"),
            isNewsletter: try row.bool("is_newsletter"),
            listUnsubscribe: try row.optionalString("list_unsubscribe"),
            unsubscribeURL: try row.optionalString("unsubscribe_url"),
            unsubscribeMailto: try row.optionalString("unsubscribe_mailto"),
            supportsOneClickUnsubscribe: try row.bool("supports_one_click_unsubscribe"),
            listID: try row.optionalString("list_id"),
            unsubscribedAt: try row.optionalDate("unsubscribed_at"),
            screenerState: ScreenerState(rawValue: try row.string("screener_state")) ?? .pending,
            category: try row.string("category"),
            isTrusted: try row.bool("is_trusted"),
            isBlocked: try row.bool("is_blocked"),
            alwaysLoadImages: try row.bool("always_load_images"),
            displayModeOverride: try row.optionalString("display_mode_override"),
            notes: try row.optionalString("notes"),
            metadataJSON: try row.string("metadata_json"),
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    static func mapFolderRow(_ row: SQLiteRow) throws -> FolderRecord {
        FolderRecord(
            id: try row.string("id"),
            accountID: try row.optionalString("account_id"),
            providerID: try row.string("provider_id"),
            name: try row.string("name"),
            role: FolderRole(rawValue: try row.string("role")) ?? .custom,
            parentID: try row.optionalString("parent_id"),
            isLocal: try row.bool("is_local"),
            isHiddenFromAgents: try row.bool("is_hidden_from_agents"),
            uidValidity: try row.optionalInt64("uid_validity"),
            highestModseq: try row.optionalInt64("highest_modseq"),
            syncCursor: try row.optionalString("sync_cursor"),
            unreadCount: try row.int("unread_count"),
            totalCount: try row.int("total_count"),
            sortOrder: try row.int("sort_order"),
            updatedAt: try row.date("updated_at")
        )
    }

    static func mapInboxTabRow(_ row: SQLiteRow) throws -> InboxTabRecord {
        InboxTabRecord(
            id: try row.string("id"),
            accountID: try row.optionalString("account_id"),
            name: try row.string("name"),
            slug: try row.string("slug"),
            queryPredicate: try row.optionalString("query_predicate"),
            sortOrder: try row.int("sort_order"),
            isSystem: try row.bool("is_system"),
            enabled: try row.bool("enabled"),
            cloudID: try row.optionalString("cloud_id"),
            updatedAt: try row.date("updated_at")
        )
    }

    static func mapTagRow(_ row: SQLiteRow) throws -> TagRecord {
        TagRecord(
            id: try row.string("id"),
            accountID: try row.optionalString("account_id"),
            name: try row.string("name"),
            providerLabelID: try row.optionalString("provider_label_id"),
            colorRGB: try row.int("color_rgb"),
            iconName: try row.optionalString("icon_name"),
            isSystem: try row.bool("is_system"),
            sortOrder: try row.int("sort_order"),
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    static func mapSenderPolicyRow(_ row: SQLiteRow) throws -> SenderCategoryPolicy {
        SenderCategoryPolicy(
            id: try row.string("id"),
            accountID: try row.optionalString("account_id"),
            addressOrDomain: try row.string("address_or_domain"),
            scope: try row.string("scope"),
            category: try row.string("category"),
            screenerState: ScreenerState(rawValue: try row.string("screener_state")) ?? .pending,
            isTrusted: try row.bool("is_trusted"),
            isBlocked: try row.bool("is_blocked"),
            displayModeOverride: try row.optionalString("display_mode_override"),
            alwaysLoadImages: try row.bool("always_load_images"),
            userOverride: try row.bool("user_override"),
            updatedAt: try row.date("updated_at")
        )
    }

    static func mapThreadRow(_ row: SQLiteRow) throws -> ThreadRecord {
        ThreadRecord(
            id: try row.string("id"),
            accountID: try row.string("account_id"),
            providerThreadID: try row.optionalString("provider_thread_id"),
            normalizedSubject: try row.string("normalized_subject"),
            participantSummary: decodeJSON([EmailParticipant].self, from: try row.string("participant_summary_json"), fallback: []),
            snippet: try row.string("snippet"),
            latestMessageAt: try row.date("latest_message_at"),
            messageCount: try row.int("message_count"),
            unreadCount: try row.int("unread_count"),
            isFlagged: try row.bool("is_flagged"),
            isPinned: try row.bool("is_pinned"),
            isMuted: try row.bool("is_muted"),
            hasAttachments: try row.bool("has_attachments"),
            category: try row.string("category"),
            categoryOverride: try row.bool("category_override"),
            needsReply: try row.bool("needs_reply"),
            waitingOnThem: try row.bool("waiting_on_them"),
            displayModeOverride: try row.optionalString("display_mode_override"),
            isLocal: try row.bool("is_local"),
            updatedAt: try row.date("updated_at")
        )
    }

    static func mapMessageRow(_ row: SQLiteRow) throws -> MessageRecord {
        let authJSON = try row.optionalString("auth_results_json")
        let authResults: MessageAuthStatus? = authJSON.flatMap {
            guard let data = $0.data(using: .utf8) else { return nil }
            return try? jsonDecoder.decode(MessageAuthStatus.self, from: data)
        }
        return MessageRecord(
            id: try row.string("id"),
            accountID: try row.string("account_id"),
            threadID: try row.string("thread_id"),
            providerMessageID: try row.optionalString("provider_message_id"),
            internetMessageID: try row.optionalString("internet_message_id"),
            inReplyTo: try row.optionalString("in_reply_to"),
            references: decodeJSON([String].self, from: try row.string("references_json"), fallback: []),
            fromName: try row.optionalString("from_name"),
            fromAddress: try row.string("from_address"),
            replyTo: decodeJSON([EmailParticipant].self, from: try row.string("reply_to_json"), fallback: []),
            to: decodeJSON([EmailParticipant].self, from: try row.string("to_json"), fallback: []),
            cc: decodeJSON([EmailParticipant].self, from: try row.string("cc_json"), fallback: []),
            bcc: decodeJSON([EmailParticipant].self, from: try row.string("bcc_json"), fallback: []),
            subject: try row.string("subject"),
            snippet: try row.string("snippet"),
            textBody: try row.optionalString("text_body"),
            htmlBodySanitized: try row.optionalString("html_body_sanitized"),
            rawHeaders: decodeJSON([HeaderField].self, from: try row.string("raw_headers_json"), fallback: []),
            rawSourceBlobRef: try row.optionalString("raw_source_blob_ref"),
            authResults: authResults,
            listUnsubscribe: try row.optionalString("list_unsubscribe"),
            isFromMe: try row.bool("is_from_me"),
            isUnread: try row.bool("is_unread"),
            isFlagged: try row.bool("is_flagged"),
            isDraft: try row.bool("is_draft"),
            isSubscription: try row.bool("is_subscription"),
            isLocal: try row.bool("is_local"),
            isBodyDownloaded: try row.bool("is_body_downloaded"),
            hasAttachments: try row.bool("has_attachments"),
            byteSize: try row.int("byte_size"),
            sentAt: try row.optionalDate("sent_at"),
            receivedAt: try row.date("received_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    static func mapAttachmentRow(_ row: SQLiteRow) throws -> AttachmentRecord {
        AttachmentRecord(
            id: try row.string("id"),
            messageID: try row.optionalString("message_id"),
            draftID: try row.optionalString("draft_id"),
            filename: try row.string("filename"),
            mimeType: try row.string("mime_type"),
            byteSize: try row.int("byte_size"),
            contentID: try row.optionalString("content_id"),
            isInline: try row.bool("is_inline"),
            sha256: try row.optionalString("sha256"),
            localBlobRef: try row.optionalString("local_blob_ref"),
            downloadStatus: try row.string("download_status")
        )
    }

    static func mapInlinePictureRow(_ row: SQLiteRow) throws -> InlinePictureRecord {
        InlinePictureRecord(
            id: try row.string("id"),
            accountID: try row.string("account_id"),
            messageID: try row.string("message_id"),
            contentID: try row.string("content_id"),
            mimeType: try row.string("mime_type"),
            byteSize: try row.int("byte_size"),
            sha256: try row.string("sha256"),
            blobData: try row.optionalData("blob_data"),
            localBlobRef: try row.optionalString("local_blob_ref"),
            createdAt: try row.date("created_at")
        )
    }
}
