import Foundation
import MailCore
import MailStorage
import Observation

/// MainActor bridge between MacMail's SwiftUI views (`LinkedAccounts`, `ComposeStore`, `InboxView`)
/// and the local SQLite store (`MailDatabase`).
@MainActor @Observable
final class LocalMailStore {
    static let shared = LocalMailStore()

    let database: MailDatabase?
    private(set) var initializationError: String?
    private(set) var tags: [TagRecord] = []
    private(set) var categories: [InboxTabRecord] = []
    private(set) var threadTagsByThreadID: [String: [TagRecord]] = [:]
    private(set) var threadCategoryByThreadID: [String: String] = [:]
    private(set) var sendersByKey: [String: SenderRecord] = [:]

    init(directoryURL: URL? = nil) {
        do {
            // SYS-01 (Docs/SurveyVerification.md finding 3): the shared store
            // lives in the app-group container so the widget can read it, with
            // a one-time migration from the pre-Phase-4 process-local location.
            let directory = directoryURL
                ?? MailDatabase.defaultContainerURL(appGroupID: MailDatabase.sharedAppGroupID)
            if directoryURL == nil {
                try DatabaseStoreMigrator.migrateLegacyStoreIfNeeded(
                    source: MailDatabase.defaultContainerURL(),
                    destination: directory
                )
            }
            let key = try SharedDatabaseKeyStore.loadOrCreateKey(appGroupID: MailDatabase.sharedAppGroupID)
            self.database = try MailDatabase(directoryURL: directory, encryptionKey: key)
        } catch {
            self.database = nil
            self.initializationError = error.localizedDescription
        }
    }

    init(database: MailDatabase) {
        self.database = database
    }

    func refreshMetadata() async {
        guard let database else { return }
        do {
            let loadedTags = try await database.fetchTags()
            let loadedCategories = try await database.fetchInboxTabs()
            let loadedSenders = try await database.fetchSenders(limit: 1000)
            self.tags = loadedTags
            self.categories = loadedCategories
            var map: [String: SenderRecord] = [:]
            for sender in loadedSenders {
                if let accountID = sender.accountID {
                    map["\(accountID)|\(sender.email)"] = sender
                }
                if map[sender.email] == nil {
                    map[sender.email] = sender
                }
            }
            self.sendersByKey = map
        } catch {
            self.initializationError = error.localizedDescription
        }
    }

    func senderRecord(for email: String, accountID: String? = nil) -> SenderRecord? {
        let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        if let accountID, let exact = sendersByKey["\(accountID)|\(normalized)"] {
            return exact
        }
        return sendersByKey[normalized]
    }

    func loadSenderAvatarData(email: String, accountID: String? = nil) async -> (mimeType: String, data: Data)? {
        guard let database else { return nil }
        return try? await database.readSenderAvatarData(email: email, accountID: accountID)
    }

    func cacheSenderAvatar(
        email: String,
        accountID: String?,
        url: URL?,
        mimeType: String,
        imageData: Data,
        sourceKind: String
    ) async {
        guard let database else { return }
        let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        try? await database.saveSenderAvatar(
            email: normalized,
            accountID: accountID,
            url: url?.absoluteString,
            mimeType: mimeType,
            imageData: imageData,
            sourceKind: sourceKind
        )
        if let updated = try? await database.fetchSender(email: normalized, accountID: accountID) {
            if let acc = updated.accountID {
                sendersByKey["\(acc)|\(updated.email)"] = updated
            }
            sendersByKey[updated.email] = updated
        }
    }

    func markSenderUnsubscribed(email: String, accountID: String?) async {
        guard let database else { return }
        let normalized = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return }
        try? await database.markSenderUnsubscribed(email: normalized, accountID: accountID)
        if let updated = try? await database.fetchSender(email: normalized, accountID: accountID) {
            if let acc = updated.accountID {
                sendersByKey["\(acc)|\(updated.email)"] = updated
            }
            sendersByKey[updated.email] = updated
        }
    }

    // MARK: - Accounts & Legacy Migration

    func migrateAndSyncAccounts(
        _ accounts: [MailIdentity],
        replyQueue: Set<String>,
        archivedIDs: Set<String>,
        trashedIDs: Set<String>,
        snoozedUntil: [String: Date],
        flagOverrides: [String: Bool],
        readOverrides: [String: Bool]
    ) async {
        guard let database else { return }
        var failures: [String] = []
        func record(_ label: String, _ error: Error) {
            failures.append("\(label): \(error.localizedDescription)")
        }
        for account in accounts {
            await persistAccount(account)
        }
        // Mirror legacy flags/queues for any threads already in SQLite.
        // Failures surface instead of vanishing (spec: no silent try?).
        for id in replyQueue {
            do { try await database.setThreadNeedsReply(threadID: id, needsReply: true) }
            catch { record("Reply-queue mirror", error) }
        }
        for (id, flagged) in flagOverrides {
            do { try await database.setThreadFlagged(threadID: id, flagged: flagged) }
            catch { record("Flag mirror", error) }
        }
        for (id, unread) in readOverrides {
            do { try await database.setThreadUnread(threadID: id, unread: unread) }
            catch { record("Read mirror", error) }
        }
        for id in archivedIDs {
            do {
                guard let accountID = id.split(separator: ":").first.map(String.init),
                      let archiveFolder = try await database.findFolder(accountID: accountID, role: .archive),
                      let inboxFolder = try await database.findFolder(accountID: accountID, role: .inbox) else { continue }
                try await database.moveThread(id, fromFolderID: inboxFolder.id, toFolderID: archiveFolder.id)
            } catch { record("Archive mirror", error) }
        }
        for id in trashedIDs {
            do {
                guard let accountID = id.split(separator: ":").first.map(String.init),
                      let trashFolder = try await database.findFolder(accountID: accountID, role: .trash),
                      let inboxFolder = try await database.findFolder(accountID: accountID, role: .inbox) else { continue }
                try await database.moveThread(id, fromFolderID: inboxFolder.id, toFolderID: trashFolder.id)
            } catch { record("Trash mirror", error) }
        }
        for (id, wakeAt) in snoozedUntil {
            do {
                guard let accountID = id.split(separator: ":").first.map(String.init) else { continue }
                try await database.upsertSnooze(SnoozeRecord(id: "snooze-\(id)", threadID: id, accountID: accountID, wakeAt: wakeAt))
            } catch { record("Snooze mirror", error) }
        }
        if !failures.isEmpty {
            initializationError = "Legacy state migration was incomplete — " + failures.joined(separator: "; ")
        }
        await refreshMetadata()
    }

    func persistAccount(_ identity: MailIdentity) async {
        guard let database else { return }
        let provider = MailProviderKind(rawValue: identity.provider.rawValue) ?? .imap
        let record = AccountRecord(
            id: identity.id,
            provider: provider,
            displayName: identity.name,
            email: identity.address,
            colorRGB: identity.setup?.color ?? defaultColor(for: identity.provider),
            credentialRef: identity.credentialKey,
            smtpCredentialRef: identity.smtpCredentialKey,
            oauthClientID: identity.oauthClientID,
            username: identity.setup?.username,
            smtpUsername: identity.setup?.smtpUsername,
            imapHost: identity.setup?.incomingHost,
            imapPort: identity.setup?.incomingPort,
            imapTLS: (identity.setup?.incomingSecurity ?? .implicitTLS).rawValue,
            smtpHost: identity.setup?.outgoingHost,
            smtpPort: identity.setup?.outgoingPort,
            smtpTLS: (identity.setup?.outgoingSecurity
                ?? (identity.provider == .icloud ? .startTLS : .implicitTLS)).rawValue,
            includeInUnified: identity.setup?.includeInUnifiedInbox ?? true
        )
        do {
            try await database.upsertAccount(record)
            try await database.upsertIdentity(
                IdentityRecord(
                    id: "\(identity.id)-default",
                    accountID: identity.id,
                    address: identity.address,
                    displayName: identity.name,
                    isDefault: true,
                    verified: true
                )
            )
            let defaults: [(String, String, FolderRole, Int)] = [
                ("INBOX", "Inbox", .inbox, 0),
                ("Sent", "Sent", .sent, 1),
                ("Drafts", "Drafts", .drafts, 2),
                ("Archive", "Archive", .archive, 3),
                ("Trash", "Trash", .trash, 4),
                ("Spam", "Spam", .spam, 5)
            ]
            for (providerID, name, role, order) in defaults {
                try await database.upsertFolder(
                    FolderRecord(
                        id: "\(identity.id):\(role.rawValue)",
                        accountID: identity.id,
                        providerID: providerID,
                        name: name,
                        role: role,
                        sortOrder: order
                    )
                )
            }
        } catch {
            initializationError = error.localizedDescription
        }
    }

    func purgeAccount(id: String) async {
        guard let database else { return }
        try? await database.purgeAccount(id: id)
        await refreshMetadata()
    }

    // MARK: - Ingest observers (Phase 3: rules, follow-ups)

    /// A message that just persisted successfully, with its final thread
    /// assignment and heuristic category. Observers (rules engine, follow-up
    /// coordinator) react on the main actor.
    struct IngestedMessage: Sendable {
        var record: MessageRecord
        var threadID: String
        var category: String
    }

    private var ingestObservers: [UUID: @Sendable ([IngestedMessage]) -> Void] = [:]

    func addIngestObserver(_ handler: @escaping @Sendable ([IngestedMessage]) -> Void) -> UUID {
        let id = UUID()
        ingestObservers[id] = handler
        return id
    }

    func removeIngestObserver(_ id: UUID) {
        ingestObservers.removeValue(forKey: id)
    }

    private func notifyIngestObservers(_ items: [PersistedMessageBatchItem], prepared: [(item: PersistedMessageBatchItem, threadID: String, category: String)]) {
        guard !ingestObservers.isEmpty, !items.isEmpty else { return }
        let ingested = zip(items, prepared).map { item, entry in
            IngestedMessage(record: item.message, threadID: item.message.threadID, category: entry.category)
        }
        for handler in ingestObservers.values {
            handler(ingested)
        }
    }

    // MARK: - Envelopes Persistence & Cached Queries

    func persistEnvelopes(_ envelopes: [InboxEnvelope], for account: MailIdentity, folderRole: FolderRole = .inbox) async {
        guard let database, !envelopes.isEmpty else { return }
        let folderID = "\(account.id):\(folderRole.rawValue)"
        if (try? await database.fetchFolder(id: folderID)) == nil {
            await persistAccount(account)
        }

        let prepared = await Task.detached(priority: .utility) { () -> [(item: PersistedMessageBatchItem, threadID: String, category: String)] in
            var output: [(PersistedMessageBatchItem, String, String)] = []
            output.reserveCapacity(envelopes.count)
            for envelope in envelopes {
                let senderParsed = MIMEParser.parseParticipantList(envelope.sender).first
                    ?? EmailParticipant(name: envelope.sender, address: envelope.replyAddress)
                let toList = MIMEParser.parseParticipantList(envelope.toAddresses)
                let ccList = MIMEParser.parseParticipantList(envelope.ccAddresses)
                let replyToList = MIMEParser.parseParticipantList(envelope.replyAddress)
                let received = envelope.received ?? .now
                let category = Self.classifyCategoryStatic(for: envelope)

                let report = EmailHeaderAnalyzer.analyze(
                    headers: envelope.rawHeaders,
                    fromAddress: senderParsed.address.isEmpty ? envelope.sender : senderParsed.address,
                    replyToAddresses: replyToList.map(\.address)
                )

                let message = MessageRecord(
                    id: envelope.id,
                    accountID: envelope.accountID,
                    threadID: envelope.id,
                    providerMessageID: envelope.id,
                    internetMessageID: envelope.internetMessageID,
                    inReplyTo: envelope.inReplyTo,
                    references: envelope.references,
                    fromName: senderParsed.name,
                    fromAddress: senderParsed.address.isEmpty ? envelope.sender : senderParsed.address,
                    replyTo: replyToList,
                    to: toList,
                    cc: ccList,
                    subject: envelope.subject,
                    snippet: envelope.snippet,
                    textBody: envelope.body,
                    htmlBodySanitized: envelope.htmlBody,
                    rawHeaders: envelope.rawHeaders,
                    listUnsubscribe: report.unsubscribeHTTP?.absoluteString ?? report.unsubscribeMailto?.absoluteString,
                    isUnread: envelope.unread,
                    isFlagged: envelope.flagged,
                    isSubscription: envelope.subscription || report.hasUnsubscribeOption,
                    isBodyDownloaded: envelope.hasFullBody,
                    hasAttachments: !envelope.attachments.isEmpty,
                    byteSize: (envelope.body?.utf8.count ?? 0) + (envelope.htmlBody?.utf8.count ?? 0),
                    sentAt: received,
                    receivedAt: received
                )

                let attachmentPairs: [(record: AttachmentRecord, data: Data?)] = envelope.attachments.map { att in
                    (
                        AttachmentRecord(
                            id: att.id,
                            messageID: envelope.id,
                            filename: att.filename,
                            mimeType: att.mimeType,
                            byteSize: att.byteSize,
                            downloadStatus: att.data == nil ? "pending" : "ready"
                        ),
                        att.data
                    )
                }

                let inlinePics: [InlinePictureRecord] = envelope.inlineImages.map { cid, res in
                    InlinePictureRecord(
                        id: "\(envelope.id):cid:\(cid)",
                        accountID: envelope.accountID,
                        messageID: envelope.id,
                        contentID: cid,
                        mimeType: res.mimeType,
                        blobData: res.data
                    )
                }

                var avatarURL: String?
                var avatarMime: String?
                var avatarData: Data?
                var avatarKind: String?
                if let src = report.avatarSource {
                    switch src {
                    case .embedded(let data, let mime):
                        avatarData = data
                        avatarMime = mime
                        avatarKind = mime.lowercased().contains("svg") ? "bimi_indicator" : "face"
                    case .url(let url):
                        avatarURL = url.absoluteString
                        avatarKind = url.pathExtension.lowercased() == "svg" ? "bimi_location" : "header_url"
                    }
                }

                let item = PersistedMessageBatchItem(
                    message: message,
                    threadCategory: category,
                    folderMemberships: [(folderID: folderID, providerUID: envelope.providerUID.map(Int64.init), uidValidity: nil, flagsBitmask: 0)],
                    attachments: attachmentPairs,
                    inlinePictures: inlinePics,
                    senderAvatarURL: avatarURL,
                    senderAvatarMimeType: avatarMime,
                    senderAvatarData: avatarData,
                    senderAvatarSourceKind: avatarKind,
                    isVerifiedBIMI: report.isVerifiedSender && report.avatarSource != nil,
                    unsubscribeURL: report.unsubscribeHTTP?.absoluteString,
                    unsubscribeMailto: report.unsubscribeMailto?.absoluteString,
                    supportsOneClickUnsubscribe: report.supportsOneClickUnsubscribe,
                    listID: report.listID
                )
                output.append((item, envelope.id, category))
            }
            return output
        }.value

        // Real threading (RD-01): assign every message in the batch to a
        // thread — reply chains first, normalized-subject fallback within the
        // account — against indexes from earlier sync batches, then repair any
        // chain inversions left by out-of-order delivery.
        var preparedItems = prepared.map(\.item)
        do {
            let prior = try await database.fetchThreadingIndexes(accountID: account.id)
            let incoming = preparedItems.map { item in
                ThreadAssigner.Incoming(
                    messageID: item.message.id,
                    accountID: item.message.accountID,
                    subject: item.message.subject,
                    internetMessageID: item.message.internetMessageID,
                    inReplyTo: item.message.inReplyTo,
                    references: item.message.references,
                    receivedAt: item.message.receivedAt
                )
            }
            let assignment = ThreadAssigner.assign(incoming, prior: prior)
            let threadByMessageID = Dictionary(
                assignment.assignments.map { ($0.messageID, $0.threadID) },
                uniquingKeysWith: { _, rhs in rhs }
            )
            for index in preparedItems.indices {
                let message = preparedItems[index].message
                if let assigned = threadByMessageID[message.id], assigned != message.threadID {
                    preparedItems[index] = preparedItems[index].withMessage(
                        message.withThreadID(assigned)
                    )
                }
            }
            let result = try await database.saveMessagesBatch(preparedItems)
            try await database.reconcileThreadChains(accountID: account.id)
            for updatedSender in result.senders {
                sendersByKey["\(account.id)|\(updatedSender.email)"] = updatedSender
                sendersByKey[updatedSender.email] = updatedSender
            }
            for (threadID, tags) in result.tagsByThreadID {
                threadTagsByThreadID[threadID] = tags
            }
            for entry in prepared where threadCategoryByThreadID[entry.threadID] == nil {
                threadCategoryByThreadID[entry.threadID] = entry.category
            }
            notifyIngestObservers(preparedItems, prepared: prepared)
        } catch {
            // Surface rather than swallow (spec: remove the silent try? pattern);
            // persistence continues so the message is never lost.
            initializationError = "Threading update failed: \(error.localizedDescription)"
            try? await database.saveMessagesBatch(prepared.map(\.item))
        }
    }

    func loadCachedEnvelopes(
        accountIDs: [String],
        folderName: String,
        category: String? = nil,
        tagID: String? = nil,
        searchText: String = ""
    ) async -> [InboxEnvelope] {
        guard let database, !accountIDs.isEmpty else { return [] }

        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSearch.isEmpty {
            var parsed = MailSearchQuery.parse(trimmedSearch, accountIDs: accountIDs, excludeSpamAndTrash: true, limit: 100)
            if let category, category != "all" {
                parsed.category = category
            }
            if let tagID {
                parsed.tagIDs = [tagID]
            }
            guard let hits = try? await database.searchMessages(query: parsed) else { return [] }
            var envelopes: [InboxEnvelope] = []
            for hit in hits {
                let msg = hit.message
                let atts = msg.hasAttachments ? ((try? await database.fetchAttachments(messageID: msg.id)) ?? []) : []
                let env = await buildEnvelope(message: msg, attachments: atts, inlinePictures: [], database: database, loadPayloads: false)
                threadTagsByThreadID[msg.threadID] = hit.tags
                envelopes.append(env)
            }
            return envelopes
        }

        var filter = ThreadListFilter(accountIDs: accountIDs, limit: 150)
        switch folderName {
        case "Flagged": filter.onlyFlagged = true
        case "To Reply": filter.onlyNeedsReply = true
        case "Waiting on Them": filter.onlyWaitingOnThem = true
        case "Archive": filter.folderRole = .archive
        case "Sent": filter.folderRole = .sent
        case "Trash":
            filter.folderRole = .trash
            filter.excludeSpamAndTrash = false
        default: break
        }
        if let category, category != "all" {
            filter.category = category
        }
        if let tagID {
            filter.tagID = tagID
        }

        guard let snapshots = try? await database.fetchThreadListSnapshots(filter: filter) else { return [] }
        var output: [InboxEnvelope] = []
        output.reserveCapacity(snapshots.count)
        var updatedTags: [String: [TagRecord]] = [:]
        var updatedCategories: [String: String] = [:]
        for snapshot in snapshots {
            let thread = snapshot.thread
            let latest = snapshot.latestMessage
            var env = Self.buildLightweightEnvelope(message: latest, attachments: snapshot.attachments)
            if folderName == "Subscriptions" && !env.subscription {
                continue
            }
            if thread.isFlagged {
                env = InboxEnvelope(
                    accountID: env.accountID,
                    flagged: thread.isFlagged,
                    subscription: env.subscription,
                    id: env.id,
                    subject: env.subject,
                    sender: env.sender,
                    replyAddress: env.replyAddress,
                    unread: thread.unreadCount > 0,
                    received: env.received,
                    snippet: env.snippet,
                    body: env.body,
                    htmlBody: env.htmlBody,
                    toAddresses: env.toAddresses,
                    ccAddresses: env.ccAddresses,
                    inlineImages: env.inlineImages,
                    attachments: env.attachments,
                    rawHeaders: env.rawHeaders,
                    hasFullBody: env.hasFullBody,
                    providerUID: env.providerUID,
                    sequenceNumber: env.sequenceNumber
                )
            }
            updatedTags[thread.id] = snapshot.tags
            updatedCategories[thread.id] = thread.category
            output.append(env)
        }
        for (threadID, tags) in updatedTags {
            threadTagsByThreadID[threadID] = tags
        }
        for (threadID, category) in updatedCategories {
            threadCategoryByThreadID[threadID] = category
        }
        return output
    }

    /// Loads attachment and inline-image binary payloads on demand for the currently selected message.
    func hydratePayloads(for envelope: InboxEnvelope) async -> InboxEnvelope {
        guard let database else { return envelope }
        if !envelope.hasFullBody {
            // Check if the full body was already persisted in SQLite from an earlier fetch
            if let persisted = try? await database.fetchMessage(id: envelope.id), persisted.isBodyDownloaded {
                let atts = persisted.hasAttachments ? ((try? await database.fetchAttachments(messageID: persisted.id)) ?? []) : []
                let inline = (try? await database.fetchInlinePictures(messageID: persisted.id)) ?? []
                return await buildEnvelope(message: persisted, attachments: atts, inlinePictures: inline, database: database, loadPayloads: true)
            }
            return envelope
        }
        let needsAttachments = envelope.attachments.contains { $0.data == nil }
        let needsInline = envelope.inlineImages.isEmpty && (envelope.htmlBody?.localizedCaseInsensitiveContains("cid:") == true)
        guard needsAttachments || needsInline else { return envelope }

        var hydrated = envelope
        if needsAttachments {
            let records = (try? await database.fetchAttachments(messageID: envelope.id)) ?? []
            if !records.isEmpty {
                var mapped: [EmailAttachment] = []
                mapped.reserveCapacity(records.count)
                for att in records {
                    let data = try? await database.readAttachmentData(attachmentID: att.id)
                    mapped.append(
                        EmailAttachment(
                            id: att.id,
                            filename: att.filename,
                            mimeType: att.mimeType,
                            byteSize: att.byteSize,
                            data: data
                        )
                    )
                }
                hydrated.attachments = mapped
            }
        }
        if needsInline {
            let inlinePictures = (try? await database.fetchInlinePictures(messageID: envelope.id)) ?? []
            if !inlinePictures.isEmpty {
                var inlineMap: [String: InlineImageResource] = [:]
                for pic in inlinePictures {
                    if let loaded = try? await database.readInlinePictureData(messageID: envelope.id, contentID: pic.contentID) {
                        inlineMap[pic.contentID] = InlineImageResource(
                            contentID: pic.contentID,
                            mimeType: loaded.mimeType,
                            data: loaded.data
                        )
                    }
                }
                hydrated.inlineImages = inlineMap
            }
        }
        return hydrated
    }

    // MARK: - Tags & Categories Actions

    func createTag(name: String, colorRGB: Int = 0x4285F4, accountID: String? = nil) async {
        guard let database else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let tag = TagRecord(accountID: accountID, name: trimmed, colorRGB: colorRGB)
        try? await database.upsertTag(tag)
        await refreshMetadata()
    }

    func toggleTag(_ tag: TagRecord, onThread threadID: String) async {
        guard let database else { return }
        let existing: [TagRecord]
        if let cached = threadTagsByThreadID[threadID] {
            existing = cached
        } else {
            existing = (try? await database.fetchTags(forThreadID: threadID)) ?? []
        }
        if existing.contains(where: { $0.id == tag.id }) {
            try? await database.removeTag(tag.id, fromThread: threadID)
        } else {
            try? await database.assignTag(tag.id, toThread: threadID, assignedBy: "user")
        }
        threadTagsByThreadID[threadID] = (try? await database.fetchTags(forThreadID: threadID)) ?? []
    }

    func setCategory(_ category: String, forThread threadID: String) async {
        guard let database else { return }
        try? await database.setThreadCategory(threadID: threadID, category: category, isManualOverride: true)
        threadCategoryByThreadID[threadID] = category.lowercased()
    }

    /// IDs of threads matching a predicate, for loading pin/Waiting-on-Them
    /// state after a list refresh (INB-05/09).
    func threadIDs(where predicate: @Sendable (ThreadRecord) -> Bool, accountIDs: [String]) async -> Set<String> {
        guard let database else { return [] }
        var filter = ThreadListFilter(accountIDs: accountIDs, limit: 500)
        filter.includeMuted = true
        let snapshots = (try? await database.fetchThreadListSnapshots(filter: filter)) ?? []
        return Set(snapshots.map(\.thread).filter(predicate).map(\.id))
    }

    /// First-time senders across the given accounts, pending screening (INB-06).
    func firstTimeSenders(accountIDs: [String]) async -> [SenderRecord] {
        guard let database else { return [] }
        var seen = Set<String>()
        var pending: [SenderRecord] = []
        for accountID in accountIDs {
            let senders = (try? await database.fetchFirstTimeSenders(accountID: accountID)) ?? []
            for sender in senders where sender.screenerState == .pending {
                if seen.insert(sender.email).inserted {
                    pending.append(sender)
                }
            }
        }
        return pending
    }

    /// Screening decision (INB-06): allow trusts the sender; block marks them
    /// blocked. Throws so the screening UI can surface failures (no silent
    /// `try?` swallowing).
    func applySenderPolicy(email: String, accountID: String?, allowed: Bool) async throws {
        guard let database else {
            throw MailStorageError.databaseUnavailable
        }
        try await database.updateSenderPolicy(
            email: email,
            accountID: accountID,
            screenerState: allowed ? .allowed : .blocked,
            isTrusted: allowed,
            isBlocked: !allowed
        )
    }

    private func buildEnvelope(
        message: MessageRecord,
        attachments: [AttachmentRecord],
        inlinePictures: [InlinePictureRecord],
        database: MailDatabase,
        loadPayloads: Bool = true
    ) async -> InboxEnvelope {
        var mappedAttachments: [EmailAttachment] = []
        mappedAttachments.reserveCapacity(attachments.count)
        for att in attachments {
            let data = loadPayloads ? (try? await database.readAttachmentData(attachmentID: att.id)) : nil
            mappedAttachments.append(
                EmailAttachment(
                    id: att.id,
                    filename: att.filename,
                    mimeType: att.mimeType,
                    byteSize: att.byteSize,
                    data: data
                )
            )
        }
        var inlineMap: [String: InlineImageResource] = [:]
        if loadPayloads {
            for pic in inlinePictures {
                if let loaded = try? await database.readInlinePictureData(messageID: message.id, contentID: pic.contentID) {
                    inlineMap[pic.contentID] = InlineImageResource(
                        contentID: pic.contentID,
                        mimeType: loaded.mimeType,
                        data: loaded.data
                    )
                }
            }
        }
        let uidFromID = UInt32(message.id.split(separator: ":").last ?? "")
        return InboxEnvelope(
            accountID: message.accountID,
            flagged: message.isFlagged,
            subscription: message.isSubscription,
            id: message.id,
            subject: message.subject,
            sender: message.senderParticipant.formatted,
            replyAddress: message.replyTo.isEmpty
                ? message.fromAddress
                : message.replyTo.map(\.address).joined(separator: ", "),
            unread: message.isUnread,
            received: message.receivedAt,
            snippet: message.snippet,
            body: message.textBody,
            htmlBody: message.htmlBodySanitized,
            toAddresses: message.to.map(\.formatted).joined(separator: ", "),
            ccAddresses: message.cc.map(\.formatted).joined(separator: ", "),
            inlineImages: inlineMap,
            attachments: mappedAttachments,
            rawHeaders: message.rawHeaders,
            hasFullBody: message.isBodyDownloaded,
            providerUID: uidFromID
        )
    }

    private nonisolated static func buildLightweightEnvelope(
        message: MessageRecord,
        attachments: [AttachmentRecord]
    ) -> InboxEnvelope {
        let mappedAttachments = attachments.map { att in
            EmailAttachment(
                id: att.id,
                filename: att.filename,
                mimeType: att.mimeType,
                byteSize: att.byteSize,
                data: nil
            )
        }
        let uidFromID = UInt32(message.id.split(separator: ":").last ?? "")
        return InboxEnvelope(
            accountID: message.accountID,
            flagged: message.isFlagged,
            subscription: message.isSubscription,
            id: message.id,
            subject: message.subject,
            sender: message.senderParticipant.formatted,
            replyAddress: message.replyTo.isEmpty
                ? message.fromAddress
                : message.replyTo.map(\.address).joined(separator: ", "),
            unread: message.isUnread,
            received: message.receivedAt,
            snippet: message.snippet,
            body: message.textBody,
            htmlBody: message.htmlBodySanitized,
            toAddresses: message.to.map(\.formatted).joined(separator: ", "),
            ccAddresses: message.cc.map(\.formatted).joined(separator: ", "),
            inlineImages: [:],
            attachments: mappedAttachments,
            rawHeaders: message.rawHeaders,
            hasFullBody: message.isBodyDownloaded,
            providerUID: uidFromID
        )
    }

    /// Loads every message of the thread containing `messageID` as
    /// lightweight envelopes, oldest first — the viewer's grouped-thread
    /// source (RD-01). The anchor message comes back with its siblings.
    func loadThreadEnvelopes(containingMessageID messageID: String) async -> [InboxEnvelope] {
        guard let database else { return [] }
        let records: [MessageRecord]
        let attachmentsByMessageID: [String: [AttachmentRecord]]
        do {
            records = try await database.fetchThreadMessages(containingMessageID: messageID)
            var attachments: [String: [AttachmentRecord]] = [:]
            for record in records {
                attachments[record.id] = try await database.fetchAttachments(messageID: record.id)
            }
            attachmentsByMessageID = attachments
        } catch {
            // Surface rather than swallow: the viewer falls back to the
            // single selected message when thread loading fails.
            initializationError = "Thread load failed: \(error.localizedDescription)"
            return []
        }
        return records.map { record in
            Self.buildLightweightEnvelope(
                message: record,
                attachments: attachmentsByMessageID[record.id] ?? []
            )
        }
    }

    private func classifyCategory(for envelope: InboxEnvelope) -> String {
        Self.classifyCategoryStatic(for: envelope)
    }

    private nonisolated static func classifyCategoryStatic(for envelope: InboxEnvelope) -> String {
        if envelope.subscription {
            let lower = envelope.subject.lowercased()
            if lower.contains("receipt") || lower.contains("invoice") || lower.contains("order") || lower.contains("statement") || lower.contains("verification") || lower.contains("code") {
                return "updates"
            }
            return "promotions"
        }
        return "primary"
    }

    private func defaultColor(for provider: MailIdentity.Provider) -> Int {
        switch provider {
        case .icloud: 0x60C7DC
        case .gmail: 0xEF5350
        case .outlook: 0x4285F4
        case .yahoo: 0xBC51DA
        case .fastmail: 0x8178ED
        case .other: 0x8E8E93
        }
    }
}
