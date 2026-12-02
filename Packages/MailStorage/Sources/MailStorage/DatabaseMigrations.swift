import Foundation

enum DatabaseMigrations {
    struct Migration {
        let version: Int
        let name: String
        let sql: String
    }

    static let all: [Migration] = [
        Migration(version: 1, name: "initial_mail_schema", sql: v1SchemaSQL),
        Migration(version: 2, name: "message_body_downloaded_flag", sql: v2SchemaSQL),
        Migration(version: 3, name: "senders_table", sql: v3SchemaSQL),
        Migration(version: 4, name: "sender_unsubscribe_columns", sql: v4SchemaSQL),
        Migration(version: 5, name: "pending_server_mutations", sql: v5SchemaSQL),
        Migration(version: 6, name: "app_preferences", sql: v6SchemaSQL),
        Migration(version: 7, name: "pending_mutation_folder_target", sql: v7SchemaSQL)
    ]

    static func migrate(_ connection: SQLiteConnection) throws {
        try connection.execute("""
            CREATE TABLE IF NOT EXISTS schema_migrations (
                version INTEGER PRIMARY KEY,
                name TEXT NOT NULL,
                applied_at REAL NOT NULL
            );
            """)

        let appliedVersions = Set(
            try connection.query("SELECT version FROM schema_migrations;") { row in
                try row.int("version")
            }
        )

        for migration in all where !appliedVersions.contains(migration.version) {
            try connection.transaction {
                try connection.execute(migration.sql)
                try connection.run(
                    "INSERT INTO schema_migrations (version, name, applied_at) VALUES (?, ?, ?);",
                    arguments: [.init(migration.version), .init(migration.name), .init(Date())]
                )
            }
        }
    }

    private static let v7SchemaSQL = """
    -- Generic move-to-folder mutations (Phase 2.2): the destination mailbox.
    ALTER TABLE pending_server_mutations ADD COLUMN provider_folder_id TEXT;
    """

    private static let v6SchemaSQL = """
    -- Typed app preferences (Phase 2.1): each key stores one Codable value as
    -- JSON so the settings screen never reads stringly UserDefaults blobs.
    CREATE TABLE IF NOT EXISTS app_preferences (
        key TEXT PRIMARY KEY,
        value_json TEXT NOT NULL,
        updated_at REAL NOT NULL
    );
    """

    private static let v1SchemaSQL = """
    -- =========================================================================
    -- 1. Accounts, Identities & Known Addresses
    -- =========================================================================
    CREATE TABLE IF NOT EXISTS accounts (
        id TEXT PRIMARY KEY,
        provider TEXT NOT NULL,                  -- 'icloud' | 'outlook' | 'gmail' | 'yahoo' | 'fastmail' | 'imap' | 'jmap' | 'local'
        display_name TEXT NOT NULL,
        email TEXT NOT NULL,
        color_rgb INTEGER NOT NULL DEFAULT 4359668,
        credential_ref TEXT NOT NULL,            -- Keychain item key ONLY (never raw secret)
        smtp_credential_ref TEXT,
        oauth_client_id TEXT,
        username TEXT,
        smtp_username TEXT,
        imap_host TEXT,
        imap_port INTEGER,
        imap_tls TEXT,
        smtp_host TEXT,
        smtp_port INTEGER,
        smtp_tls TEXT,
        jmap_session_url TEXT,
        include_in_unified INTEGER NOT NULL DEFAULT 1,
        enabled INTEGER NOT NULL DEFAULT 1,
        capabilities_json TEXT NOT NULL DEFAULT '{}',
        sync_status TEXT NOT NULL DEFAULT 'idle',
        last_sync_error TEXT,
        cloud_sync_enabled INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_accounts_email ON accounts(email);

    CREATE TABLE IF NOT EXISTS identities (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        address TEXT NOT NULL,
        display_name TEXT NOT NULL,
        signature_id TEXT,
        is_default INTEGER NOT NULL DEFAULT 0,
        verified INTEGER NOT NULL DEFAULT 1,
        cloud_id TEXT,
        updated_at REAL NOT NULL,
        UNIQUE(account_id, address)
    );

    CREATE TABLE IF NOT EXISTS addresses (
        id TEXT PRIMARY KEY,
        account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE,
        normalized_address TEXT NOT NULL,
        display_name TEXT,
        source TEXT NOT NULL DEFAULT 'message',  -- 'message' | 'contacts' | 'manual'
        preferred_identity_id TEXT REFERENCES identities(id) ON DELETE SET NULL,
        avatar_ref TEXT,
        message_count INTEGER NOT NULL DEFAULT 0,
        last_seen_at REAL NOT NULL,
        UNIQUE(account_id, normalized_address)
    );
    CREATE INDEX IF NOT EXISTS idx_addresses_lookup ON addresses(normalized_address);

    -- =========================================================================
    -- 2. Folders / Mailboxes, JMAP IDs & Sync State
    -- =========================================================================
    CREATE TABLE IF NOT EXISTS folders (
        id TEXT PRIMARY KEY,
        account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE, -- NULL only for local-only folders
        provider_id TEXT NOT NULL,               -- IMAP path, Gmail label ID, Graph folder ID, or local slug
        name TEXT NOT NULL,
        role TEXT NOT NULL DEFAULT 'custom',     -- 'inbox' | 'sent' | 'drafts' | 'archive' | 'trash' | 'spam' | 'custom' | 'label' | 'local'
        parent_id TEXT REFERENCES folders(id) ON DELETE SET NULL,
        is_local INTEGER NOT NULL DEFAULT 0,
        is_hidden_from_agents INTEGER NOT NULL DEFAULT 0,
        uid_validity INTEGER,
        highest_modseq INTEGER,
        sync_cursor TEXT,                        -- HistoryId / Graph deltaLink / JMAP state
        unread_count INTEGER NOT NULL DEFAULT 0,
        total_count INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0,
        updated_at REAL NOT NULL,
        UNIQUE(account_id, provider_id)
    );
    CREATE INDEX IF NOT EXISTS idx_folders_account_role ON folders(account_id, role, sort_order);

    CREATE TABLE IF NOT EXISTS jmap_ids (
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        entity_type TEXT NOT NULL,               -- 'mailbox' | 'thread' | 'email' | 'draft'
        local_id TEXT NOT NULL,
        jmap_id TEXT NOT NULL,
        state TEXT,
        updated_at REAL NOT NULL,
        PRIMARY KEY (account_id, entity_type, local_id),
        UNIQUE(account_id, entity_type, jmap_id)
    );

    CREATE TABLE IF NOT EXISTS sync_state (
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        scope TEXT NOT NULL,                     -- 'account' or folder_id
        cursor TEXT,
        last_successful_sync_at REAL,
        bytes_cached INTEGER NOT NULL DEFAULT 0,
        paused INTEGER NOT NULL DEFAULT 0,
        cloud_cursor TEXT,
        updated_at REAL NOT NULL,
        PRIMARY KEY (account_id, scope)
    );

    -- =========================================================================
    -- 3. Categories, Inbox Tabs, Tags & Sender Policies
    -- =========================================================================
    CREATE TABLE IF NOT EXISTS inbox_tabs (
        id TEXT PRIMARY KEY,
        account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE, -- NULL = global tab
        name TEXT NOT NULL,
        slug TEXT NOT NULL,                      -- 'primary' | 'updates' | 'promotions' | custom
        query_predicate TEXT,
        sort_order INTEGER NOT NULL DEFAULT 0,
        is_system INTEGER NOT NULL DEFAULT 0,
        enabled INTEGER NOT NULL DEFAULT 1,
        cloud_id TEXT,
        updated_at REAL NOT NULL,
        UNIQUE(account_id, slug)
    );

    CREATE TABLE IF NOT EXISTS tags (
        id TEXT PRIMARY KEY,
        account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE, -- NULL = cross-account user tag
        name TEXT NOT NULL,
        normalized_name TEXT NOT NULL,
        provider_label_id TEXT,                  -- Gmail label ID / IMAP keyword if synced
        color_rgb INTEGER NOT NULL DEFAULT 4359668,
        icon_name TEXT,
        is_system INTEGER NOT NULL DEFAULT 0,
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL,
        UNIQUE(account_id, normalized_name)
    );

    CREATE TABLE IF NOT EXISTS sender_categories (
        id TEXT PRIMARY KEY,
        account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE, -- NULL = global policy
        address_or_domain TEXT NOT NULL,
        scope TEXT NOT NULL,                     -- 'address' | 'domain'
        category TEXT NOT NULL DEFAULT 'primary',-- 'primary' | 'updates' | 'promotions' | 'newsletter' | 'receipt'
        screener_state TEXT NOT NULL DEFAULT 'pending', -- 'pending' | 'allowed' | 'blocked'
        is_trusted INTEGER NOT NULL DEFAULT 0,
        is_blocked INTEGER NOT NULL DEFAULT 0,
        display_mode_override TEXT,              -- NULL | 'chat' | 'classic'
        always_load_images INTEGER NOT NULL DEFAULT 0,
        user_override INTEGER NOT NULL DEFAULT 0,
        updated_at REAL NOT NULL,
        UNIQUE(account_id, scope, address_or_domain)
    );
    CREATE INDEX IF NOT EXISTS idx_sender_categories_lookup ON sender_categories(address_or_domain, screener_state);

    -- =========================================================================
    -- 4. Threads, Messages, Folder Memberships, Tags & FTS5
    -- =========================================================================
    CREATE TABLE IF NOT EXISTS threads (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        provider_thread_id TEXT,                 -- Gmail X-GM-THRID / Graph conversationId / JMAP threadId
        normalized_subject TEXT NOT NULL,
        participant_summary_json TEXT NOT NULL DEFAULT '[]',
        snippet TEXT NOT NULL DEFAULT '',
        latest_message_at REAL NOT NULL,
        message_count INTEGER NOT NULL DEFAULT 1,
        unread_count INTEGER NOT NULL DEFAULT 0,
        is_flagged INTEGER NOT NULL DEFAULT 0,
        is_pinned INTEGER NOT NULL DEFAULT 0,
        is_muted INTEGER NOT NULL DEFAULT 0,
        has_attachments INTEGER NOT NULL DEFAULT 0,
        category TEXT NOT NULL DEFAULT 'primary', -- 'primary' | 'updates' | 'promotions' | custom
        category_override INTEGER NOT NULL DEFAULT 0,
        needs_reply INTEGER NOT NULL DEFAULT 0,
        waiting_on_them INTEGER NOT NULL DEFAULT 0,
        display_mode_override TEXT,              -- NULL | 'thread' | 'email'
        is_local INTEGER NOT NULL DEFAULT 0,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_threads_account_date ON threads(account_id, is_pinned DESC, latest_message_at DESC);
    CREATE INDEX IF NOT EXISTS idx_threads_provider_tid ON threads(account_id, provider_thread_id);
    CREATE INDEX IF NOT EXISTS idx_threads_category ON threads(category, latest_message_at DESC);

    CREATE TABLE IF NOT EXISTS muted_threads (
        thread_id TEXT PRIMARY KEY REFERENCES threads(id) ON DELETE CASCADE,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        muted_at REAL NOT NULL,
        reason TEXT
    );

    CREATE TABLE IF NOT EXISTS messages (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
        provider_message_id TEXT,
        internet_message_id TEXT,
        in_reply_to TEXT,
        references_json TEXT NOT NULL DEFAULT '[]',
        from_name TEXT,
        from_address TEXT NOT NULL,
        reply_to_json TEXT NOT NULL DEFAULT '[]',
        to_json TEXT NOT NULL DEFAULT '[]',
        cc_json TEXT NOT NULL DEFAULT '[]',
        bcc_json TEXT NOT NULL DEFAULT '[]',
        subject TEXT NOT NULL DEFAULT '',
        snippet TEXT NOT NULL DEFAULT '',
        text_body TEXT,
        html_body_sanitized TEXT,
        raw_headers_json TEXT NOT NULL DEFAULT '[]',
        raw_source_blob_ref TEXT,
        auth_results_json TEXT,
        list_unsubscribe TEXT,
        is_from_me INTEGER NOT NULL DEFAULT 0,
        is_unread INTEGER NOT NULL DEFAULT 1,
        is_flagged INTEGER NOT NULL DEFAULT 0,
        is_draft INTEGER NOT NULL DEFAULT 0,
        is_subscription INTEGER NOT NULL DEFAULT 0,
        is_local INTEGER NOT NULL DEFAULT 0,
        has_attachments INTEGER NOT NULL DEFAULT 0,
        byte_size INTEGER NOT NULL DEFAULT 0,
        sent_at REAL,
        received_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_messages_thread ON messages(thread_id, received_at ASC);
    CREATE INDEX IF NOT EXISTS idx_messages_rfc_id ON messages(account_id, internet_message_id);
    CREATE INDEX IF NOT EXISTS idx_messages_provider_id ON messages(account_id, provider_message_id);
    CREATE INDEX IF NOT EXISTS idx_messages_received ON messages(account_id, received_at DESC);

    CREATE TABLE IF NOT EXISTS message_folders (
        message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        folder_id TEXT NOT NULL REFERENCES folders(id) ON DELETE CASCADE,
        provider_uid INTEGER,                    -- IMAP UID
        uid_validity INTEGER,
        flags_bitmask INTEGER NOT NULL DEFAULT 0,
        change_version INTEGER NOT NULL DEFAULT 1,
        added_at REAL NOT NULL,
        PRIMARY KEY (message_id, folder_id)
    );
    CREATE INDEX IF NOT EXISTS idx_message_folders_uid ON message_folders(folder_id, provider_uid);

    CREATE TABLE IF NOT EXISTS thread_tags (
        thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
        tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
        assigned_by TEXT NOT NULL DEFAULT 'user', -- 'user' | 'rule' | 'ai' | 'provider'
        created_at REAL NOT NULL,
        PRIMARY KEY (thread_id, tag_id)
    );
    CREATE INDEX IF NOT EXISTS idx_thread_tags_tag ON thread_tags(tag_id, thread_id);

    CREATE TABLE IF NOT EXISTS message_tags (
        message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        tag_id TEXT NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
        assigned_by TEXT NOT NULL DEFAULT 'user',
        created_at REAL NOT NULL,
        PRIMARY KEY (message_id, tag_id)
    );
    CREATE INDEX IF NOT EXISTS idx_message_tags_tag ON message_tags(tag_id, message_id);

    CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
        message_id UNINDEXED,
        account_id UNINDEXED,
        subject,
        from_text,
        recipients_text,
        body_text,
        attachment_names,
        tags_text,
        tokenize = 'unicode61 remove_diacritics 2'
    );

    -- =========================================================================
    -- 5. Attachments & Inline Pictures
    -- =========================================================================
    CREATE TABLE IF NOT EXISTS attachments (
        id TEXT PRIMARY KEY,
        message_id TEXT REFERENCES messages(id) ON DELETE CASCADE,
        draft_id TEXT,
        filename TEXT NOT NULL,                  -- Sanitized single-segment name
        mime_type TEXT NOT NULL,
        byte_size INTEGER NOT NULL DEFAULT 0,
        content_id TEXT,
        is_inline INTEGER NOT NULL DEFAULT 0,
        sha256 TEXT,
        local_blob_ref TEXT,
        download_status TEXT NOT NULL DEFAULT 'pending' -- 'pending' | 'downloading' | 'ready' | 'failed'
    );
    CREATE INDEX IF NOT EXISTS idx_attachments_message ON attachments(message_id);
    CREATE INDEX IF NOT EXISTS idx_attachments_draft ON attachments(draft_id);

    CREATE TABLE IF NOT EXISTS inline_pictures (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        content_id TEXT NOT NULL,
        mime_type TEXT NOT NULL,
        byte_size INTEGER NOT NULL DEFAULT 0,
        sha256 TEXT NOT NULL,
        blob_data BLOB,
        local_blob_ref TEXT,
        created_at REAL NOT NULL,
        UNIQUE(message_id, content_id)
    );

    -- =========================================================================
    -- 6. Drafts, Server Draft IDs, Outbox, Sent Drafts, Signatures & Templates
    -- =========================================================================
    CREATE TABLE IF NOT EXISTS drafts (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        identity_id TEXT REFERENCES identities(id) ON DELETE SET NULL,
        thread_id TEXT REFERENCES threads(id) ON DELETE SET NULL,
        kind TEXT,                               -- NULL | 'reply' | 'reply_all' | 'forward'
        to_json TEXT NOT NULL DEFAULT '[]',
        cc_json TEXT NOT NULL DEFAULT '[]',
        bcc_json TEXT NOT NULL DEFAULT '[]',
        subject TEXT NOT NULL DEFAULT '',
        rich_body_rtf BLOB,
        html_body TEXT NOT NULL DEFAULT '',
        plain_body TEXT NOT NULL DEFAULT '',
        origin TEXT NOT NULL DEFAULT 'user',     -- 'user' | 'mcp:<client>' | 'autopilot' | 'ai_assist'
        revision INTEGER NOT NULL DEFAULT 1,
        queued_for REAL,
        cleanup_pending INTEGER NOT NULL DEFAULT 0,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_drafts_account ON drafts(account_id, updated_at DESC);

    CREATE TABLE IF NOT EXISTS server_draft_ids (
        draft_id TEXT NOT NULL REFERENCES drafts(id) ON DELETE CASCADE,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        folder_id TEXT REFERENCES folders(id) ON DELETE SET NULL,
        server_draft_id TEXT NOT NULL,
        provider_uid INTEGER,
        last_synced_revision INTEGER NOT NULL DEFAULT 1,
        updated_at REAL NOT NULL,
        PRIMARY KEY (draft_id, account_id)
    );

    CREATE TABLE IF NOT EXISTS outbox_jobs (
        id TEXT PRIMARY KEY,
        draft_id TEXT NOT NULL REFERENCES drafts(id) ON DELETE CASCADE,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        idempotency_key TEXT NOT NULL UNIQUE,
        payload_snapshot_json TEXT NOT NULL,
        payload_hash TEXT NOT NULL,
        status TEXT NOT NULL,                    -- 'undo_window' | 'scheduled' | 'queued' | 'sending' | 'sent' | 'failed' | 'unknown'
        undo_until REAL,
        scheduled_at REAL,
        timezone_id TEXT,
        archive_after_send INTEGER NOT NULL DEFAULT 0,
        follow_up_due_at REAL,
        attempt_count INTEGER NOT NULL DEFAULT 0,
        last_error TEXT,
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_outbox_status ON outbox_jobs(status, scheduled_at, undo_until);

    CREATE TABLE IF NOT EXISTS sent_drafts (
        id TEXT PRIMARY KEY,
        draft_id TEXT NOT NULL,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        outbox_job_id TEXT REFERENCES outbox_jobs(id) ON DELETE SET NULL,
        internet_message_id TEXT,
        server_message_id TEXT,
        sent_at REAL NOT NULL,
        cleanup_status TEXT NOT NULL DEFAULT 'pending' -- 'pending' | 'copied_to_sent' | 'cleaned'
    );

    CREATE TABLE IF NOT EXISTS signatures (
        id TEXT PRIMARY KEY,
        account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        html_body TEXT NOT NULL,
        plain_body TEXT NOT NULL,
        cloud_id TEXT,
        updated_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS templates (
        id TEXT PRIMARY KEY,
        account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE,
        name TEXT NOT NULL,
        subject_template TEXT NOT NULL DEFAULT '',
        body_template TEXT NOT NULL,
        cloud_id TEXT,
        updated_at REAL NOT NULL
    );

    -- =========================================================================
    -- 7. Rules, Verdicts, Snoozes, Reminders, Promises & Autopilot
    -- =========================================================================
    CREATE TABLE IF NOT EXISTS rules (
        id TEXT PRIMARY KEY,
        account_scope_json TEXT NOT NULL,        -- JSON array of account IDs or ['*']
        name TEXT NOT NULL,
        condition_tree_json TEXT NOT NULL,
        actions_json TEXT NOT NULL,
        sort_order INTEGER NOT NULL,
        stop_processing INTEGER NOT NULL DEFAULT 0,
        enabled INTEGER NOT NULL DEFAULT 1,
        version INTEGER NOT NULL DEFAULT 1,
        cloud_id TEXT,
        updated_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS rule_verdicts (
        rule_id TEXT NOT NULL REFERENCES rules(id) ON DELETE CASCADE,
        rule_version INTEGER NOT NULL,
        message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        matched INTEGER NOT NULL DEFAULT 0,
        verdict_json TEXT NOT NULL DEFAULT '{}',
        outcome TEXT NOT NULL,                   -- 'matched_applied' | 'skipped' | 'failed'
        error_text TEXT,
        is_manual_override INTEGER NOT NULL DEFAULT 0,
        executed_at REAL NOT NULL,
        PRIMARY KEY (rule_id, rule_version, message_id)
    );

    CREATE TABLE IF NOT EXISTS snoozes (
        id TEXT PRIMARY KEY,
        thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        wake_at REAL NOT NULL,
        timezone_id TEXT NOT NULL,
        original_folder_id TEXT REFERENCES folders(id) ON DELETE SET NULL,
        status TEXT NOT NULL DEFAULT 'active',   -- 'active' | 'woken' | 'canceled'
        created_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_snoozes_due ON snoozes(status, wake_at);

    CREATE TABLE IF NOT EXISTS reminders (
        id TEXT PRIMARY KEY,
        thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        outbound_message_id TEXT,
        due_at REAL NOT NULL,
        qualifying_policy TEXT NOT NULL DEFAULT 'any_external_reply',
        status TEXT NOT NULL DEFAULT 'active',   -- 'active' | 'triggered' | 'resolved_by_reply' | 'canceled'
        created_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_reminders_due ON reminders(status, due_at);

    CREATE TABLE IF NOT EXISTS promises (
        id TEXT PRIMARY KEY,
        thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
        message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        owner TEXT NOT NULL,                     -- 'me' | 'them'
        description TEXT NOT NULL,
        due_at REAL,
        status TEXT NOT NULL DEFAULT 'open',     -- 'open' | 'done' | 'dismissed'
        created_at REAL NOT NULL,
        completed_at REAL
    );
    CREATE INDEX IF NOT EXISTS idx_promises_status ON promises(account_id, status, due_at);

    CREATE TABLE IF NOT EXISTS autopilot_items (
        id TEXT PRIMARY KEY,
        thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        action_type TEXT NOT NULL,               -- 'filed_newsletter' | 'set_aside_pitch' | 'flagged_urgent' | 'draft_reply'
        draft_id TEXT REFERENCES drafts(id) ON DELETE SET NULL,
        rationale TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending_review', -- 'pending_review' | 'approved' | 'edited' | 'undone'
        inverse_op_json TEXT,
        created_at REAL NOT NULL
    );

    -- =========================================================================
    -- 8. AI Summaries & Writing Profiles
    -- =========================================================================
    CREATE TABLE IF NOT EXISTS summaries (
        thread_id TEXT PRIMARY KEY REFERENCES threads(id) ON DELETE CASCADE,
        message_count_at_gen INTEGER NOT NULL,
        summary_markdown TEXT NOT NULL,
        action_items_json TEXT NOT NULL DEFAULT '[]',
        model_id TEXT NOT NULL,
        updated_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS writing_profiles (
        account_id TEXT PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
        tone_summary TEXT NOT NULL,
        greeting_patterns_json TEXT NOT NULL DEFAULT '[]',
        signoff_patterns_json TEXT NOT NULL DEFAULT '[]',
        sample_count INTEGER NOT NULL DEFAULT 0,
        updated_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS writing_learned (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        recipient_address TEXT,
        subject_sample TEXT,
        style_notes_json TEXT NOT NULL DEFAULT '{}',
        greeting TEXT,
        signoff TEXT,
        learned_at REAL NOT NULL
    );

    -- =========================================================================
    -- 9. Tracking, Receipts, Read Notices & Reactions
    -- =========================================================================
    CREATE TABLE IF NOT EXISTS sent_tracking (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        outbound_message_id TEXT NOT NULL,
        opaque_token TEXT NOT NULL UNIQUE,
        open_count INTEGER NOT NULL DEFAULT 0,
        first_opened_at REAL,
        last_opened_at REAL,
        proxy_filtered_count INTEGER NOT NULL DEFAULT 0,
        expires_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS message_opens (
        id TEXT PRIMARY KEY,
        tracking_id TEXT NOT NULL REFERENCES sent_tracking(id) ON DELETE CASCADE,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        message_id TEXT NOT NULL,
        opened_at REAL NOT NULL,
        user_agent TEXT,
        is_proxy INTEGER NOT NULL DEFAULT 0,
        ip_hash TEXT
    );

    CREATE TABLE IF NOT EXISTS message_receipts (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        recipient_address TEXT NOT NULL,
        receipt_type TEXT NOT NULL DEFAULT 'mdn', -- 'mdn' | 'dsn'
        status TEXT NOT NULL,
        received_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS read_notices (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        recipient_address TEXT NOT NULL,
        notified_at REAL NOT NULL,
        acknowledged INTEGER NOT NULL DEFAULT 0
    );

    CREATE TABLE IF NOT EXISTS message_reactions (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        message_id TEXT NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
        sender_address TEXT NOT NULL,
        emoji TEXT NOT NULL,
        created_at REAL NOT NULL,
        UNIQUE(message_id, sender_address, emoji)
    );

    -- =========================================================================
    -- 10. MCP / Agent Governance, Approvals, Trust & Audit Trail
    -- =========================================================================
    CREATE TABLE IF NOT EXISTS agent_settings (
        key TEXT PRIMARY KEY,
        value_json TEXT NOT NULL,
        updated_at REAL NOT NULL
    );

    CREATE TABLE IF NOT EXISTS agent_grants (
        id TEXT PRIMARY KEY,
        client_name TEXT NOT NULL,
        permitted_account_ids_json TEXT NOT NULL DEFAULT '[]',
        scopes_json TEXT NOT NULL DEFAULT '[]',
        enabled INTEGER NOT NULL DEFAULT 1,
        created_at REAL NOT NULL,
        revoked_at REAL
    );

    CREATE TABLE IF NOT EXISTS agent_requests (
        id TEXT PRIMARY KEY,
        grant_id TEXT NOT NULL REFERENCES agent_grants(id) ON DELETE CASCADE,
        action_type TEXT NOT NULL,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        target_ref TEXT NOT NULL,
        payload_json TEXT NOT NULL,
        payload_hash TEXT NOT NULL,
        status TEXT NOT NULL DEFAULT 'pending',  -- 'pending' | 'approved' | 'rejected' | 'expired' | 'executed'
        expires_at REAL NOT NULL,
        created_at REAL NOT NULL,
        resolved_at REAL
    );

    CREATE TABLE IF NOT EXISTS agent_trust_replies (
        session_id TEXT NOT NULL,
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
        recipient_address TEXT NOT NULL,
        granted_at REAL NOT NULL,
        expires_at REAL NOT NULL,
        PRIMARY KEY (session_id, account_id, thread_id, recipient_address)
    );

    CREATE TABLE IF NOT EXISTS agent_activity (
        id TEXT PRIMARY KEY,
        actor TEXT NOT NULL,
        action TEXT NOT NULL,
        account_id TEXT,
        target_refs_json TEXT NOT NULL DEFAULT '[]',
        outcome TEXT NOT NULL,                   -- 'success' | 'denied' | 'approval_required' | 'failed'
        redacted_metadata_json TEXT NOT NULL DEFAULT '{}',
        inverse_op_json TEXT,
        reversible_until REAL,
        created_at REAL NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_agent_activity_date ON agent_activity(created_at DESC);

    -- Seed default global inbox category tabs
    INSERT OR IGNORE INTO inbox_tabs (id, account_id, name, slug, query_predicate, sort_order, is_system, enabled, updated_at) VALUES
        ('tab-primary', NULL, 'Primary', 'primary', 'category:primary', 0, 1, 1, 0),
        ('tab-updates', NULL, 'Updates', 'updates', 'category:updates', 1, 1, 1, 0),
        ('tab-promotions', NULL, 'Promotions', 'promotions', 'category:promotions', 2, 1, 1, 0);
    """

    private static let v2SchemaSQL = """
    ALTER TABLE messages ADD COLUMN is_body_downloaded INTEGER NOT NULL DEFAULT 1;
    """

    private static let v3SchemaSQL = """
    CREATE TABLE IF NOT EXISTS senders (
        id TEXT PRIMARY KEY,
        account_id TEXT REFERENCES accounts(id) ON DELETE CASCADE,
        email TEXT NOT NULL,
        domain TEXT NOT NULL,
        display_name TEXT,
        avatar_url TEXT,
        avatar_mime_type TEXT,
        avatar_image_data BLOB,
        avatar_blob_ref TEXT,
        avatar_source_kind TEXT,
        first_message_id TEXT,
        first_received_at REAL NOT NULL,
        last_message_id TEXT,
        last_received_at REAL NOT NULL,
        message_count INTEGER NOT NULL DEFAULT 1,
        is_verified_bimi INTEGER NOT NULL DEFAULT 0,
        is_newsletter INTEGER NOT NULL DEFAULT 0,
        list_unsubscribe TEXT,
        screener_state TEXT NOT NULL DEFAULT 'pending',
        category TEXT NOT NULL DEFAULT 'primary',
        is_trusted INTEGER NOT NULL DEFAULT 0,
        is_blocked INTEGER NOT NULL DEFAULT 0,
        always_load_images INTEGER NOT NULL DEFAULT 0,
        display_mode_override TEXT,
        notes TEXT,
        metadata_json TEXT NOT NULL DEFAULT '{}',
        created_at REAL NOT NULL,
        updated_at REAL NOT NULL,
        UNIQUE(account_id, email)
    );
    CREATE INDEX IF NOT EXISTS idx_senders_email ON senders(email);
    CREATE INDEX IF NOT EXISTS idx_senders_domain ON senders(domain);
    CREATE INDEX IF NOT EXISTS idx_senders_first_received ON senders(first_received_at DESC);
    """

    private static let v4SchemaSQL = """
    ALTER TABLE senders ADD COLUMN unsubscribe_url TEXT;
    ALTER TABLE senders ADD COLUMN unsubscribe_mailto TEXT;
    ALTER TABLE senders ADD COLUMN supports_one_click_unsubscribe INTEGER NOT NULL DEFAULT 0;
    ALTER TABLE senders ADD COLUMN list_id TEXT;
    ALTER TABLE senders ADD COLUMN unsubscribed_at REAL;
    """

    private static let v5SchemaSQL = """
    CREATE TABLE IF NOT EXISTS pending_server_mutations (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL,
        message_id TEXT NOT NULL,
        provider_uid INTEGER,
        uid_validity INTEGER,
        mutation TEXT NOT NULL,
        created_at REAL NOT NULL,
        attempt_count INTEGER NOT NULL DEFAULT 0,
        last_error TEXT
    );
    CREATE INDEX IF NOT EXISTS idx_pending_mutations_account ON pending_server_mutations(account_id, created_at);
    """
}
