#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation
import MailCore
import SQLite3
import Testing
@testable import MailStorage

@Suite("MailStorage Local Database Tests")
struct MailStorageTests {
    @Test("Schema migrations seed default inbox tabs and support multi-account isolation")
    func multiAccountFoldersAndTabs() async throws {
        let db = try MailDatabase()
        let versions = try await db.appliedMigrationVersions()
        #expect(versions == [1, 2, 3, 4, 5, 6, 7])

        let defaultTabs = try await db.fetchInboxTabs()
        #expect(defaultTabs.map(\.slug) == ["primary", "updates", "promotions"])

        let work = AccountRecord(
            id: "acc-work",
            provider: .gmail,
            displayName: "Work",
            email: "me@work.example",
            colorRGB: 0x4285F4,
            credentialRef: "kc-work"
        )
        let personal = AccountRecord(
            id: "acc-personal",
            provider: .icloud,
            displayName: "Personal",
            email: "me@icloud.example",
            colorRGB: 0x66C96D,
            credentialRef: "kc-personal"
        )
        try await db.upsertAccount(work)
        try await db.upsertAccount(personal)

        try await db.upsertIdentity(IdentityRecord(id: "id-work-1", accountID: "acc-work", address: "me@work.example", displayName: "Work Me", isDefault: true))
        try await db.upsertIdentity(IdentityRecord(id: "id-work-2", accountID: "acc-work", address: "alias@work.example", displayName: "Work Alias", isDefault: false))
        let identities = try await db.fetchIdentities(accountID: "acc-work")
        #expect(identities.count == 2)
        #expect(identities.first?.isDefault == true)

        let workInbox = FolderRecord(id: "f-work-inbox", accountID: "acc-work", providerID: "INBOX", name: "Inbox", role: .inbox, sortOrder: 0)
        let workArchive = FolderRecord(id: "f-work-archive", accountID: "acc-work", providerID: "[Gmail]/All Mail", name: "Archive", role: .archive, sortOrder: 1)
        let workSpam = FolderRecord(id: "f-work-spam", accountID: "acc-work", providerID: "[Gmail]/Spam", name: "Spam", role: .spam, sortOrder: 2)
        let personalInbox = FolderRecord(id: "f-pers-inbox", accountID: "acc-personal", providerID: "INBOX", name: "Inbox", role: .inbox, sortOrder: 0)
        let localArchive = FolderRecord(id: "f-local-vault", accountID: nil, providerID: "local/tax-2026", name: "Tax 2026", role: .local, isLocal: true, sortOrder: 10)

        for folder in [workInbox, workArchive, workSpam, personalInbox, localArchive] {
            try await db.upsertFolder(folder)
        }

        let workFolders = try await db.fetchFolders(accountID: "acc-work", includeLocal: true)
        #expect(workFolders.count == 4)
        #expect(workSpam.isHiddenFromAgents == true)
        #expect(localArchive.isLocal == true)

        let accounts = try await db.fetchAccounts()
        #expect(accounts.count == 2)
    }

    @Test("Multi-folder memberships, UIDVALIDITY reset, categories with override preservation, and tags")
    func foldersCategoriesTagsAndOverrides() async throws {
        let db = try MailDatabase()
        try await db.upsertAccount(AccountRecord(id: "acc-1", provider: .gmail, displayName: "Gmail", email: "user@gmail.com", credentialRef: "kc-1"))

        let inbox = FolderRecord(id: "f-inbox", accountID: "acc-1", providerID: "INBOX", name: "Inbox", role: .inbox, uidValidity: 100)
        let receiptsFolder = FolderRecord(id: "f-receipts", accountID: "acc-1", providerID: "Receipts", name: "Receipts", role: .label)
        let spam = FolderRecord(id: "f-spam", accountID: "acc-1", providerID: "SPAM", name: "Spam", role: .spam)
        try await db.upsertFolder(inbox)
        try await db.upsertFolder(receiptsFolder)
        try await db.upsertFolder(spam)

        // Store one message across two folders/labels without duplicating payload
        let msg = MessageRecord(
            id: "msg-1",
            accountID: "acc-1",
            threadID: "thr-1",
            internetMessageID: "<msg-1@example.com>",
            fromName: "Café Billing",
            fromAddress: "billing@cafe.example",
            to: [EmailParticipant(address: "user@gmail.com")],
            subject: "Invoice #404 — Café Supply",
            snippet: "Your invoice is attached.",
            textBody: "Please find your résumé and invoice attached for Q4.",
            isUnread: true,
            isFlagged: false,
            hasAttachments: true,
            byteSize: 2048
        )
        let attachmentData = Data("%PDF-1.4 test".utf8)
        let att = AttachmentRecord(id: "att-1", filename: "../../evil/invoice.pdf", mimeType: "application/pdf")
        #expect(att.filename == "invoice.pdf") // Path traversal sanitized

        let inlinePic = InlinePictureRecord(
            id: "pic-1",
            accountID: "acc-1",
            messageID: "msg-1",
            contentID: "logo@cafe.example",
            mimeType: "image/png",
            blobData: Data([0x89, 0x50, 0x4E, 0x47])
        )

        try await db.saveMessage(
            msg,
            threadCategory: "updates",
            providerThreadID: "gm-thr-1",
            folderMemberships: [
                (folderID: "f-inbox", providerUID: 42, uidValidity: 100, flagsBitmask: 0),
                (folderID: "f-receipts", providerUID: 7, uidValidity: 100, flagsBitmask: 0)
            ],
            attachments: [(record: att, data: attachmentData)],
            inlinePictures: [inlinePic]
        )

        // Check folder memberships & counts
        let foldersForMsg = try await db.fetchFolders(forMessageID: "msg-1")
        #expect(foldersForMsg.count == 2)
        let updatedInbox = try await db.fetchFolder(id: "f-inbox")
        #expect(updatedInbox?.totalCount == 1)
        #expect(updatedInbox?.unreadCount == 1)

        // Verify attachment & inline picture roundtrip
        let readAtt = try await db.readAttachmentData(attachmentID: "att-1")
        #expect(readAtt == attachmentData)
        let readInline = try await db.readInlinePictureData(messageID: "msg-1", contentID: "logo@cafe.example")
        #expect(readInline?.mimeType == "image/png")
        #expect(readInline?.data == Data([0x89, 0x50, 0x4E, 0x47]))

        // Tags on thread & FTS5 search by tag
        let financeTag = TagRecord(id: "tag-finance", accountID: nil, name: "Finance", colorRGB: 0x66C96D)
        let urgentTag = TagRecord(id: "tag-urgent", accountID: "acc-1", name: "Urgent", colorRGB: 0xEF5350)
        try await db.upsertTag(financeTag)
        try await db.upsertTag(urgentTag)
        try await db.assignTag("tag-finance", toThread: "thr-1", assignedBy: "user")
        try await db.assignTag("tag-urgent", toMessage: "msg-1", assignedBy: "rule")

        let threadTags = try await db.fetchTags(forThreadID: "thr-1")
        #expect(threadTags.map(\.name) == ["Finance"])
        let msgTags = try await db.fetchTags(forMessageID: "msg-1")
        #expect(Set(msgTags.map(\.name)) == ["Finance", "Urgent"])

        // Manual category override must survive automated re-classification
        try await db.setThreadCategory(threadID: "thr-1", category: "primary", isManualOverride: true)
        try await db.setThreadCategory(threadID: "thr-1", category: "promotions", isManualOverride: false)
        let thread = try await db.fetchThread(id: "thr-1")
        #expect(thread?.category == "primary")
        #expect(thread?.categoryOverride == true)

        // Spam message must be excluded from default search & inbox list
        let spamMsg = MessageRecord(
            id: "msg-spam",
            accountID: "acc-1",
            threadID: "thr-spam",
            fromAddress: "spammer@evil.test",
            subject: "Invoice winner!",
            textBody: "Claim your resume prize",
            isUnread: true
        )
        try await db.saveMessage(spamMsg, folderMemberships: [(folderID: "f-spam", providerUID: 1, uidValidity: 1, flagsBitmask: 0)])

        // Diacritic-insensitive FTS5 search ("resume" matches "résumé") + structured filters
        let parsedQuery = MailSearchQuery.parse("resume from:cafe has:attachment is:unread category:primary")
        let hits = try await db.searchMessages(query: parsedQuery)
        #expect(hits.count == 1)
        #expect(hits.first?.message.id == "msg-1")

        // Filter threads by tag
        let taggedThreads = try await db.fetchThreads(filter: ThreadListFilter(tagID: "tag-finance"))
        #expect(taggedThreads.map(\.id) == ["thr-1"])

        // UIDVALIDITY reset clears memberships cleanly while preserving message payload
        try await db.resetFolderUIDValidity(folderID: "f-inbox", newUIDValidity: 200)
        #expect(try await db.fetchMessage(id: "msg-1") != nil)
        let inboxAfterReset = try await db.fetchFolder(id: "f-inbox")
        #expect(inboxAfterReset?.uidValidity == 200)
        #expect(inboxAfterReset?.totalCount == 0)
    }

    @Test("Drafts, Outbox, Rules, Screener, Snoozes, Promises, AI, Tracking, and MCP Agent governance")
    func fullEcosystemTablesRoundtrip() async throws {
        let db = try MailDatabase()
        try await db.upsertAccount(AccountRecord(id: "acc-1", provider: .outlook, displayName: "Work", email: "user@work.com", credentialRef: "kc-1"))
        try await db.saveMessage(
            MessageRecord(id: "m-1", accountID: "acc-1", threadID: "t-1", fromAddress: "alice@partner.com", subject: "Contract", textBody: "I will send the signed PDF by Friday.")
        )

        // Screener & sender policies
        try await db.upsertSenderPolicy(SenderCategoryPolicy(accountID: "acc-1", addressOrDomain: "alice@partner.com", scope: "address", category: "primary", screenerState: .allowed, isTrusted: true, alwaysLoadImages: true))
        let policy = try await db.fetchSenderPolicy(address: "alice@partner.com", accountID: "acc-1")
        #expect(policy?.screenerState == .allowed)
        #expect(policy?.alwaysLoadImages == true)

        // Muted thread
        try await db.setThreadMuted(threadID: "t-1", accountID: "acc-1", muted: true, reason: "noisy")
        #expect(try await db.fetchThreads(filter: ThreadListFilter(includeMuted: false)).isEmpty)
        #expect(try await db.fetchThreads(filter: ThreadListFilter(includeMuted: true)).count == 1)

        // Drafts with optimistic revision check + server draft id + outbox + sent_drafts
        let draft = DraftRecord(id: "d-1", accountID: "acc-1", threadID: "t-1", kind: "reply", to: [EmailParticipant(address: "alice@partner.com")], subject: "Re: Contract", plainBody: "Thanks!", origin: "mcp:claude", revision: 1)
        try await db.saveDraft(draft)
        await #expect(throws: MailStorageError.self) {
            try await db.saveDraft(draft, expectedRevision: 99)
        }
        try await db.upsertServerDraftID(ServerDraftIDRecord(draftID: "d-1", accountID: "acc-1", serverDraftID: "graph-draft-1", lastSyncedRevision: 1))
        let job = OutboxJobRecord(id: "job-1", draftID: "d-1", accountID: "acc-1", payloadSnapshotJSON: "{}", payloadHash: "abc123", status: .undoWindow, undoUntil: Date().addingTimeInterval(10))
        try await db.upsertOutboxJob(job)
        try await db.recordSentDraft(SentDraftRecord(id: "sd-1", draftID: "d-1", accountID: "acc-1", outboxJobID: "job-1", internetMessageID: "<1@work.com>", cleanupStatus: "cleaned"))
        #expect(try await db.fetchOutboxJobs(statuses: [.undoWindow]).count == 1)

        // Signatures & Templates
        try await db.upsertSignature(SignatureRecord(id: "sig-1", accountID: "acc-1", name: "Default", htmlBody: "<p>Best</p>", plainBody: "Best"))
        try await db.upsertTemplate(TemplateRecord(id: "tpl-1", accountID: "acc-1", name: "Intro", subjectTemplate: "Hello", bodyTemplate: "Hi {{first_name}}"))
        #expect(try await db.fetchSignatures(accountID: "acc-1").count == 1)
        #expect(try await db.fetchTemplates(accountID: "acc-1").count == 1)

        // Rules & rule_verdicts idempotency
        try await db.upsertRule(RuleRecord(id: "rule-1", name: "File Contracts", conditionTreeJSON: "{}", actionsJSON: "[]", sortOrder: 1, version: 2))
        try await db.recordRuleVerdict(RuleVerdictRecord(ruleID: "rule-1", ruleVersion: 2, messageID: "m-1", matched: true, outcome: "matched_applied"))
        #expect(try await db.hasRuleExecuted(ruleID: "rule-1", ruleVersion: 2, messageID: "m-1") == true)
        #expect(try await db.hasRuleExecuted(ruleID: "rule-1", ruleVersion: 3, messageID: "m-1") == false)

        // Snoozes, Reminders, Promises, Autopilot
        try await db.upsertSnooze(SnoozeRecord(id: "snz-1", threadID: "t-1", accountID: "acc-1", wakeAt: Date().addingTimeInterval(-60)))
        #expect(try await db.fetchDueSnoozes().count == 1)
        try await db.upsertReminder(ReminderRecord(id: "rem-1", threadID: "t-1", accountID: "acc-1", dueAt: Date().addingTimeInterval(3600)))
        #expect(try await db.fetchActiveReminders(accountID: "acc-1").count == 1)
        try await db.upsertPromise(PromiseRecord(id: "prm-1", threadID: "t-1", messageID: "m-1", accountID: "acc-1", owner: "them", description: "Send signed PDF"))
        try await db.markPromiseDone(id: "prm-1")
        #expect(try await db.fetchPromises(accountID: "acc-1", status: "done").count == 1)
        try await db.upsertAutopilotItem(AutopilotItemRecord(id: "ap-1", threadID: "t-1", accountID: "acc-1", actionType: "draft_reply", draftID: "d-1", rationale: "Contract follow-up"))
        #expect(try await db.fetchAutopilotItems(accountID: "acc-1", status: "pending_review").count == 1)

        // AI summaries & writing profiles
        try await db.upsertSummary(ThreadSummaryRecord(threadID: "t-1", messageCountAtGen: 1, summaryMarkdown: "Waiting on signed PDF.", actionItems: ["Follow up Friday"], modelID: "apple-foundation"))
        #expect(try await db.fetchSummary(threadID: "t-1")?.actionItems == ["Follow up Friday"])
        try await db.upsertWritingProfile(WritingProfileRecord(accountID: "acc-1", toneSummary: "Concise & warm", greetingPatterns: ["Hi"], signoffPatterns: ["Best,"], sampleCount: 12))
        try await db.recordWritingLearned(WritingLearnedRecord(accountID: "acc-1", recipientAddress: "alice@partner.com", greeting: "Hi Alice,", signoff: "Best,"))
        #expect(try await db.fetchWritingProfile(accountID: "acc-1")?.sampleCount == 12)

        // Tracking, opens, receipts, notices, reactions
        try await db.upsertSentTracking(SentTrackingRecord(id: "trk-1", accountID: "acc-1", outboundMessageID: "m-1", expiresAt: Date().addingTimeInterval(86400)))
        try await db.recordMessageOpen(MessageOpenRecord(trackingID: "trk-1", accountID: "acc-1", messageID: "m-1", isProxy: false))
        try await db.recordMessageReceipt(MessageReceiptRecord(accountID: "acc-1", messageID: "m-1", recipientAddress: "alice@partner.com", status: "displayed"))
        try await db.recordReadNotice(ReadNoticeRecord(accountID: "acc-1", messageID: "m-1", recipientAddress: "alice@partner.com"))
        try await db.toggleReaction(MessageReactionRecord(accountID: "acc-1", messageID: "m-1", senderAddress: "alice@partner.com", emoji: "👍"))
        #expect(try await db.fetchReactions(messageID: "m-1").map(\.emoji) == ["👍"])

        // JMAP & Sync State
        try await db.upsertJMAPID(JMAPIDRecord(accountID: "acc-1", entityType: "email", localID: "m-1", jmapID: "M123", state: "s1"))
        #expect(try await db.resolveLocalID(accountID: "acc-1", entityType: "email", jmapID: "M123") == "m-1")
        try await db.upsertSyncState(SyncStateRecord(accountID: "acc-1", scope: "account", cursor: "c1", bytesCached: 4096))

        // MCP Agent settings, grants, requests, trusted replies, activity
        try await db.setAgentSetting(key: "mcp_enabled", valueJSON: "true")
        #expect(try await db.getAgentSetting(key: "mcp_enabled") == "true")
        try await db.upsertAgentGrant(AgentGrantRecord(id: "g-1", clientName: "Claude", permittedAccountIDs: ["acc-1"], scopes: ["read", "draft"]))
        try await db.upsertAgentRequest(AgentRequestRecord(id: "req-1", grantID: "g-1", actionType: "send_draft", accountID: "acc-1", targetRef: "d-1", payloadJSON: "{}", payloadHash: "hash1", expiresAt: Date().addingTimeInterval(600)))
        #expect(try await db.fetchPendingAgentRequests().count == 1)
        try await db.grantTrustedReply(AgentTrustReplyRecord(sessionID: "sess-1", accountID: "acc-1", threadID: "t-1", recipientAddress: "alice@partner.com", expiresAt: Date().addingTimeInterval(3600)))
        #expect(try await db.isReplyTrusted(sessionID: "sess-1", accountID: "acc-1", threadID: "t-1", recipients: ["alice@partner.com"]) == true)
        #expect(try await db.isReplyTrusted(sessionID: "sess-1", accountID: "acc-1", threadID: "t-1", recipients: ["alice@partner.com", "stranger@other.com"]) == false)
        try await db.logAgentActivity(AgentActivityRecord(actor: "mcp:claude", action: "create_draft", accountID: "acc-1", targetRefs: ["d-1"], outcome: "success"))
        #expect(try await db.fetchAgentActivity().count == 1)
    }

    @Test("Atomic account purge removes all account data, FTS entries, blobs, and revokes agent grants without affecting other accounts")
    func atomicAccountPurgeAndWALReader() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "MacMailTest-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = SymmetricKey(size: .bits256)

        let db = try MailDatabase(directoryURL: dir, encryptionKey: key)
        try await db.upsertAccount(AccountRecord(id: "acc-a", provider: .gmail, displayName: "A", email: "a@example.com", credentialRef: "kc-a"))
        try await db.upsertAccount(AccountRecord(id: "acc-b", provider: .fastmail, displayName: "B", email: "b@example.com", credentialRef: "kc-b"))

        try await db.saveMessage(
            MessageRecord(id: "m-a", accountID: "acc-a", threadID: "t-a", fromAddress: "x@example.com", subject: "Secret A", textBody: "Confidential alpha"),
            attachments: [(record: AttachmentRecord(id: "att-a", filename: "a.txt", mimeType: "text/plain"), data: Data("alpha".utf8))]
        )
        try await db.saveMessage(
            MessageRecord(id: "m-b", accountID: "acc-b", threadID: "t-b", fromAddress: "y@example.com", subject: "Keep B", textBody: "Bravo message", isUnread: true)
        )

        try await db.upsertAgentGrant(AgentGrantRecord(id: "g-a", clientName: "Cursor", permittedAccountIDs: ["acc-a"], scopes: ["read"]))
        try await db.upsertAgentRequest(AgentRequestRecord(id: "req-a", grantID: "g-a", actionType: "send_draft", accountID: "acc-a", targetRef: "d-a", payloadJSON: "{}", payloadHash: "h", expiresAt: Date().addingTimeInterval(600)))

        // Verify WAL read-only snapshot reader works concurrently on encrypted database
        try await db.walCheckpoint()
        let reader = try MailDatabaseReader(databaseURL: dir.appending(path: "mail.sqlite"), encryptionKey: key)
        #expect(try reader.fetchRecentThreads().count == 2)
        #expect(try reader.totalUnreadCount() == 2)

        let statsA = try await db.storageStats(forAccount: "acc-a")
        #expect(statsA.messageCount == 1)
        #expect(statsA.blobBytes > 0)

        // Purge account A
        try await db.purgeAccount(id: "acc-a")

        #expect(try await db.fetchAccount(id: "acc-a") == nil)
        #expect(try await db.fetchMessage(id: "m-a") == nil)
        #expect(try await db.searchMessages(query: MailSearchQuery(text: "alpha")).isEmpty)
        #expect(try await db.readAttachmentData(attachmentID: "att-a") == nil)

        let grants = try await db.fetchAgentGrants()
        #expect(grants.first?.enabled == false)
        #expect(grants.first?.permittedAccountIDs.isEmpty == true)
        #expect(try await db.fetchPendingAgentRequests().isEmpty)

        // Account B remains intact
        #expect(try await db.fetchAccount(id: "acc-b") != nil)
        #expect(try await db.fetchMessage(id: "m-b") != nil)
        #expect(try await db.searchMessages(query: MailSearchQuery(text: "bravo")).count == 1)
    }

    @Test("AttachmentBlobStore rejects path traversal")
    func blobStorePathTraversalGuard() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "BlobGuard-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AttachmentBlobStore(rootURL: root)
        #expect(throws: MailStorageError.self) {
            _ = try store.resolveURL(forRelativeRef: "../../etc/passwd")
        }
        #expect(AttachmentBlobStore.sanitizeFilename("../../secret/key.pem") == "key.pem")
    }

    @Test("AES-256-GCM encryption leaves zero plaintext on disk, rejects wrong keys, and migrates plaintext DBs")
    func databaseAndBlobEncryptionAtRest() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "MacMailEnc-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: dir) }

        let key = SymmetricKey(size: .bits256)
        let wrongKey = SymmetricKey(size: .bits256)
        let secretSubject = "TopSecretProjectPhoenix_9942"
        let secretBody = "SuperConfidentialPayload_XYZ_7781"
        let secretAttachment = Data("AttachmentSecretContent_4412".utf8)

        do {
            let db = try MailDatabase(directoryURL: dir, encryptionKey: key)
            #expect(await db.isEncrypted == true)
            try await db.upsertAccount(AccountRecord(id: "acc-enc", provider: .gmail, displayName: "Encrypted", email: "sec@example.com", credentialRef: "kc-sec"))
            try await db.saveMessage(
                MessageRecord(id: "msg-enc", accountID: "acc-enc", threadID: "thr-enc", fromAddress: "sender@example.com", subject: secretSubject, textBody: secretBody),
                attachments: [(record: AttachmentRecord(id: "att-enc", filename: "secret.txt", mimeType: "text/plain"), data: secretAttachment)]
            )
            try await db.walCheckpoint()
            try await db.vacuum()
        }

        // 1. Verify raw mail.sqlite and WAL on disk contain no SQLite magic header and no plaintext email content
        let dbURL = dir.appending(path: "mail.sqlite")
        let rawDBBytes = try Data(contentsOf: dbURL)
        #expect(rawDBBytes.prefix(16) != Data("SQLite format 3\0".utf8))
        #expect(rawDBBytes.range(of: Data(secretSubject.utf8)) == nil)
        #expect(rawDBBytes.range(of: Data(secretBody.utf8)) == nil)

        // 2. Verify raw attachment blob on disk contains no plaintext
        let blobEnumerator = FileManager.default.enumerator(at: dir.appending(path: "Blobs"), includingPropertiesForKeys: [.isRegularFileKey])
        var blobFileCount = 0
        while let fileURL = blobEnumerator?.nextObject() as? URL {
            let isFile = (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
            if isFile {
                blobFileCount += 1
                let rawBlob = try Data(contentsOf: fileURL)
                #expect(rawBlob.range(of: secretAttachment) == nil)
            }
        }
        #expect(blobFileCount == 1)

        // 3. Opening with the wrong key must fail
        #expect(throws: MailStorageError.self) {
            _ = try MailDatabase(directoryURL: dir, encryptionKey: wrongKey)
        }
        #expect(throws: MailStorageError.self) {
            let reader = try MailDatabaseReader(databaseURL: dbURL, encryptionKey: wrongKey)
            _ = try reader.fetchRecentThreads()
        }

        // 4. Reopening with the correct key restores full data + FTS5 + blobs
        let reopened = try MailDatabase(directoryURL: dir, encryptionKey: key)
        let hits = try await reopened.searchMessages(query: MailSearchQuery(text: "SuperConfidentialPayload_XYZ_7781"))
        #expect(hits.count == 1)
        #expect(hits.first?.message.subject == secretSubject)
        #expect(try await reopened.readAttachmentData(attachmentID: "att-enc") == secretAttachment)

        // 5. Legacy plaintext SQLite migration to encrypted format
        let legacyDir = FileManager.default.temporaryDirectory.appending(path: "MacMailLegacy-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: legacyDir) }
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        let legacyURL = legacyDir.appending(path: "mail.sqlite")

        var rawHandle: OpaquePointer?
        #expect(sqlite3_open(legacyURL.path, &rawHandle) == SQLITE_OK)
        #expect(sqlite3_exec(rawHandle, "CREATE TABLE legacy_note(id INTEGER PRIMARY KEY, body TEXT); INSERT INTO legacy_note VALUES(1, 'hello-legacy');", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawHandle)

        #expect(try Data(contentsOf: legacyURL).prefix(16) == Data("SQLite format 3\0".utf8))
        let migratedDB = try MailDatabase(directoryURL: legacyDir, encryptionKey: key)
        #expect(try await migratedDB.appliedMigrationVersions() == [1, 2, 3, 4, 5, 6, 7])
        #expect(try Data(contentsOf: legacyURL).prefix(16) != Data("SQLite format 3\0".utf8))
    }

    @Test("Minimal list metadata preserves already-downloaded full body across subsequent list refreshes")
    func minimalListSyncPreservesFullBody() async throws {
        let db = try MailDatabase()
        try await db.upsertAccount(AccountRecord(id: "acc-lazy", provider: .gmail, displayName: "Gmail", email: "me@gmail.com", credentialRef: "kc"))

        // 1. Minimal list sync stores header-only row with isBodyDownloaded = false
        let minimal = MessageRecord(
            id: "msg-lazy",
            accountID: "acc-lazy",
            threadID: "msg-lazy",
            fromAddress: "friend@example.com",
            subject: "Weekend plans",
            snippet: "",
            textBody: nil,
            htmlBodySanitized: nil,
            isUnread: true,
            isBodyDownloaded: false
        )
        try await db.saveMessage(minimal)
        let fetchedMinimal = try await db.fetchMessage(id: "msg-lazy")
        #expect(fetchedMinimal?.isBodyDownloaded == false)
        #expect(fetchedMinimal?.textBody == nil)

        // 2. User clicks email -> full body & attachment saved with isBodyDownloaded = true
        let full = MessageRecord(
            id: "msg-lazy",
            accountID: "acc-lazy",
            threadID: "msg-lazy",
            fromAddress: "friend@example.com",
            subject: "Weekend plans",
            snippet: "Let's meet Saturday at 10am.",
            textBody: "Let's meet Saturday at 10am by the park.",
            htmlBodySanitized: "<p>Let's meet Saturday at 10am by the park.</p>",
            isUnread: false,
            isBodyDownloaded: true,
            hasAttachments: true
        )
        try await db.saveMessage(
            full,
            attachments: [(record: AttachmentRecord(id: "att-lazy", filename: "map.pdf", mimeType: "application/pdf"), data: Data("PDF".utf8))]
        )

        // 3. Next minimal list refresh updates unread/flagged flags without wiping full body
        let refreshMinimal = MessageRecord(
            id: "msg-lazy",
            accountID: "acc-lazy",
            threadID: "msg-lazy",
            fromAddress: "friend@example.com",
            subject: "Weekend plans",
            snippet: "",
            textBody: nil,
            htmlBodySanitized: nil,
            isUnread: false,
            isFlagged: true,
            isBodyDownloaded: false
        )
        try await db.saveMessage(refreshMinimal)

        let preserved = try await db.fetchMessage(id: "msg-lazy")
        #expect(preserved?.isBodyDownloaded == true)
        #expect(preserved?.isFlagged == true)
        #expect(preserved?.textBody == "Let's meet Saturday at 10am by the park.")
        #expect(preserved?.htmlBodySanitized == "<p>Let's meet Saturday at 10am by the park.</p>")
        #expect(try await db.readAttachmentData(attachmentID: "att-lazy") == Data("PDF".utf8))
    }

    @Test("Senders table stores sender image, metadata, and tracks earliest first_received_at without double-counting")
    func sendersTableTracksAvatarAndFirstMessageReceived() async throws {
        let db = try MailDatabase()
        try await db.upsertAccount(AccountRecord(id: "acc-s", provider: .gmail, displayName: "Work", email: "me@work.com", credentialRef: "kc-s"))

        let tFirst = Date(timeIntervalSince1970: 1_700_000_000)
        let tSecond = Date(timeIntervalSince1970: 1_700_100_000)
        let tEvenEarlier = Date(timeIntervalSince1970: 1_699_900_000)

        let msg1 = MessageRecord(
            id: "s-msg-1",
            accountID: "acc-s",
            threadID: "s-msg-1",
            fromName: "Mint Billing",
            fromAddress: "Billing@Mint.com",
            subject: "First invoice",
            receivedAt: tFirst
        )
        try await db.saveMessage(msg1)
        try await db.recordSenderFromMessage(
            msg1,
            isNewMessage: false,
            avatarURL: "https://mint.com/logo.svg",
            avatarMimeType: "image/svg+xml",
            avatarSourceKind: "bimi_location",
            isVerifiedBIMI: true,
            unsubscribeURL: "https://mint.com/unsub?u=123",
            unsubscribeMailto: "mailto:unsub@mint.com",
            supportsOneClickUnsubscribe: true,
            listID: "<billing.mint.com>",
            category: "updates"
        )

        // Newer message from same sender updates last_received_at and message_count, keeps first_received_at
        let msg2 = MessageRecord(
            id: "s-msg-2",
            accountID: "acc-s",
            threadID: "s-msg-2",
            fromName: "Mint",
            fromAddress: "billing@mint.com",
            subject: "Second invoice",
            receivedAt: tSecond
        )
        try await db.saveMessage(msg2)

        // Re-saving msg2 must NOT double increment message_count
        try await db.saveMessage(msg2)

        var sender = try await db.fetchSender(email: "billing@mint.com", accountID: "acc-s")
        #expect(sender?.email == "billing@mint.com")
        #expect(sender?.domain == "mint.com")
        #expect(sender?.firstMessageID == "s-msg-1")
        #expect(sender?.firstReceivedAt == tFirst)
        #expect(sender?.lastMessageID == "s-msg-2")
        #expect(sender?.lastReceivedAt == tSecond)
        #expect(sender?.messageCount == 2)
        #expect(sender?.isVerifiedBIMI == true)
        #expect(sender?.avatarURL == "https://mint.com/logo.svg")
        #expect(sender?.unsubscribeURL == "https://mint.com/unsub?u=123")
        #expect(sender?.unsubscribeMailto == "mailto:unsub@mint.com")
        #expect(sender?.supportsOneClickUnsubscribe == true)
        #expect(sender?.listID == "<billing.mint.com>")
        #expect(sender?.preferredUnsubscribeURL == URL(string: "https://mint.com/unsub?u=123"))

        // Mark unsubscribed and verify persistence
        try await db.markSenderUnsubscribed(email: "billing@mint.com", accountID: "acc-s")
        sender = try await db.fetchSender(email: "billing@mint.com", accountID: "acc-s")
        #expect(sender?.unsubscribedAt != nil)

        // Backfilling an older historical message updates first_received_at & first_message_id
        let olderMsg = MessageRecord(
            id: "s-msg-0",
            accountID: "acc-s",
            threadID: "s-msg-0",
            fromName: "Mint",
            fromAddress: "billing@mint.com",
            subject: "Welcome to Mint",
            receivedAt: tEvenEarlier
        )
        try await db.saveMessage(olderMsg)

        // Cache downloaded avatar image bytes for sender
        let avatarBytes = Data("<svg>logo</svg>".utf8)
        try await db.saveSenderAvatar(
            email: "billing@mint.com",
            accountID: "acc-s",
            url: "https://mint.com/logo.svg",
            mimeType: "image/svg+xml",
            imageData: avatarBytes,
            sourceKind: "bimi_location"
        )

        sender = try await db.fetchSender(email: "billing@mint.com", accountID: "acc-s")
        #expect(sender?.firstMessageID == "s-msg-0")
        #expect(sender?.firstReceivedAt == tEvenEarlier)
        #expect(sender?.lastMessageID == "s-msg-2")
        #expect(sender?.messageCount == 3)
        let loadedAvatar = try await db.readSenderAvatarData(email: "billing@mint.com", accountID: "acc-s")
        #expect(loadedAvatar?.mimeType == "image/svg+xml")
        #expect(loadedAvatar?.data == avatarBytes)

        // Update policy & query first-time senders
        try await db.updateSenderPolicy(email: "billing@mint.com", accountID: "acc-s", screenerState: .allowed, isTrusted: true, alwaysLoadImages: true)
        let firstSenders = try await db.fetchFirstTimeSenders(accountID: "acc-s")
        #expect(firstSenders.count == 1)
        #expect(firstSenders.first?.screenerState == .allowed)
        #expect(firstSenders.first?.alwaysLoadImages == true)
    }

    @Test("Batched message save and snapshot fetch return latest messages, attachments, and tags")
    func batchedSaveAndThreadSnapshots() async throws {
        let db = try MailDatabase()
        try await db.upsertAccount(AccountRecord(id: "acc-b", provider: .gmail, displayName: "Work", email: "me@work.com", credentialRef: "kc-b"))
        try await db.upsertFolder(FolderRecord(id: "acc-b:inbox", accountID: "acc-b", providerID: "INBOX", name: "Inbox", role: .inbox))
        let tag = TagRecord(id: "tag-vip", accountID: "acc-b", name: "VIP", colorRGB: 0xFF0000)
        try await db.upsertTag(tag)

        let msg1 = MessageRecord(
            id: "b-msg-1",
            accountID: "acc-b",
            threadID: "b-thread-1",
            fromName: "Alice",
            fromAddress: "alice@example.com",
            subject: "Hello",
            snippet: "First",
            hasAttachments: true,
            receivedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let msg2 = MessageRecord(
            id: "b-msg-2",
            accountID: "acc-b",
            threadID: "b-thread-1",
            fromName: "Bob",
            fromAddress: "bob@example.com",
            subject: "Re: Hello",
            snippet: "Latest",
            hasAttachments: true,
            receivedAt: Date(timeIntervalSince1970: 1_700_000_100)
        )
        let att = AttachmentRecord(id: "att-b-2", messageID: "b-msg-2", filename: "spec.pdf", mimeType: "application/pdf", byteSize: 4)
        let batchResult = try await db.saveMessagesBatch([
            PersistedMessageBatchItem(
                message: msg1,
                threadCategory: "primary",
                folderMemberships: [(folderID: "acc-b:inbox", providerUID: 1, uidValidity: nil, flagsBitmask: 0)],
                attachments: [],
                inlinePictures: [],
                senderAvatarURL: nil,
                senderAvatarMimeType: nil,
                senderAvatarData: nil,
                senderAvatarSourceKind: nil,
                isVerifiedBIMI: false
            ),
            PersistedMessageBatchItem(
                message: msg2,
                threadCategory: "primary",
                folderMemberships: [(folderID: "acc-b:inbox", providerUID: 2, uidValidity: nil, flagsBitmask: 0)],
                attachments: [(record: att, data: Data("test".utf8))],
                inlinePictures: [],
                senderAvatarURL: nil,
                senderAvatarMimeType: nil,
                senderAvatarData: nil,
                senderAvatarSourceKind: nil,
                isVerifiedBIMI: false
            )
        ])
        #expect(batchResult.senders.count == 2)

        try await db.assignTag(tag.id, toThread: "b-thread-1")
        let snapshots = try await db.fetchThreadListSnapshots(filter: ThreadListFilter(accountIDs: ["acc-b"]))
        #expect(snapshots.count == 1)
        #expect(snapshots.first?.latestMessage.id == "b-msg-2")
        #expect(snapshots.first?.attachments.map(\.filename) == ["spec.pdf"])
        #expect(snapshots.first?.tags.map(\.id) == ["tag-vip"])
    }

    // MARK: - Real Threading (RD-01)

    /// Makes a minimal persisted batch item for one message.
    private func threadingItem(_ message: MessageRecord, folderID: String) -> PersistedMessageBatchItem {
        PersistedMessageBatchItem(
            message: message,
            threadCategory: "primary",
            folderMemberships: [(folderID: folderID, providerUID: nil, uidValidity: nil, flagsBitmask: 0)],
            attachments: [],
            inlinePictures: [],
            senderAvatarURL: nil,
            senderAvatarMimeType: nil,
            senderAvatarData: nil,
            senderAvatarSourceKind: nil,
            isVerifiedBIMI: false
        )
    }

    @Test("Thread assignment collapses a three-message conversation into one list thread")
    func threadAssignmentGroupsConversation() async throws {
        let db = try MailDatabase()
        try await db.upsertAccount(AccountRecord(id: "acc-t", provider: .gmail, displayName: "T", email: "t@example.com", credentialRef: "kc-t"))
        try await db.upsertFolder(FolderRecord(id: "acc-t:inbox", accountID: "acc-t", providerID: "INBOX", name: "Inbox", role: .inbox))

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let root = MessageRecord(
            id: "t-msg-1", accountID: "acc-t", threadID: "t-msg-1",
            internetMessageID: "root@x", fromAddress: "root@example.com",
            subject: "Kickoff", snippet: "root",
            receivedAt: base
        )
        let reply = MessageRecord(
            id: "t-msg-2", accountID: "acc-t", threadID: "t-msg-2",
            internetMessageID: "r1@x", inReplyTo: "root@x", references: ["root@x"],
            fromAddress: "replier@example.com",
            subject: "Re: Kickoff", snippet: "reply", receivedAt: base + 60
        )
        let nested = MessageRecord(
            id: "t-msg-3", accountID: "acc-t", threadID: "t-msg-3",
            internetMessageID: "r2@x", inReplyTo: "r1@x", references: ["root@x", "r1@x"],
            fromAddress: "nested@example.com",
            subject: "Re: Kickoff", snippet: "nested", receivedAt: base + 120
        )

        // Root arrives in its own batch, as a real sync would deliver it.
        try await db.saveMessagesBatch([threadingItem(root, folderID: "acc-t:inbox")])

        // Reply and nested reply arrive together and must adopt the root's thread.
        let prior = try await db.fetchThreadingIndexes(accountID: "acc-t")
        let assignment = ThreadAssigner.assign(
            [reply, nested].map { message in
                ThreadAssigner.Incoming(
                    messageID: message.id, accountID: message.accountID, subject: message.subject,
                    internetMessageID: message.internetMessageID, inReplyTo: message.inReplyTo,
                    references: message.references, receivedAt: message.receivedAt
                )
            },
            prior: prior
        )
        let threadByMessageID = Dictionary(
            assignment.assignments.map { ($0.messageID, $0.threadID) },
            uniquingKeysWith: { _, rhs in rhs }
        )
        let rethreaded = [reply, nested].map { message in
            threadingItem(
                message.withThreadID(threadByMessageID[message.id] ?? message.threadID),
                folderID: "acc-t:inbox"
            )
        }
        try await db.saveMessagesBatch(rethreaded)

        // A mailbox of 3 related messages shows 1 thread in the list.
        let snapshots = try await db.fetchThreadListSnapshots(filter: ThreadListFilter(accountIDs: ["acc-t"]))
        #expect(snapshots.count == 1)
        #expect(snapshots.first?.thread.messageCount == 3)
        let grouped = try await db.fetchThreadMessages(containingMessageID: "t-msg-3")
        #expect(grouped.map(\.id) == ["t-msg-1", "t-msg-2", "t-msg-3"])

        // A late-arriving parent (reply was persisted first scenario) merges back.
        let orphan = MessageRecord(
            id: "t-msg-4", accountID: "acc-t", threadID: "t-msg-4",
            internetMessageID: "orphan@x", inReplyTo: "lost@x",
            fromAddress: "orphan@example.com",
            subject: "Re: Kickoff", snippet: "orphan", receivedAt: base + 180
        )
        try await db.saveMessagesBatch([threadingItem(orphan, folderID: "acc-t:inbox")])
        try await db.reassignThread(from: "t-msg-4", to: root.threadID)
        let merged = try await db.fetchThreadMessages(containingMessageID: "t-msg-1")
        #expect(merged.count == 4)
    }

    @Test("Cross-account threads never merge and orphan replies stay isolated")
    func threadAssignmentAccountIsolation() async throws {
        let db = try MailDatabase()
        try await db.upsertAccount(AccountRecord(id: "acc-a", provider: .icloud, displayName: "A", email: "a@example.com", credentialRef: "kc-a"))
        try await db.upsertAccount(AccountRecord(id: "acc-b", provider: .outlook, displayName: "B", email: "b@example.com", credentialRef: "kc-b"))
        try await db.upsertFolder(FolderRecord(id: "acc-a:inbox", accountID: "acc-a", providerID: "INBOX", name: "Inbox", role: .inbox))
        try await db.upsertFolder(FolderRecord(id: "acc-b:inbox", accountID: "acc-b", providerID: "INBOX", name: "Inbox", role: .inbox))

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        // Same subject + same Message-ID in two accounts: must stay separate threads.
        try await db.saveMessagesBatch([
            threadingItem(MessageRecord(
                id: "x-msg-1", accountID: "acc-a", threadID: "x-msg-1",
                internetMessageID: "same@x", fromAddress: "a@example.com",
                subject: "Budget", snippet: "a", receivedAt: base
            ), folderID: "acc-a:inbox"),
            threadingItem(MessageRecord(
                id: "x-msg-2", accountID: "acc-b", threadID: "x-msg-2",
                internetMessageID: "same@x", fromAddress: "b@example.com",
                subject: "Budget", snippet: "b", receivedAt: base + 1
            ), folderID: "acc-b:inbox")
        ])

        // Orphan reply in acc-a: parent never seen, keeps its own thread.
        try await db.saveMessagesBatch([
            threadingItem(MessageRecord(
                id: "x-msg-3", accountID: "acc-a", threadID: "x-msg-3",
                internetMessageID: "orphan@x", inReplyTo: "missing@x",
                fromAddress: "orphan@example.com",
                subject: "Re: Budget", snippet: "orphan", receivedAt: base + 2
            ), folderID: "acc-a:inbox")
        ])
        try await db.reconcileThreadChains(accountID: "acc-a")

        let aThreads = try await db.fetchThreadListSnapshots(filter: ThreadListFilter(accountIDs: ["acc-a"]))
        let bThreads = try await db.fetchThreadListSnapshots(filter: ThreadListFilter(accountIDs: ["acc-b"]))
        #expect(aThreads.count == 2) // root + orphan reply
        #expect(bThreads.count == 1)
        #expect(aThreads.map(\.thread.id).contains("x-msg-3"))
        #expect(bThreads.first?.thread.id == "x-msg-2")
    }

    /// Characterization test for the widget defect recorded in
    /// `Docs/SurveyVerification.md` finding 3: with no app group configured,
    /// `defaultContainerURL()` resolves *inside the calling process's* sandbox
    /// container. The widget extension therefore reads its own (empty) support
    /// directory, never the app's database. Phase 4 (SYS-01) fixes this by
    /// adding an app-group entitlement and passing `appGroupID:` — this
    /// expectation must be flipped deliberately at that point.
    @Test("defaultContainerURL without an app group falls back to the calling process's Application Support")
    func testDefaultContainerURLFallsBackToProcessLocalApplicationSupport() throws {
        #if canImport(Darwin)
        let url = MailDatabase.defaultContainerURL()
        let standardURL = URL.applicationSupportDirectory
            .appending(path: "MacMail", directoryHint: .isDirectory)
        #expect(url.standardizedFileURL == standardURL.standardizedFileURL)
        // The shared-container branch is only reachable when an app group ID
        // is supplied; the no-argument call used by the widget must never
        // produce a group path.
        #expect(!url.path(percentEncoded: false).contains("Shared/AppGroup"))
        #else
        // Non-Darwin (local test runs only): pins the XDG-style fallback.
        let url = MailDatabase.defaultContainerURL()
        #expect(url.path.hasSuffix("MacMail"))
        #endif
    }

    // MARK: - Server-Truth Mutations (INB-07)

    @Test("Pending mutation queue persists, fails, retries, and drains in order")
    func pendingServerMutationQueueLifecycle() async throws {
        let db = try MailDatabase()
        #expect(try await db.appliedMigrationVersions() == [1, 2, 3, 4, 5, 6, 7])

        let first = PendingServerMutationRecord(
            accountID: "acc-q", messageID: "acc-q:10", providerUID: 10,
            kind: .markFlagged, createdAt: Date(timeIntervalSince1970: 100)
        )
        let second = PendingServerMutationRecord(
            accountID: "acc-q", messageID: "acc-q:11", providerUID: 11,
            kind: .moveToTrash, createdAt: Date(timeIntervalSince1970: 200)
        )
        try await db.enqueuePendingServerMutation(first)
        try await db.enqueuePendingServerMutation(second)

        var queue = try await db.fetchPendingServerMutations(accountID: "acc-q")
        #expect(queue.map(\.kind) == [.markFlagged, .moveToTrash])
        #expect(try await db.countPendingServerMutations(accountID: "acc-q") == 2)

        // A failed server attempt is recorded and stays queued.
        try await db.recordPendingServerMutationFailure(id: first.id, error: "connection dropped")
        queue = try await db.fetchPendingServerMutations(accountID: "acc-q")
        #expect(queue.first?.attemptCount == 1)
        #expect(queue.first?.lastError == "connection dropped")

        // Success drains the entry.
        try await db.dequeuePendingServerMutation(id: first.id)
        queue = try await db.fetchPendingServerMutations(accountID: "acc-q")
        #expect(queue.map(\.id) == [second.id])

        // Account purge removes the whole spool.
        try await db.deletePendingServerMutations(accountID: "acc-q")
        #expect(try await db.countPendingServerMutations(accountID: "acc-q") == 0)
    }

    @Test("Mutation planner supersedes older records for the same message and keeps unaddressable ones queued")
    func serverMutationPlannerSupersedesAndDefers() {
        let flag = PendingServerMutationRecord(
            id: "m1", accountID: "acc-q", messageID: "acc-q:10", providerUID: 10,
            kind: .markFlagged, createdAt: Date(timeIntervalSince1970: 100)
        )
        let trash = PendingServerMutationRecord(
            id: "m2", accountID: "acc-q", messageID: "acc-q:10", providerUID: 10,
            kind: .moveToTrash, createdAt: Date(timeIntervalSince1970: 200)
        )
        let unaddressable = PendingServerMutationRecord(
            id: "m3", accountID: "acc-q", messageID: "acc-q:12", providerUID: nil,
            kind: .markRead, createdAt: Date(timeIntervalSince1970: 300)
        )
        let otherMessage = PendingServerMutationRecord(
            id: "m4", accountID: "acc-q", messageID: "acc-q:11", providerUID: 11,
            kind: .markUnflagged, createdAt: Date(timeIntervalSince1970: 400)
        )

        let plan = ServerMutationPlanner.plan(for: [flag, trash, unaddressable, otherMessage])
        // flag is folded into trash for the same message; the unaddressable
        // record is kept queued for a UID-bearing retry.
        #expect(plan.supersededRecordIDs == ["m1"])
        #expect(plan.operations.map(\.recordID) == ["m2", "m3", "m4"])
    }
}
