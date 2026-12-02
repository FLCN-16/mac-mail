import Foundation
import MailCore
import Testing

@testable import MailStorage

/// Phase 2 storage coverage: identity/signature/template CRUD (ACC-04/05,
/// CMP-06), smart-tab deletion (INB-03), screening policy (INB-06), and the
/// `.eml` import round-trip (ACC-07).
@Suite("MailStorage Phase 2 Tests")
struct Phase2StorageTests {
    private func makeDatabase() throws -> MailDatabase {
        try MailDatabase()
    }

    private func makeAccount(_ db: MailDatabase, id: String) async throws {
        try await db.upsertAccount(AccountRecord(
            id: id,
            provider: .icloud,
            displayName: "Test",
            email: "\(id)@example.test",
            colorRGB: 0x4285F4,
            credentialRef: "kc-\(id)"
        ))
    }

    private func makeInboxFolder(_ db: MailDatabase, accountID: String) async throws -> FolderRecord {
        let folder = FolderRecord(id: "\(accountID):inbox", accountID: accountID, providerID: "INBOX", name: "Inbox", role: .inbox, sortOrder: 0)
        try await db.upsertFolder(folder)
        return folder
    }

    private func batchItem(_ message: MessageRecord, folder: FolderRecord) -> PersistedMessageBatchItem {
        PersistedMessageBatchItem(
            message: message,
            threadCategory: "primary",
            folderMemberships: [(folderID: folder.id, providerUID: nil, uidValidity: nil, flagsBitmask: 0)],
            attachments: [],
            inlinePictures: [],
            senderAvatarURL: nil,
            senderAvatarMimeType: nil,
            senderAvatarData: nil,
            senderAvatarSourceKind: nil,
            isVerifiedBIMI: false
        )
    }

    // MARK: - Identity CRUD (ACC-04)

    @Test("Identity upsert, fetch, replace, and delete round-trips")
    func identityCRUDRoundTrip() async throws {
        let db = try makeDatabase()
        try await makeAccount(db, id: "acc-ident")

        let defaultIdentity = IdentityRecord(id: "id-default-1", accountID: "acc-ident", address: "Default@Example.test", displayName: "Default", isDefault: true)
        try await db.upsertIdentity(defaultIdentity)
        let alias = IdentityRecord(id: "id-alias-1", accountID: "acc-ident", address: "Alias@Example.test", displayName: "Alias", isDefault: false)
        try await db.upsertIdentity(alias)

        var fetched = try await db.fetchIdentities(accountID: "acc-ident")
        #expect(fetched.count == 2)
        #expect(fetched.first(where: { $0.id == alias.id })?.address == "alias@example.test")

        var updated = alias
        updated.displayName = "Renamed Alias"
        try await db.upsertIdentity(updated)
        fetched = try await db.fetchIdentities(accountID: "acc-ident")
        #expect(fetched.count == 2)
        #expect(fetched.first(where: { $0.id == alias.id })?.displayName == "Renamed Alias")

        try await db.deleteIdentity(id: alias.id)
        fetched = try await db.fetchIdentities(accountID: "acc-ident")
        #expect(fetched.count == 1)
        #expect(fetched.first?.id == defaultIdentity.id)

        // The account's last identity is protected — every account needs at
        // least one sending address.
        await #expect(throws: (any Error).self) {
            try await db.deleteIdentity(id: defaultIdentity.id)
        }
        #expect(try await db.fetchIdentities(accountID: "acc-ident").count == 1)
    }

    // MARK: - Signature & template CRUD (ACC-05, CMP-06)

    @Test("Signature and template records round-trip and delete")
    func signatureAndTemplateCRUD() async throws {
        let db = try makeDatabase()

        let signature = SignatureRecord(accountID: nil, name: "Work", htmlBody: "<b>Grace</b>", plainBody: "Grace")
        try await db.upsertSignature(signature)
        var fetched = try await db.fetchSignatures()
        #expect(fetched.count == 1)
        #expect(fetched.first?.plainBody == "Grace")

        var renamed = signature
        renamed.name = "Work HQ"
        try await db.upsertSignature(renamed)
        fetched = try await db.fetchSignatures()
        #expect(fetched.count == 1)
        #expect(fetched.first?.name == "Work HQ")

        try await db.deleteSignature(id: signature.id)
        #expect(try await db.fetchSignatures().isEmpty)

        let template = TemplateRecord(name: "Follow-up", subjectTemplate: "Re {{subject}}", bodyTemplate: "Hi {{recipient}}, {{sender}} here.")
        try await db.upsertTemplate(template)
        let templates = try await db.fetchTemplates()
        #expect(templates.count == 1)
        #expect(templates.first?.bodyTemplate.contains("{{recipient}}") == true)

        try await db.deleteTemplate(id: template.id)
        #expect(try await db.fetchTemplates().isEmpty)
    }

    // MARK: - Smart tabs (INB-03)

    @Test("Custom inbox tabs upsert, toggle, and delete; system tabs are protected")
    func customTabLifecycle() async throws {
        let db = try makeDatabase()

        let defaults = try await db.fetchInboxTabs(enabledOnly: false)
        #expect(defaults.contains { $0.isSystem } == true)

        let tab = InboxTabRecord(name: "Newsletters", slug: "newsletters", queryPredicate: "category:promotions")
        try await db.upsertInboxTab(tab)
        var tabs = try await db.fetchInboxTabs(enabledOnly: false)
        #expect(tabs.contains { $0.slug == "newsletters" })

        try await db.upsertInboxTab(tab.withEnabled(false))
        tabs = try await db.fetchInboxTabs(enabledOnly: true)
        #expect(tabs.contains { $0.slug == "newsletters" } == false)
        tabs = try await db.fetchInboxTabs(enabledOnly: false)
        #expect(tabs.contains { $0.slug == "newsletters" })

        try await db.deleteInboxTab(id: tab.id)
        tabs = try await db.fetchInboxTabs(enabledOnly: false)
        #expect(tabs.contains { $0.slug == "newsletters" } == false)
        #expect(tabs.contains { $0.isSystem } == true)
    }

    // MARK: - Screening policy (INB-06)

    @Test("Sender screener policy updates trust and block state")
    func senderScreeningPolicy() async throws {
        let db = try makeDatabase()
        try await makeAccount(db, id: "acc-screen")

        let folder = try await makeInboxFolder(db, accountID: "acc-screen")
        let message = MessageRecord(
            accountID: "acc-screen",
            threadID: "acc-screen:1",
            fromAddress: "stranger@unknown.test",
            subject: "Hello"
        )
        _ = try await db.saveMessagesBatch([batchItem(message, folder: folder)])

        let pending = try await db.fetchFirstTimeSenders(accountID: "acc-screen")
        #expect(pending.contains { $0.email == "stranger@unknown.test" })

        let sender = pending.first { $0.email == "stranger@unknown.test" }!
        try await db.updateSenderPolicy(
            email: sender.email,
            accountID: sender.accountID,
            screenerState: .allowed,
            isTrusted: true,
            isBlocked: false
        )

        let after = try await db.fetchSender(email: "stranger@unknown.test", accountID: "acc-screen")
        #expect(after?.screenerState == .allowed)
        #expect(after?.isTrusted == true)
        #expect(after?.isBlocked == false)
        #expect(try await db.fetchFirstTimeSenders(accountID: "acc-screen").first { $0.email == sender.email }?.screenerState != .pending)
    }

    // MARK: - EML import round-trip (ACC-07)

    @Test("EML import round-trips a full message into storage")
    func emlImportRoundTrip() async throws {
        let db = try makeDatabase()
        try await makeAccount(db, id: "acc-import")

        let eml = """
        Message-ID: <round-trip@example.test>
        Date: Wed, 02 Dec 2026 10:00:00 +0000
        From: Grace Hopper <grace@example.test>
        To: Ada Lovelace <ada@example.test>
        Subject: Round trip test
        MIME-Version: 1.0
        Content-Type: text/plain; charset=utf-8

        The analytical engine weaves algebraic patterns.
        """

        let imported = try MailImport.parse(data: Data(eml.utf8), accountID: "acc-import")
        #expect(imported.sender == "Grace Hopper")
        #expect(imported.subject == "Round trip test")
        #expect(imported.internetMessageID == "<round-trip@example.test>")

        let folder = try await makeInboxFolder(db, accountID: "acc-import")
        let message = MessageRecord(
            accountID: imported.accountID,
            threadID: imported.accountID + ":eml:2",
            fromAddress: imported.replyAddress,
            subject: imported.subject,
            textBody: imported.body
        )
        _ = try await db.saveMessagesBatch([batchItem(message, folder: folder)])

        let query = MailSearchQuery.parse("Round trip", accountIDs: ["acc-import"], limit: 10)
        let matches = try await db.searchMessages(query: query)
        #expect(matches.contains { $0.message.subject == "Round trip test" })
    }
}
