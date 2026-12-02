import Foundation
import MailCore

extension MailDatabase {
    // MARK: - Drafts, Server Draft IDs, Outbox & Sent Drafts

    public func saveDraft(_ draft: DraftRecord, expectedRevision: Int? = nil) throws {
        try conn.transaction {
            if let expectedRevision {
                let currentRev = try conn.queryOne(
                    "SELECT revision FROM drafts WHERE id = ?;",
                    arguments: [.init(draft.id)]
                ) { try $0.int("revision") }
                if let currentRev, currentRev != expectedRevision {
                    throw MailStorageError.conflict("Draft \(draft.id) revision mismatch (expected \(expectedRevision), got \(currentRev)).")
                }
            }

            try conn.run(
                """
                INSERT INTO drafts (
                    id, account_id, identity_id, thread_id, kind, to_json, cc_json, bcc_json,
                    subject, rich_body_rtf, html_body, plain_body, origin, revision,
                    queued_for, cleanup_pending, created_at, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    account_id = excluded.account_id,
                    identity_id = excluded.identity_id,
                    thread_id = excluded.thread_id,
                    kind = excluded.kind,
                    to_json = excluded.to_json,
                    cc_json = excluded.cc_json,
                    bcc_json = excluded.bcc_json,
                    subject = excluded.subject,
                    rich_body_rtf = excluded.rich_body_rtf,
                    html_body = excluded.html_body,
                    plain_body = excluded.plain_body,
                    origin = excluded.origin,
                    revision = excluded.revision,
                    queued_for = excluded.queued_for,
                    cleanup_pending = excluded.cleanup_pending,
                    updated_at = excluded.updated_at;
                """,
                arguments: [
                    .init(draft.id),
                    .init(draft.accountID),
                    .optional(draft.identityID),
                    .optional(draft.threadID),
                    .optional(draft.kind),
                    .init(Self.encodeJSON(draft.to)),
                    .init(Self.encodeJSON(draft.cc)),
                    .init(Self.encodeJSON(draft.bcc)),
                    .init(draft.subject),
                    .optional(draft.richBodyRTF),
                    .init(draft.htmlBody),
                    .init(draft.plainBody),
                    .init(draft.origin),
                    .init(draft.revision),
                    .optional(draft.queuedFor),
                    .init(draft.cleanupPending),
                    .init(draft.createdAt),
                    .init(draft.updatedAt)
                ]
            )
        }
    }

    public func fetchDrafts(accountID: String? = nil) throws -> [DraftRecord] {
        if let accountID {
            return try conn.query(
                "SELECT * FROM drafts WHERE account_id = ? ORDER BY updated_at DESC;",
                arguments: [.init(accountID)],
                map: Self.mapDraftRow
            )
        }
        return try conn.query("SELECT * FROM drafts ORDER BY updated_at DESC;", map: Self.mapDraftRow)
    }

    public func fetchDraft(id: String) throws -> DraftRecord? {
        try conn.queryOne("SELECT * FROM drafts WHERE id = ?;", arguments: [.init(id)], map: Self.mapDraftRow)
    }

    public func deleteDraft(id: String) throws {
        try conn.transaction {
            let blobRefs = try conn.query(
                "SELECT local_blob_ref FROM attachments WHERE draft_id = ? AND local_blob_ref IS NOT NULL;",
                arguments: [.init(id)]
            ) { try $0.string("local_blob_ref") }
            try conn.run("DELETE FROM attachments WHERE draft_id = ?;", arguments: [.init(id)])
            try conn.run("DELETE FROM drafts WHERE id = ?;", arguments: [.init(id)])
            for ref in blobRefs {
                try? blobStore.deleteBlob(relativeRef: ref)
            }
        }
    }

    public func upsertServerDraftID(_ record: ServerDraftIDRecord) throws {
        try conn.run(
            """
            INSERT INTO server_draft_ids (draft_id, account_id, folder_id, server_draft_id, provider_uid, last_synced_revision, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(draft_id, account_id) DO UPDATE SET
                folder_id = excluded.folder_id,
                server_draft_id = excluded.server_draft_id,
                provider_uid = excluded.provider_uid,
                last_synced_revision = excluded.last_synced_revision,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .init(record.draftID),
                .init(record.accountID),
                .optional(record.folderID),
                .init(record.serverDraftID),
                .optional(record.providerUID),
                .init(record.lastSyncedRevision),
                .init(record.updatedAt)
            ]
        )
    }

    public func fetchServerDraftID(draftID: String, accountID: String) throws -> ServerDraftIDRecord? {
        try conn.queryOne(
            "SELECT * FROM server_draft_ids WHERE draft_id = ? AND account_id = ?;",
            arguments: [.init(draftID), .init(accountID)]
        ) { row in
            ServerDraftIDRecord(
                draftID: try row.string("draft_id"),
                accountID: try row.string("account_id"),
                folderID: try row.optionalString("folder_id"),
                serverDraftID: try row.string("server_draft_id"),
                providerUID: try row.optionalInt64("provider_uid"),
                lastSyncedRevision: try row.int("last_synced_revision"),
                updatedAt: try row.date("updated_at")
            )
        }
    }

    public func upsertOutboxJob(_ job: OutboxJobRecord) throws {
        try conn.run(
            """
            INSERT INTO outbox_jobs (
                id, draft_id, account_id, idempotency_key, payload_snapshot_json, payload_hash,
                status, undo_until, scheduled_at, timezone_id, archive_after_send,
                follow_up_due_at, attempt_count, last_error, created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status,
                undo_until = excluded.undo_until,
                scheduled_at = excluded.scheduled_at,
                attempt_count = excluded.attempt_count,
                last_error = excluded.last_error,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .init(job.id),
                .init(job.draftID),
                .init(job.accountID),
                .init(job.idempotencyKey),
                .init(job.payloadSnapshotJSON),
                .init(job.payloadHash),
                .init(job.status.rawValue),
                .optional(job.undoUntil),
                .optional(job.scheduledAt),
                .optional(job.timezoneID),
                .init(job.archiveAfterSend),
                .optional(job.followUpDueAt),
                .init(job.attemptCount),
                .optional(job.lastError),
                .init(job.createdAt),
                .init(job.updatedAt)
            ]
        )
    }

    public func fetchOutboxJobs(accountID: String? = nil, statuses: [OutboxStatus]? = nil) throws -> [OutboxJobRecord] {
        var clauses: [String] = []
        var args: [SQLiteValue] = []
        if let accountID {
            clauses.append("account_id = ?")
            args.append(.init(accountID))
        }
        if let statuses, !statuses.isEmpty {
            let placeholders = statuses.map { _ in "?" }.joined(separator: ", ")
            clauses.append("status IN (\(placeholders))")
            args.append(contentsOf: statuses.map { .init($0.rawValue) })
        }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        return try conn.query(
            "SELECT * FROM outbox_jobs \(whereClause) ORDER BY created_at DESC;",
            arguments: args,
            map: Self.mapOutboxJobRow
        )
    }

    public func fetchOutboxJob(id: String) throws -> OutboxJobRecord? {
        try conn.queryOne(
            "SELECT * FROM outbox_jobs WHERE id = ?;",
            arguments: [.init(id)],
            map: Self.mapOutboxJobRow
        )
    }

    /// Removes a job (cancel) without touching the draft.
    public func dequeueOutboxJob(id: String) throws {
        try conn.run("DELETE FROM outbox_jobs WHERE id = ?;", arguments: [.init(id)])
    }

    public func recordSentDraft(_ sent: SentDraftRecord) throws {
        try conn.run(
            """
            INSERT INTO sent_drafts (id, draft_id, account_id, outbox_job_id, internet_message_id, server_message_id, sent_at, cleanup_status)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                server_message_id = COALESCE(excluded.server_message_id, sent_drafts.server_message_id),
                cleanup_status = excluded.cleanup_status;
            """,
            arguments: [
                .init(sent.id),
                .init(sent.draftID),
                .init(sent.accountID),
                .optional(sent.outboxJobID),
                .optional(sent.internetMessageID),
                .optional(sent.serverMessageID),
                .init(sent.sentAt),
                .init(sent.cleanupStatus)
            ]
        )
    }

    // MARK: - Signatures & Templates

    public func upsertSignature(_ signature: SignatureRecord) throws {
        try conn.run(
            """
            INSERT INTO signatures (id, account_id, name, html_body, plain_body, cloud_id, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                account_id = excluded.account_id,
                name = excluded.name,
                html_body = excluded.html_body,
                plain_body = excluded.plain_body,
                cloud_id = excluded.cloud_id,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .init(signature.id), .optional(signature.accountID), .init(signature.name),
                .init(signature.htmlBody), .init(signature.plainBody), .optional(signature.cloudID), .init(signature.updatedAt)
            ]
        )
    }

    /// Removes a signature by id; referenced identities keep their (now
    /// dangling) signature_id, which reads as "no signature".
    public func deleteSignature(id: String) throws {
        try conn.run("DELETE FROM signatures WHERE id = ?;", arguments: [.init(id)])
    }

    public func fetchSignatures(accountID: String? = nil) throws -> [SignatureRecord] {
        if let accountID {
            return try conn.query(
                "SELECT * FROM signatures WHERE account_id = ? OR account_id IS NULL ORDER BY name ASC;",
                arguments: [.init(accountID)]
            ) { row in
                SignatureRecord(
                    id: try row.string("id"),
                    accountID: try row.optionalString("account_id"),
                    name: try row.string("name"),
                    htmlBody: try row.string("html_body"),
                    plainBody: try row.string("plain_body"),
                    cloudID: try row.optionalString("cloud_id"),
                    updatedAt: try row.date("updated_at")
                )
            }
        }
        return try conn.query("SELECT * FROM signatures ORDER BY name ASC;") { row in
            SignatureRecord(
                id: try row.string("id"),
                accountID: try row.optionalString("account_id"),
                name: try row.string("name"),
                htmlBody: try row.string("html_body"),
                plainBody: try row.string("plain_body"),
                cloudID: try row.optionalString("cloud_id"),
                updatedAt: try row.date("updated_at")
            )
        }
    }

    public func upsertTemplate(_ template: TemplateRecord) throws {
        try conn.run(
            """
            INSERT INTO templates (id, account_id, name, subject_template, body_template, cloud_id, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                account_id = excluded.account_id,
                name = excluded.name,
                subject_template = excluded.subject_template,
                body_template = excluded.body_template,
                cloud_id = excluded.cloud_id,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .init(template.id), .optional(template.accountID), .init(template.name),
                .init(template.subjectTemplate), .init(template.bodyTemplate), .optional(template.cloudID), .init(template.updatedAt)
            ]
        )
    }

    /// Removes a template by id.
    public func deleteTemplate(id: String) throws {
        try conn.run("DELETE FROM templates WHERE id = ?;", arguments: [.init(id)])
    }

    public func fetchTemplates(accountID: String? = nil) throws -> [TemplateRecord] {
        if let accountID {
            return try conn.query(
                "SELECT * FROM templates WHERE account_id = ? OR account_id IS NULL ORDER BY name ASC;",
                arguments: [.init(accountID)]
            ) { row in
                TemplateRecord(
                    id: try row.string("id"),
                    accountID: try row.optionalString("account_id"),
                    name: try row.string("name"),
                    subjectTemplate: try row.string("subject_template"),
                    bodyTemplate: try row.string("body_template"),
                    cloudID: try row.optionalString("cloud_id"),
                    updatedAt: try row.date("updated_at")
                )
            }
        }
        return try conn.query("SELECT * FROM templates ORDER BY name ASC;") { row in
            TemplateRecord(
                id: try row.string("id"),
                accountID: try row.optionalString("account_id"),
                name: try row.string("name"),
                subjectTemplate: try row.string("subject_template"),
                bodyTemplate: try row.string("body_template"),
                cloudID: try row.optionalString("cloud_id"),
                updatedAt: try row.date("updated_at")
            )
        }
    }

    // MARK: - Rules, Verdicts, Snoozes, Reminders, Promises & Autopilot

    public func upsertRule(_ rule: RuleRecord) throws {
        try conn.run(
            """
            INSERT INTO rules (id, account_scope_json, name, condition_tree_json, actions_json, sort_order, stop_processing, enabled, version, cloud_id, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                account_scope_json = excluded.account_scope_json,
                name = excluded.name,
                condition_tree_json = excluded.condition_tree_json,
                actions_json = excluded.actions_json,
                sort_order = excluded.sort_order,
                stop_processing = excluded.stop_processing,
                enabled = excluded.enabled,
                version = excluded.version,
                cloud_id = excluded.cloud_id,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .init(rule.id), .init(Self.encodeJSON(rule.accountScope)), .init(rule.name),
                .init(rule.conditionTreeJSON), .init(rule.actionsJSON), .init(rule.sortOrder),
                .init(rule.stopProcessing), .init(rule.enabled), .init(rule.version),
                .optional(rule.cloudID), .init(rule.updatedAt)
            ]
        )
    }

    public func fetchRules(onlyEnabled: Bool = false) throws -> [RuleRecord] {
        let sql = onlyEnabled
            ? "SELECT * FROM rules WHERE enabled = 1 ORDER BY sort_order ASC;"
            : "SELECT * FROM rules ORDER BY sort_order ASC;"
        return try conn.query(sql) { row in
            RuleRecord(
                id: try row.string("id"),
                accountScope: Self.decodeJSON([String].self, from: try row.string("account_scope_json"), fallback: ["*"]),
                name: try row.string("name"),
                conditionTreeJSON: try row.string("condition_tree_json"),
                actionsJSON: try row.string("actions_json"),
                sortOrder: try row.int("sort_order"),
                stopProcessing: try row.bool("stop_processing"),
                enabled: try row.bool("enabled"),
                version: try row.int("version"),
                cloudID: try row.optionalString("cloud_id"),
                updatedAt: try row.date("updated_at")
            )
        }
    }

    public func deleteRule(id: String) throws {
        // rule_verdicts rows cascade; history for a deleted rule is gone by design.
        try conn.run("DELETE FROM rules WHERE id = ?;", arguments: [.init(id)])
    }

    public func recordRuleVerdict(_ verdict: RuleVerdictRecord) throws {
        try conn.run(
            """
            INSERT INTO rule_verdicts (rule_id, rule_version, message_id, matched, verdict_json, outcome, error_text, is_manual_override, executed_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(rule_id, rule_version, message_id) DO UPDATE SET
                matched = excluded.matched,
                verdict_json = excluded.verdict_json,
                outcome = excluded.outcome,
                error_text = excluded.error_text,
                is_manual_override = excluded.is_manual_override,
                executed_at = excluded.executed_at;
            """,
            arguments: [
                .init(verdict.ruleID), .init(verdict.ruleVersion), .init(verdict.messageID),
                .init(verdict.matched), .init(verdict.verdictJSON), .init(verdict.outcome),
                .optional(verdict.errorText), .init(verdict.isManualOverride), .init(verdict.executedAt)
            ]
        )
    }

    public func hasRuleExecuted(ruleID: String, ruleVersion: Int, messageID: String) throws -> Bool {
        try conn.queryOne(
            "SELECT 1 AS ok FROM rule_verdicts WHERE rule_id = ? AND rule_version = ? AND message_id = ?;",
            arguments: [.init(ruleID), .init(ruleVersion), .init(messageID)]
        ) { _ in true } ?? false
    }

    public func upsertSnooze(_ snooze: SnoozeRecord) throws {
        try conn.run(
            """
            INSERT INTO snoozes (id, thread_id, account_id, wake_at, timezone_id, original_folder_id, status, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                wake_at = excluded.wake_at,
                timezone_id = excluded.timezone_id,
                status = excluded.status;
            """,
            arguments: [
                .init(snooze.id), .init(snooze.threadID), .init(snooze.accountID),
                .init(snooze.wakeAt), .init(snooze.timezoneID), .optional(snooze.originalFolderID),
                .init(snooze.status), .init(snooze.createdAt)
            ]
        )
    }

    static func mapSnoozeRow(_ row: SQLiteRow) throws -> SnoozeRecord {
        SnoozeRecord(
            id: try row.string("id"),
            threadID: try row.string("thread_id"),
            accountID: try row.string("account_id"),
            wakeAt: try row.date("wake_at"),
            timezoneID: try row.string("timezone_id"),
            originalFolderID: try row.optionalString("original_folder_id"),
            status: try row.string("status"),
            createdAt: try row.date("created_at")
        )
    }

    public func fetchDueSnoozes(asOf date: Date = .now) throws -> [SnoozeRecord] {
        try conn.query(
            "SELECT * FROM snoozes WHERE status = 'active' AND wake_at <= ? ORDER BY wake_at ASC;",
            arguments: [.init(date)],
            map: Self.mapSnoozeRow
        )
    }

    /// All active snoozes regardless of wake time — reconciler input.
    public func fetchActiveSnoozes() throws -> [SnoozeRecord] {
        try conn.query(
            "SELECT * FROM snoozes WHERE status = 'active' ORDER BY wake_at ASC;",
            map: Self.mapSnoozeRow
        )
    }

    /// IDs of muted threads — the app mirrors these into its session-level
    /// hide set at launch.
    public func fetchMutedThreadIDs(accountID: String? = nil) throws -> [String] {
        let sql = accountID == nil
            ? "SELECT id FROM threads WHERE is_muted = 1;"
            : "SELECT id FROM threads WHERE is_muted = 1 AND account_id = ?;"
        let args: [SQLiteValue] = accountID.map { [.init($0)] } ?? []
        return try conn.query(sql, arguments: args) { try $0.string("id") }
    }

    public func upsertReminder(_ reminder: ReminderRecord) throws {
        try conn.run(
            """
            INSERT INTO reminders (id, thread_id, account_id, outbound_message_id, due_at, qualifying_policy, status, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                due_at = excluded.due_at,
                status = excluded.status;
            """,
            arguments: [
                .init(reminder.id), .init(reminder.threadID), .init(reminder.accountID),
                .optional(reminder.outboundMessageID), .init(reminder.dueAt),
                .init(reminder.qualifyingPolicy), .init(reminder.status), .init(reminder.createdAt)
            ]
        )
    }

    public func fetchActiveReminders(accountID: String? = nil) throws -> [ReminderRecord] {
        let sql = accountID == nil
            ? "SELECT * FROM reminders WHERE status = 'active' ORDER BY due_at ASC;"
            : "SELECT * FROM reminders WHERE account_id = ? AND status = 'active' ORDER BY due_at ASC;"
        let args: [SQLiteValue] = accountID.map { [.init($0)] } ?? []
        return try conn.query(sql, arguments: args) { row in
            ReminderRecord(
                id: try row.string("id"),
                threadID: try row.string("thread_id"),
                accountID: try row.string("account_id"),
                outboundMessageID: try row.optionalString("outbound_message_id"),
                dueAt: try row.date("due_at"),
                qualifyingPolicy: try row.string("qualifying_policy"),
                status: try row.string("status"),
                createdAt: try row.date("created_at")
            )
        }
    }

    public func upsertPromise(_ promise: PromiseRecord) throws {
        try conn.run(
            """
            INSERT INTO promises (id, thread_id, message_id, account_id, owner, description, due_at, status, created_at, completed_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                owner = excluded.owner,
                description = excluded.description,
                due_at = excluded.due_at,
                status = excluded.status,
                completed_at = excluded.completed_at;
            """,
            arguments: [
                .init(promise.id), .init(promise.threadID), .init(promise.messageID),
                .init(promise.accountID), .init(promise.owner), .init(promise.description),
                .optional(promise.dueAt), .init(promise.status), .init(promise.createdAt), .optional(promise.completedAt)
            ]
        )
    }

    public func fetchPromises(accountID: String? = nil, status: String? = "open") throws -> [PromiseRecord] {
        var clauses: [String] = []
        var args: [SQLiteValue] = []
        if let accountID {
            clauses.append("account_id = ?")
            args.append(.init(accountID))
        }
        if let status {
            clauses.append("status = ?")
            args.append(.init(status))
        }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        return try conn.query("SELECT * FROM promises \(whereClause) ORDER BY due_at ASC, created_at DESC;", arguments: args) { row in
            PromiseRecord(
                id: try row.string("id"),
                threadID: try row.string("thread_id"),
                messageID: try row.string("message_id"),
                accountID: try row.string("account_id"),
                owner: try row.string("owner"),
                description: try row.string("description"),
                dueAt: try row.optionalDate("due_at"),
                status: try row.string("status"),
                createdAt: try row.date("created_at"),
                completedAt: try row.optionalDate("completed_at")
            )
        }
    }

    public func markPromiseDone(id: String) throws {
        try conn.run(
            "UPDATE promises SET status = 'done', completed_at = ? WHERE id = ?;",
            arguments: [.init(Date()), .init(id)]
        )
    }

    public func upsertAutopilotItem(_ item: AutopilotItemRecord) throws {
        try conn.run(
            """
            INSERT INTO autopilot_items (id, thread_id, account_id, action_type, draft_id, rationale, status, inverse_op_json, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status,
                draft_id = excluded.draft_id,
                rationale = excluded.rationale,
                inverse_op_json = excluded.inverse_op_json;
            """,
            arguments: [
                .init(item.id), .init(item.threadID), .init(item.accountID), .init(item.actionType),
                .optional(item.draftID), .init(item.rationale), .init(item.status),
                .optional(item.inverseOpJSON), .init(item.createdAt)
            ]
        )
    }

    public func fetchAutopilotItems(accountID: String? = nil, status: String? = nil) throws -> [AutopilotItemRecord] {
        var clauses: [String] = []
        var args: [SQLiteValue] = []
        if let accountID {
            clauses.append("account_id = ?")
            args.append(.init(accountID))
        }
        if let status {
            clauses.append("status = ?")
            args.append(.init(status))
        }
        let whereClause = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        return try conn.query("SELECT * FROM autopilot_items \(whereClause) ORDER BY created_at DESC;", arguments: args) { row in
            AutopilotItemRecord(
                id: try row.string("id"),
                threadID: try row.string("thread_id"),
                accountID: try row.string("account_id"),
                actionType: try row.string("action_type"),
                draftID: try row.optionalString("draft_id"),
                rationale: try row.string("rationale"),
                status: try row.string("status"),
                inverseOpJSON: try row.optionalString("inverse_op_json"),
                createdAt: try row.date("created_at")
            )
        }
    }

    // MARK: - AI Summaries & Writing Profiles

    public func upsertSummary(_ summary: ThreadSummaryRecord) throws {
        try conn.run(
            """
            INSERT INTO summaries (thread_id, message_count_at_gen, summary_markdown, action_items_json, model_id, updated_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(thread_id) DO UPDATE SET
                message_count_at_gen = excluded.message_count_at_gen,
                summary_markdown = excluded.summary_markdown,
                action_items_json = excluded.action_items_json,
                model_id = excluded.model_id,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .init(summary.threadID), .init(summary.messageCountAtGen), .init(summary.summaryMarkdown),
                .init(Self.encodeJSON(summary.actionItems)), .init(summary.modelID), .init(summary.updatedAt)
            ]
        )
    }

    public func fetchSummary(threadID: String) throws -> ThreadSummaryRecord? {
        try conn.queryOne("SELECT * FROM summaries WHERE thread_id = ?;", arguments: [.init(threadID)]) { row in
            ThreadSummaryRecord(
                threadID: try row.string("thread_id"),
                messageCountAtGen: try row.int("message_count_at_gen"),
                summaryMarkdown: try row.string("summary_markdown"),
                actionItems: Self.decodeJSON([String].self, from: try row.string("action_items_json"), fallback: []),
                modelID: try row.string("model_id"),
                updatedAt: try row.date("updated_at")
            )
        }
    }

    public func upsertWritingProfile(_ profile: WritingProfileRecord) throws {
        try conn.run(
            """
            INSERT INTO writing_profiles (account_id, tone_summary, greeting_patterns_json, signoff_patterns_json, sample_count, updated_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(account_id) DO UPDATE SET
                tone_summary = excluded.tone_summary,
                greeting_patterns_json = excluded.greeting_patterns_json,
                signoff_patterns_json = excluded.signoff_patterns_json,
                sample_count = excluded.sample_count,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .init(profile.accountID), .init(profile.toneSummary),
                .init(Self.encodeJSON(profile.greetingPatterns)),
                .init(Self.encodeJSON(profile.signoffPatterns)),
                .init(profile.sampleCount), .init(profile.updatedAt)
            ]
        )
    }

    public func fetchWritingProfile(accountID: String) throws -> WritingProfileRecord? {
        try conn.queryOne("SELECT * FROM writing_profiles WHERE account_id = ?;", arguments: [.init(accountID)]) { row in
            WritingProfileRecord(
                accountID: try row.string("account_id"),
                toneSummary: try row.string("tone_summary"),
                greetingPatterns: Self.decodeJSON([String].self, from: try row.string("greeting_patterns_json"), fallback: []),
                signoffPatterns: Self.decodeJSON([String].self, from: try row.string("signoff_patterns_json"), fallback: []),
                sampleCount: try row.int("sample_count"),
                updatedAt: try row.date("updated_at")
            )
        }
    }

    public func recordWritingLearned(_ item: WritingLearnedRecord) throws {
        try conn.run(
            """
            INSERT INTO writing_learned (id, account_id, recipient_address, subject_sample, style_notes_json, greeting, signoff, learned_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            arguments: [
                .init(item.id), .init(item.accountID), .optional(item.recipientAddress),
                .optional(item.subjectSample), .init(item.styleNotesJSON),
                .optional(item.greeting), .optional(item.signoff), .init(item.learnedAt)
            ]
        )
    }

    // MARK: - Tracking, Receipts, Read Notices & Reactions

    public func upsertSentTracking(_ tracking: SentTrackingRecord) throws {
        try conn.run(
            """
            INSERT INTO sent_tracking (id, account_id, outbound_message_id, opaque_token, open_count, first_opened_at, last_opened_at, proxy_filtered_count, expires_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                open_count = excluded.open_count,
                first_opened_at = excluded.first_opened_at,
                last_opened_at = excluded.last_opened_at,
                proxy_filtered_count = excluded.proxy_filtered_count;
            """,
            arguments: [
                .init(tracking.id), .init(tracking.accountID), .init(tracking.outboundMessageID),
                .init(tracking.opaqueToken), .init(tracking.openCount),
                .optional(tracking.firstOpenedAt), .optional(tracking.lastOpenedAt),
                .init(tracking.proxyFilteredCount), .init(tracking.expiresAt)
            ]
        )
    }

    public func recordMessageOpen(_ open: MessageOpenRecord) throws {
        try conn.transaction {
            try conn.run(
                """
                INSERT INTO message_opens (id, tracking_id, account_id, message_id, opened_at, user_agent, is_proxy, ip_hash)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """,
                arguments: [
                    .init(open.id), .init(open.trackingID), .init(open.accountID), .init(open.messageID),
                    .init(open.openedAt), .optional(open.userAgent), .init(open.isProxy), .optional(open.ipHash)
                ]
            )
            if open.isProxy {
                try conn.run(
                    "UPDATE sent_tracking SET proxy_filtered_count = proxy_filtered_count + 1 WHERE id = ?;",
                    arguments: [.init(open.trackingID)]
                )
            } else {
                try conn.run(
                    """
                    UPDATE sent_tracking
                    SET open_count = open_count + 1,
                        first_opened_at = COALESCE(first_opened_at, ?),
                        last_opened_at = ?
                    WHERE id = ?;
                    """,
                    arguments: [.init(open.openedAt), .init(open.openedAt), .init(open.trackingID)]
                )
            }
        }
    }

    public func recordMessageReceipt(_ receipt: MessageReceiptRecord) throws {
        try conn.run(
            """
            INSERT INTO message_receipts (id, account_id, message_id, recipient_address, receipt_type, status, received_at)
            VALUES (?, ?, ?, ?, ?, ?, ?);
            """,
            arguments: [
                .init(receipt.id), .init(receipt.accountID), .init(receipt.messageID),
                .init(receipt.recipientAddress), .init(receipt.receiptType), .init(receipt.status), .init(receipt.receivedAt)
            ]
        )
    }

    public func recordReadNotice(_ notice: ReadNoticeRecord) throws {
        try conn.run(
            """
            INSERT INTO read_notices (id, account_id, message_id, recipient_address, notified_at, acknowledged)
            VALUES (?, ?, ?, ?, ?, ?);
            """,
            arguments: [
                .init(notice.id), .init(notice.accountID), .init(notice.messageID),
                .init(notice.recipientAddress), .init(notice.notifiedAt), .init(notice.acknowledged)
            ]
        )
    }

    public func toggleReaction(_ reaction: MessageReactionRecord) throws {
        try conn.run(
            """
            INSERT INTO message_reactions (id, account_id, message_id, sender_address, emoji, created_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(message_id, sender_address, emoji) DO NOTHING;
            """,
            arguments: [
                .init(reaction.id), .init(reaction.accountID), .init(reaction.messageID),
                .init(reaction.senderAddress), .init(reaction.emoji), .init(reaction.createdAt)
            ]
        )
    }

    public func fetchReactions(messageID: String) throws -> [MessageReactionRecord] {
        try conn.query(
            "SELECT * FROM message_reactions WHERE message_id = ? ORDER BY created_at ASC;",
            arguments: [.init(messageID)]
        ) { row in
            MessageReactionRecord(
                id: try row.string("id"),
                accountID: try row.string("account_id"),
                messageID: try row.string("message_id"),
                senderAddress: try row.string("sender_address"),
                emoji: try row.string("emoji"),
                createdAt: try row.date("created_at")
            )
        }
    }

    // MARK: - JMAP IDs & Sync State

    public func upsertJMAPID(_ record: JMAPIDRecord) throws {
        try conn.run(
            """
            INSERT INTO jmap_ids (account_id, entity_type, local_id, jmap_id, state, updated_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(account_id, entity_type, local_id) DO UPDATE SET
                jmap_id = excluded.jmap_id,
                state = excluded.state,
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .init(record.accountID), .init(record.entityType), .init(record.localID),
                .init(record.jmapID), .optional(record.state), .init(record.updatedAt)
            ]
        )
    }

    public func resolveLocalID(accountID: String, entityType: String, jmapID: String) throws -> String? {
        try conn.queryOne(
            "SELECT local_id FROM jmap_ids WHERE account_id = ? AND entity_type = ? AND jmap_id = ?;",
            arguments: [.init(accountID), .init(entityType), .init(jmapID)]
        ) { try $0.string("local_id") }
    }

    public func upsertSyncState(_ state: SyncStateRecord) throws {
        try conn.run(
            """
            INSERT INTO sync_state (account_id, scope, cursor, last_successful_sync_at, bytes_cached, paused, cloud_cursor, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(account_id, scope) DO UPDATE SET
                cursor = COALESCE(excluded.cursor, sync_state.cursor),
                last_successful_sync_at = COALESCE(excluded.last_successful_sync_at, sync_state.last_successful_sync_at),
                bytes_cached = excluded.bytes_cached,
                paused = excluded.paused,
                cloud_cursor = COALESCE(excluded.cloud_cursor, sync_state.cloud_cursor),
                updated_at = excluded.updated_at;
            """,
            arguments: [
                .init(state.accountID), .init(state.scope), .optional(state.cursor),
                .optional(state.lastSuccessfulSyncAt), .init(state.bytesCached),
                .init(state.paused), .optional(state.cloudCursor), .init(state.updatedAt)
            ]
        )
    }

    // MARK: - MCP / Agent Governance, Approvals & Audit Trail

    public func setAgentSetting(key: String, valueJSON: String) throws {
        try conn.run(
            """
            INSERT INTO agent_settings (key, value_json, updated_at)
            VALUES (?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at = excluded.updated_at;
            """,
            arguments: [.init(key), .init(valueJSON), .init(Date())]
        )
    }

    public func getAgentSetting(key: String) throws -> String? {
        try conn.queryOne(
            "SELECT value_json FROM agent_settings WHERE key = ?;",
            arguments: [.init(key)]
        ) { try $0.string("value_json") }
    }

    public func upsertAgentGrant(_ grant: AgentGrantRecord) throws {
        try conn.run(
            """
            INSERT INTO agent_grants (id, client_name, permitted_account_ids_json, scopes_json, enabled, created_at, revoked_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                client_name = excluded.client_name,
                permitted_account_ids_json = excluded.permitted_account_ids_json,
                scopes_json = excluded.scopes_json,
                enabled = excluded.enabled,
                revoked_at = excluded.revoked_at;
            """,
            arguments: [
                .init(grant.id), .init(grant.clientName),
                .init(Self.encodeJSON(grant.permittedAccountIDs)),
                .init(Self.encodeJSON(grant.scopes)),
                .init(grant.enabled), .init(grant.createdAt), .optional(grant.revokedAt)
            ]
        )
    }

    public func fetchAgentGrants() throws -> [AgentGrantRecord] {
        try conn.query("SELECT * FROM agent_grants ORDER BY created_at DESC;", map: Self.mapAgentGrantRow)
    }

    public func upsertAgentRequest(_ request: AgentRequestRecord) throws {
        try conn.run(
            """
            INSERT INTO agent_requests (id, grant_id, action_type, account_id, target_ref, payload_json, payload_hash, status, expires_at, created_at, resolved_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                status = excluded.status,
                resolved_at = excluded.resolved_at;
            """,
            arguments: [
                .init(request.id), .init(request.grantID), .init(request.actionType),
                .init(request.accountID), .init(request.targetRef),
                .init(request.payloadJSON), .init(request.payloadHash),
                .init(request.status), .init(request.expiresAt),
                .init(request.createdAt), .optional(request.resolvedAt)
            ]
        )
    }

    public func fetchPendingAgentRequests() throws -> [AgentRequestRecord] {
        try conn.query("SELECT * FROM agent_requests WHERE status = 'pending' ORDER BY created_at ASC;") { row in
            AgentRequestRecord(
                id: try row.string("id"),
                grantID: try row.string("grant_id"),
                actionType: try row.string("action_type"),
                accountID: try row.string("account_id"),
                targetRef: try row.string("target_ref"),
                payloadJSON: try row.string("payload_json"),
                payloadHash: try row.string("payload_hash"),
                status: try row.string("status"),
                expiresAt: try row.date("expires_at"),
                createdAt: try row.date("created_at"),
                resolvedAt: try row.optionalDate("resolved_at")
            )
        }
    }

    public func grantTrustedReply(_ trust: AgentTrustReplyRecord) throws {
        try conn.run(
            """
            INSERT INTO agent_trust_replies (session_id, account_id, thread_id, recipient_address, granted_at, expires_at)
            VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(session_id, account_id, thread_id, recipient_address) DO UPDATE SET
                granted_at = excluded.granted_at,
                expires_at = excluded.expires_at;
            """,
            arguments: [
                .init(trust.sessionID), .init(trust.accountID), .init(trust.threadID),
                .init(trust.recipientAddress), .init(trust.grantedAt), .init(trust.expiresAt)
            ]
        )
    }

    public func isReplyTrusted(sessionID: String, accountID: String, threadID: String, recipients: [String], asOf: Date = .now) throws -> Bool {
        guard !recipients.isEmpty else { return false }
        let trusted = Set(
            try conn.query(
                """
                SELECT recipient_address FROM agent_trust_replies
                WHERE session_id = ? AND account_id = ? AND thread_id = ? AND expires_at > ?;
                """,
                arguments: [.init(sessionID), .init(accountID), .init(threadID), .init(asOf)]
            ) { try $0.string("recipient_address").lowercased() }
        )
        return recipients.allSatisfy { trusted.contains($0.lowercased()) }
    }

    public func logAgentActivity(_ event: AgentActivityRecord) throws {
        try conn.run(
            """
            INSERT INTO agent_activity (id, actor, action, account_id, target_refs_json, outcome, redacted_metadata_json, inverse_op_json, reversible_until, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            arguments: [
                .init(event.id), .init(event.actor), .init(event.action), .optional(event.accountID),
                .init(Self.encodeJSON(event.targetRefs)), .init(event.outcome),
                .init(event.redactedMetadataJSON), .optional(event.inverseOpJSON),
                .optional(event.reversibleUntil), .init(event.createdAt)
            ]
        )
    }

    public func fetchAgentActivity(limit: Int = 100) throws -> [AgentActivityRecord] {
        try conn.query("SELECT * FROM agent_activity ORDER BY created_at DESC LIMIT ?;", arguments: [.init(limit)]) { row in
            AgentActivityRecord(
                id: try row.string("id"),
                actor: try row.string("actor"),
                action: try row.string("action"),
                accountID: try row.optionalString("account_id"),
                targetRefs: Self.decodeJSON([String].self, from: try row.string("target_refs_json"), fallback: []),
                outcome: try row.string("outcome"),
                redactedMetadataJSON: try row.string("redacted_metadata_json"),
                inverseOpJSON: try row.optionalString("inverse_op_json"),
                reversibleUntil: try row.optionalDate("reversible_until"),
                createdAt: try row.date("created_at")
            )
        }
    }

    // MARK: - Row Mappers

    static func mapDraftRow(_ row: SQLiteRow) throws -> DraftRecord {
        DraftRecord(
            id: try row.string("id"),
            accountID: try row.string("account_id"),
            identityID: try row.optionalString("identity_id"),
            threadID: try row.optionalString("thread_id"),
            kind: try row.optionalString("kind"),
            to: decodeJSON([EmailParticipant].self, from: try row.string("to_json"), fallback: []),
            cc: decodeJSON([EmailParticipant].self, from: try row.string("cc_json"), fallback: []),
            bcc: decodeJSON([EmailParticipant].self, from: try row.string("bcc_json"), fallback: []),
            subject: try row.string("subject"),
            richBodyRTF: try row.optionalData("rich_body_rtf"),
            htmlBody: try row.string("html_body"),
            plainBody: try row.string("plain_body"),
            origin: try row.string("origin"),
            revision: try row.int("revision"),
            queuedFor: try row.optionalDate("queued_for"),
            cleanupPending: try row.bool("cleanup_pending"),
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    static func mapOutboxJobRow(_ row: SQLiteRow) throws -> OutboxJobRecord {
        OutboxJobRecord(
            id: try row.string("id"),
            draftID: try row.string("draft_id"),
            accountID: try row.string("account_id"),
            idempotencyKey: try row.string("idempotency_key"),
            payloadSnapshotJSON: try row.string("payload_snapshot_json"),
            payloadHash: try row.string("payload_hash"),
            status: OutboxStatus(rawValue: try row.string("status")) ?? .queued,
            undoUntil: try row.optionalDate("undo_until"),
            scheduledAt: try row.optionalDate("scheduled_at"),
            timezoneID: try row.optionalString("timezone_id"),
            archiveAfterSend: try row.bool("archive_after_send"),
            followUpDueAt: try row.optionalDate("follow_up_due_at"),
            attemptCount: try row.int("attempt_count"),
            lastError: try row.optionalString("last_error"),
            createdAt: try row.date("created_at"),
            updatedAt: try row.date("updated_at")
        )
    }

    static func mapAgentGrantRow(_ row: SQLiteRow) throws -> AgentGrantRecord {
        AgentGrantRecord(
            id: try row.string("id"),
            clientName: try row.string("client_name"),
            permittedAccountIDs: decodeJSON([String].self, from: try row.string("permitted_account_ids_json"), fallback: []),
            scopes: decodeJSON([String].self, from: try row.string("scopes_json"), fallback: []),
            enabled: try row.bool("enabled"),
            createdAt: try row.date("created_at"),
            revokedAt: try row.optionalDate("revoked_at")
        )
    }
}
