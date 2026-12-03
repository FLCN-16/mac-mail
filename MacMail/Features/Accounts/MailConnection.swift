import AppKit
import Foundation
import MailCore
import MailStorage
import Observation
import Security
import SwiftMail
import UniformTypeIdentifiers

struct MailIdentity: Codable, Identifiable, Equatable {
    enum Provider: String, Codable, CaseIterable, Identifiable {
        case icloud, outlook, gmail, yahoo, fastmail, other
        var id: Self { self }
        var title: String {
            switch self {
            case .icloud: "iCloud Mail"
            case .outlook: "Outlook"
            case .gmail: "Gmail"
            case .yahoo: "Yahoo Mail"
            case .fastmail: "Fastmail"
            case .other: "Other (manual IMAP/SMTP)"
            }
        }

        var mailDomain: String? {
            switch self {
            case .icloud: "mail.me.com"
            case .gmail: "gmail.com"
            case .yahoo: "mail.yahoo.com"
            case .fastmail: "fastmail.com"
            case .outlook, .other: nil
            }
        }

        static func suggested(for address: String) -> Self? {
            switch address.split(separator: "@").last?.lowercased() {
            case "icloud.com", "me.com", "mac.com": .icloud
            case "outlook.com", "hotmail.com", "live.com", "msn.com": .outlook
            case "gmail.com", "googlemail.com": .gmail
            case "yahoo.com", "ymail.com", "rocketmail.com": .yahoo
            case "fastmail.com", "fastmail.fm": .fastmail
            default: nil
            }
        }
    }

    let id: String
    let name: String
    let address: String
    let provider: Provider
    var credentialKey: String
    var oauthClientID: String? = nil
    var setup: ICloudSetup?
    var smtpCredentialKey: String?

}

struct ICloudSetup: Codable, Equatable {
    var username = ""
    var smtpUsername = ""
    var incomingHost = "imap.mail.me.com"
    var outgoingHost = "smtp.mail.me.com"
    var incomingPort = 993
    var outgoingPort = 587
    var label = ""
    var color = 0x4285F4
    var includeInUnifiedInbox = true
    // R1: per-endpoint transport security. Defaults preserve the historic
    // behavior (IMAP implicit TLS; SMTP STARTTLS for iCloud, implicit for
    // the rest — see openSMTP's old hardcoded `startTLS` flag).
    var incomingSecurity: MailTransportSetting?
    var outgoingSecurity: MailTransportSetting?
}

enum MailEndpoint: Hashable { case incoming, outgoing }
enum ConnectionCheck: Equatable {
    case idle, checking, connected, failed(String)
}

struct AccountSyncState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case counting
        case downloading
        case completed
        case failed(String)
    }

    var phase: Phase = .idle
    var totalCount: Int = 0
    var downloadedCount: Int = 0
    // Server-truth mutation surface (INB-07): a nonzero count or a non-nil
    // error means local edits have not fully reached the IMAP server yet.
    var pendingServerMutations: Int = 0
    var lastMutationError: String? = nil

    var remainingCount: Int { max(0, totalCount - downloadedCount) }
    var fractionCompleted: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, Double(downloadedCount) / Double(totalCount))
    }
    var isSyncing: Bool {
        phase == .counting || phase == .downloading
    }
}

struct InboxEnvelope: Identifiable, Sendable {
    let accountID: String
    let flagged: Bool
    let subscription: Bool
    let id: String
    let subject: String
    let sender: String
    let replyAddress: String
    let unread: Bool
    let received: Date?
    let snippet: String
    let body: String?
    var htmlBody: String? = nil
    var toAddresses: String = ""
    var ccAddresses: String = ""
    var inlineImages: [String: InlineImageResource] = [:]
    var attachments: [EmailAttachment] = []
    var rawHeaders: [MailCore.HeaderField] = []
    var hasFullBody: Bool = true
    var providerUID: UInt32? = nil
    var sequenceNumber: UInt32? = nil
    // RFC 5322 threading headers (RD-01); angle brackets stripped.
    var internetMessageID: String? = nil
    var inReplyTo: String? = nil
    var references: [String] = []
}

private enum CredentialVault {
    static func save(_ value: String, for key: String) throws {
        let data = Data(value.utf8)
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: "com.example.macmail.accounts",
                                   kSecAttrAccount as String: key]
        let updated = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound else { throw LinkMailError.message("Keychain could not update this sign-in.") }
        var item = base
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw LinkMailError.message("The account password could not be saved to Keychain (\(status)).") }
    }

    static func read(_ key: String) throws -> String {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: "com.example.macmail.accounts",
                                     kSecAttrAccount as String: key,
                                     kSecReturnData as String: true,
                                     kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data, let value = String(data: data, encoding: .utf8) else {
            throw LinkMailError.message("The saved sign-in has expired or is unavailable. Reconnect this account.")
        }
        return value
    }

    static func delete(_ key: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword,
                       kSecAttrService as String: "com.example.macmail.accounts",
                       kSecAttrAccount as String: key] as CFDictionary)
    }
}

enum LinkMailError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let text) = self { text } else { nil } }
}

/// R1: user-entered OAuth client IDs, stored in the Keychain. The Info.plist
/// build settings (`GoogleOAuthClientID` / `MicrosoftOAuthClientID`) remain
/// fallbacks for builds that ship preconfigured; an in-app entry wins.
enum OAuthClientIDStore {
    static let googleKeychainKey = "oauth.clientID.google"
    static let microsoftKeychainKey = "oauth.clientID.microsoft"

    static func saved(_ keychainKey: String) -> String {
        (try? CredentialVault.read(keychainKey)) ?? ""
    }

    static func save(_ value: String, keychainKey: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { CredentialVault.delete(keychainKey); return }
        try? CredentialVault.save(trimmed, for: keychainKey)
    }

    static func clear(_ keychainKey: String) {
        CredentialVault.delete(keychainKey)
    }

    /// Effective Google client ID: Keychain entry first, then the build setting.
    static var google: String {
        let saved = saved(googleKeychainKey)
        if !saved.isEmpty { return saved }
        return Bundle.main.object(forInfoDictionaryKey: "GoogleOAuthClientID") as? String ?? ""
    }

    /// Effective Microsoft client ID: Keychain entry first, then the build setting.
    static var microsoft: String {
        let saved = saved(microsoftKeychainKey)
        if !saved.isEmpty { return saved }
        return Bundle.main.object(forInfoDictionaryKey: "MicrosoftOAuthClientID") as? String ?? ""
    }
}

enum MicrosoftSignIn {
    private static let tenant = "common"
    private static let scopes = "https://graph.microsoft.com/Mail.Read https://graph.microsoft.com/Mail.Send https://graph.microsoft.com/User.Read offline_access openid profile email"
    private struct DeviceReply: Decodable { let device_code: String; let user_code: String; let verification_uri: URL; let expires_in: Int; let interval: Int? }
    private struct TokenReply: Decodable { let access_token: String?; let refresh_token: String?; let expires_in: Int?; let error: String?; let error_description: String?; let message: String? }
    private struct Profile: Decodable { let mail: String?; let userPrincipalName: String?; let displayName: String? }

    static func begin(clientID: String) async throws -> DeviceCodePending {
        let device = try await postForm("https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/devicecode",
                                        ["client_id": clientID, "scope": scopes], as: DeviceReply.self)
        await MainActor.run { _ = NSWorkspace.shared.open(device.verification_uri) }
        return DeviceCodePending(code: device.user_code, verificationURL: device.verification_uri,
                                 expiresIn: device.expires_in, interval: device.interval ?? 5,
                                 clientID: clientID, deviceCode: device.device_code)
    }

    struct DeviceCodePending: LocalizedError {
        let code: String
        let verificationURL: URL
        let expiresIn: Int
        let interval: Int
        let clientID: String
        let deviceCode: String
        var errorDescription: String? { "Enter code \(code) at \(verificationURL.absoluteString) to sign in." }
    }

    static func complete(_ pending: DeviceCodePending) async throws -> (MailIdentity, String, String) {
        let expires = Date().addingTimeInterval(TimeInterval(pending.expiresIn))
        while Date() < expires {
            try await Task.sleep(for: .seconds(pending.interval))
            do {
                var tokenRequest = URLRequest(url: URL(string: "https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/token")!)
                tokenRequest.httpMethod = "POST"
                tokenRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
                var components = URLComponents()
                components.queryItems = ["client_id": pending.clientID,
                                         "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                                         "device_code": pending.deviceCode].map(URLQueryItem.init(name:value:))
                tokenRequest.httpBody = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
                let (tokenData, _) = try await URLSession.shared.data(for: tokenRequest)
                let token = try JSONDecoder().decode(TokenReply.self, from: tokenData)
                if token.error == "authorization_pending" { continue }
                if token.error == "slow_down" { try await Task.sleep(for: .seconds(5)); continue }
                guard let access = token.access_token, let refresh = token.refresh_token else {
                    throw LinkMailError.message(token.error_description ?? token.message ?? "Microsoft sign-in failed.")
                }
                var request = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me?$select=mail,userPrincipalName,displayName")!)
                request.setValue("Bearer \(access)", forHTTPHeaderField: "Authorization")
                let (data, response) = try await URLSession.shared.data(for: request)
                try requireSuccess(response, data: data)
                let profile = try JSONDecoder().decode(Profile.self, from: data)
                guard let address = profile.mail ?? profile.userPrincipalName else { throw LinkMailError.message("Microsoft did not return a mailbox address.") }
                let key = UUID().uuidString
                return (MailIdentity(id: key, name: profile.displayName ?? address, address: address,
                                     provider: .outlook, credentialKey: key, oauthClientID: pending.clientID), refresh, access)
            } catch let error as URLError where error.code == .timedOut { continue }
        }
        throw LinkMailError.message("The Microsoft sign-in code expired. Start again.")
    }

    static func token(refreshToken: String, clientID: String) async throws -> (String, String, Date) {
        let reply = try await postForm("https://login.microsoftonline.com/\(tenant)/oauth2/v2.0/token",
                                       ["client_id": clientID, "grant_type": "refresh_token", "refresh_token": refreshToken,
                                        "scope": scopes], as: TokenReply.self)
        guard let access = reply.access_token else { throw LinkMailError.message(reply.error_description ?? "Reconnect your Microsoft account.") }
        return (access, reply.refresh_token ?? refreshToken, Date().addingTimeInterval(TimeInterval(reply.expires_in ?? 3600)))
    }

    private static func postForm<T: Decodable>(_ address: String, _ values: [String: String], as type: T.Type) async throws -> T {
        var request = URLRequest(url: URL(string: address)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var components = URLComponents()
        components.queryItems = values.map(URLQueryItem.init(name:value:))
        request.httpBody = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        try requireSuccess(response, data: data)
        return try JSONDecoder().decode(type, from: data)
    }
}

private func parseAddresses(_ value: String) throws -> [EmailAddress] {
    let entries = AddressParser.parseAddressList(value)
    guard !entries.contains(where: { if case .invalid = $0 { true } else { false } }) else {
        throw LinkMailError.message("Check the recipient list. Use valid email addresses separated by commas.")
    }
    let recipients = entries.mailboxes
    guard recipients.allSatisfy({ $0.address.contains("@") }) else {
        throw LinkMailError.message("Check the recipient list and enter valid email addresses.")
    }
    return recipients
}

private func parseISODate(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    if let date = formatter.date(from: value) { return date }
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.date(from: value)
}

private func requireSuccess(_ response: URLResponse, data: Data) throws {
    guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let message = object["error_description"] as? String ?? object["message"] as? String {
            throw LinkMailError.message(message)
        }
        throw LinkMailError.message("The mail service returned an error. Check your account and network, then retry.")
    }
}

@MainActor @Observable
final class LinkedAccounts {
    private(set) var accounts: [MailIdentity]
    private(set) var replyQueue: Set<String>
    private(set) var archivedIDs: Set<String>
    private(set) var trashedIDs: Set<String>
    private(set) var snoozedUntil: [String: Date]
    private(set) var localFlagOverrides: [String: Bool]
    private(set) var localReadOverrides: [String: Bool]
    private(set) var syncStates: [String: AccountSyncState] = [:]
    private var imapInfosByEnvelopeID: [String: MessageInfo] = [:]

    private static let imapRequestedHeaders = [
        "Authentication-Results", "ARC-Authentication-Results", "Received-SPF",
        "DKIM-Signature", "Return-Path", "List-Unsubscribe", "List-Unsubscribe-Post",
        "List-Id", "X-Mailer", "User-Agent", "Received", "Message-ID",
        "In-Reply-To", "References",
        "BIMI-Location", "BIMI-Indicator", "Face", "X-Image-Url", "X-Avatar-Url", "X-Sender-Avatar",
        // RCP-03: so the viewer can offer to answer read-receipt requests.
        "Disposition-Notification-To"
    ]

    func syncSummary(for accountIDs: [String]) -> (downloaded: Int, remaining: Int, total: Int, isSyncing: Bool, isCounting: Bool) {
        var downloaded = 0
        var total = 0
        var isSyncing = false
        var isCounting = false
        for id in accountIDs {
            if let state = syncStates[id] {
                downloaded += state.downloadedCount
                total += state.totalCount
                if state.isSyncing { isSyncing = true }
                if state.phase == .counting { isCounting = true }
            }
        }
        return (downloaded, max(0, total - downloaded), total, isSyncing, isCounting)
    }

    func markForReply(_ id: String, marked: Bool) {
        if marked { replyQueue.insert(id) } else { replyQueue.remove(id) }
        defaults.set(Array(replyQueue), forKey: "linkedReplyQueue")
        performLocalDBWrite(messageID: id) { db in
            try await db.setThreadNeedsReply(threadID: id, needsReply: marked)
        }
    }

    // MARK: - Server-Truth Mutations (INB-07)

    /// Parses the IMAP UID embedded in the app-layer message id (`account:uid`).
    private func providerUID(fromMessageID id: String) -> UInt32? {
        let parts = id.split(separator: ":")
        guard parts.count >= 2, let raw = UInt32(parts[1]) else { return nil }
        return raw
    }

    /// Local-first persistence with surfaced failures: the UI keeps working,
    /// but a failed local write is never silently dropped — it lands in the
    /// account's sync state (replaces the old `try?` anti-pattern).
    private func performLocalDBWrite(messageID id: String, _ write: @escaping (MailDatabase) async throws -> Void) {
        guard let db = localStore.database else { return }
        Task {
            do {
                try await write(db)
            } catch {
                await recordMutationFailure(accountID: accountID(fromMessageID: id), error: "Local write failed: \(error.localizedDescription)")
            }
        }
    }

    private func accountID(fromMessageID id: String) -> String {
        id.split(separator: ":").first.map(String.init) ?? ""
    }

    /// Queues a mutation for IMAP propagation and kicks the drain pass.
    private func enqueueServerMutation(messageID id: String, kind: PendingServerMutationRecord.Kind, providerFolderID: String? = nil) {
        guard let db = localStore.database else { return }
        let accountID = accountID(fromMessageID: id)
        Task {
            do {
                try await db.enqueuePendingServerMutation(PendingServerMutationRecord(
                    accountID: accountID,
                    messageID: id,
                    providerUID: providerUID(fromMessageID: id),
                    kind: kind,
                    providerFolderID: providerFolderID
                ))
                await refreshMutationHealth(accountID: accountID)
                await propagatePendingMutations(for: accountID)
            } catch {
                await recordMutationFailure(accountID: accountID, error: "Could not queue server update: \(error.localizedDescription)")
            }
        }
    }

    private func recordMutationFailure(accountID: String, error: String) {
        guard !accountID.isEmpty else { return }
        var state = syncStates[accountID] ?? AccountSyncState()
        state.lastMutationError = error
        syncStates[accountID] = state
    }

    private func refreshMutationHealth(accountID: String) async {
        guard let db = localStore.database else { return }
        do {
            let pending = try await db.countPendingServerMutations(accountID: accountID)
            var state = syncStates[accountID] ?? AccountSyncState()
            state.pendingServerMutations = pending
            if pending == 0 { state.lastMutationError = nil }
            syncStates[accountID] = state
        } catch {
            await recordMutationFailure(accountID: accountID, error: "Mutation queue read failed: \(error.localizedDescription)")
        }
    }

    /// Drains the durable spool toward the IMAP server (INB-07).
    /// Local state is already applied; this is the convergence pass. Failures
    /// stay queued with an incremented attempt count and surface through the
    /// account's sync state — nothing is silently dropped.
    func propagatePendingMutations(for accountID: String) async {
        guard let db = localStore.database,
              let account = accounts.first(where: { $0.id == accountID }),
              account.provider != .outlook else { return }
        do {
            let queue = try await db.fetchPendingServerMutations(accountID: accountID)
            guard !queue.isEmpty else {
                await refreshMutationHealth(accountID: accountID)
                return
            }
            let plan = ServerMutationPlanner.plan(for: queue)
            for supersededID in plan.supersededRecordIDs {
                try await db.dequeuePendingServerMutation(id: supersededID)
            }
            guard !plan.operations.isEmpty else {
                await refreshMutationHealth(accountID: accountID)
                return
            }
            let password = try CredentialVault.read(account.credentialKey)
            let server = try await openInbox(account, secret: password)
            // Mutations originate in the inbox list in this phase; the
            // selected mailbox is the source for moves.
            _ = try await server.selectMailbox("INBOX")
            let archiveName = try await db.findFolder(accountID: accountID, role: .archive)?.providerID
            let trashName = try await db.findFolder(accountID: accountID, role: .trash)?.providerID

            for operation in plan.operations {
                do {
                    try await Self.executeOnServer(operation, server: server, archiveName: archiveName, trashName: trashName)
                    try await db.dequeuePendingServerMutation(id: operation.recordID)
                } catch {
                    try await db.recordPendingServerMutationFailure(id: operation.recordID, error: error.localizedDescription)
                    await recordMutationFailure(accountID: accountID, error: "Server update pending: \(error.localizedDescription)")
                }
            }
            try? await server.disconnect()
            await refreshMutationHealth(accountID: accountID)
        } catch {
            await recordMutationFailure(accountID: accountID, error: "Server update pending: \(error.localizedDescription)")
            await refreshMutationHealth(accountID: accountID)
        }
    }

    private static func executeOnServer(
        _ operation: ServerMutationPlanner.Operation,
        server: IMAPServer,
        archiveName: String?,
        trashName: String?
    ) async throws {
        guard let uid = operation.providerUID else {
            throw LinkMailError.message("The message has no IMAP identifier yet; it will sync after the next refresh.")
        }
        let target = MessageIdentifierSet<UID>(UID(uid))
        switch operation.kind {
        case .markFlagged:
            try await server.store(flags: [.flagged], on: target, operation: .add)
        case .markUnflagged:
            try await server.store(flags: [.flagged], on: target, operation: .remove)
        case .markRead:
            try await server.store(flags: [.seen], on: target, operation: .add)
        case .markUnread:
            try await server.store(flags: [.seen], on: target, operation: .remove)
        case .moveToArchive:
            guard let archiveName else { throw LinkMailError.message("No archive mailbox is configured for this account.") }
            try await server.move(message: UID(uid), to: archiveName)
        case .moveToTrash:
            guard let trashName else { throw LinkMailError.message("No trash mailbox is configured for this account.") }
            try await server.move(message: UID(uid), to: trashName)
        case .moveToInbox:
            try await server.move(message: UID(uid), to: "INBOX")
        case .moveToFolder:
            guard let folderName = operation.providerFolderID, !folderName.isEmpty else {
                throw LinkMailError.message("The destination mailbox for this move is missing; the move will retry when it is available.")
            }
            try await server.move(message: UID(uid), to: folderName)
        }
    }

    /// Generic move-to-folder (Phase 2.2): updates local memberships
    /// immediately and enqueues the server mutation for IMAP propagation,
    /// the same local-first path archive and trash use.
    func moveToFolder(_ id: String, folder: FolderRecord) {
        performLocalDBWrite(messageID: id) { db in
            try await db.moveThread(id, fromFolderID: nil, toFolderID: folder.id)
        }
        enqueueServerMutation(messageID: id, kind: .moveToFolder, providerFolderID: folder.providerID)
    }

    /// Queues a move for every message in a bulk selection (INB-10).
    func moveToFolder(_ ids: [String], folder: FolderRecord) -> BulkApply.Outcome {
        BulkApply.apply(ids) { id in
            moveToFolder(id, folder: folder)
        }
    }

    // MARK: Bulk actions (INB-10) — per-item failure reporting via BulkApply

    func setFlagged(_ ids: [String], flagged: Bool) -> BulkApply.Outcome {
        BulkApply.apply(ids) { setFlagged($0, flagged: flagged) }
    }

    func setUnread(_ ids: [String], unread: Bool) -> BulkApply.Outcome {
        BulkApply.apply(ids) { setUnread($0, unread: unread) }
    }

    func setTrashed(_ ids: [String], trashed: Bool) -> BulkApply.Outcome {
        BulkApply.apply(ids) { setTrashed($0, trashed: trashed) }
    }

    func setArchived(_ ids: [String], archived: Bool) -> BulkApply.Outcome {
        BulkApply.apply(ids) { setArchived($0, archived: archived) }
    }

    func setMuted(_ ids: [String], muted: Bool) -> BulkApply.Outcome {
        BulkApply.apply(ids) { setMuted($0, muted: muted) }
    }

    func setArchived(_ id: String, archived: Bool) {
        if archived { archivedIDs.insert(id) } else { archivedIDs.remove(id) }
        defaults.set(Array(archivedIDs), forKey: "linkedArchivedIDs")
        performLocalDBWrite(messageID: id) { db in
            guard let accountID = id.split(separator: ":").first.map(String.init),
                  let inbox = try await db.findFolder(accountID: accountID, role: .inbox),
                  let archive = try await db.findFolder(accountID: accountID, role: .archive) else { return }
            if archived {
                try await db.moveThread(id, fromFolderID: inbox.id, toFolderID: archive.id)
            } else {
                try await db.moveThread(id, fromFolderID: archive.id, toFolderID: inbox.id)
            }
        }
        enqueueServerMutation(messageID: id, kind: archived ? .moveToArchive : .moveToInbox)
    }

    func setTrashed(_ id: String, trashed: Bool) {
        if trashed { trashedIDs.insert(id) } else { trashedIDs.remove(id) }
        defaults.set(Array(trashedIDs), forKey: "linkedTrashedIDs")
        performLocalDBWrite(messageID: id) { db in
            guard let accountID = id.split(separator: ":").first.map(String.init),
                  let inbox = try await db.findFolder(accountID: accountID, role: .inbox),
                  let trash = try await db.findFolder(accountID: accountID, role: .trash) else { return }
            if trashed {
                try await db.moveThread(id, fromFolderID: inbox.id, toFolderID: trash.id)
            } else {
                try await db.moveThread(id, fromFolderID: trash.id, toFolderID: inbox.id)
            }
        }
        enqueueServerMutation(messageID: id, kind: trashed ? .moveToTrash : .moveToInbox)
    }

    private var pendingPersistTasks: [String: Task<Void, Never>] = [:]

    private func persistEncoded<T: Encodable & Sendable>(_ value: T, forKey key: String) {
        pendingPersistTasks[key]?.cancel()
        pendingPersistTasks[key] = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            if let data = try? JSONEncoder().encode(value) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    func setSnoozed(_ id: String, until date: Date?) {
        if let date { snoozedUntil[id] = date } else { snoozedUntil.removeValue(forKey: id) }
        if defaults === UserDefaults.standard {
            persistEncoded(snoozedUntil, forKey: "linkedSnoozedUntil")
        } else if let data = try? JSONEncoder().encode(snoozedUntil) {
            defaults.set(data, forKey: "linkedSnoozedUntil")
        }
        Task {
            guard let db = localStore.database,
                  let accountID = id.split(separator: ":").first.map(String.init) else { return }
            let status = date == nil ? "canceled" : "active"
            do {
                try await db.upsertSnooze(SnoozeRecord(id: "snooze-\(id)", threadID: id, accountID: accountID, wakeAt: date ?? .now, status: status))
            } catch {
                recordOutboxIssue("Snooze change failed: \(error.localizedDescription)")
            }
        }
    }

    /// Releases the in-session snooze hide for a thread the reconciler has
    /// fulfilled in the DB — the thread reappears without a reload.
    func clearSnooze(threadID: String) {
        snoozedUntil.removeValue(forKey: threadID)
    }

    func setFlagged(_ id: String, flagged: Bool) {
        localFlagOverrides[id] = flagged
        if defaults === UserDefaults.standard {
            persistEncoded(localFlagOverrides, forKey: "linkedFlagOverrides")
        } else if let data = try? JSONEncoder().encode(localFlagOverrides) {
            defaults.set(data, forKey: "linkedFlagOverrides")
        }
        performLocalDBWrite(messageID: id) { db in
            try await db.setThreadFlagged(threadID: id, flagged: flagged)
        }
        enqueueServerMutation(messageID: id, kind: flagged ? .markFlagged : .markUnflagged)
    }

    func setUnread(_ id: String, unread: Bool) {
        localReadOverrides[id] = unread
        if defaults === UserDefaults.standard {
            persistEncoded(localReadOverrides, forKey: "linkedReadOverrides")
        } else if let data = try? JSONEncoder().encode(localReadOverrides) {
            defaults.set(data, forKey: "linkedReadOverrides")
        }
        performLocalDBWrite(messageID: id) { db in
            try await db.setThreadUnread(threadID: id, unread: unread)
        }
        enqueueServerMutation(messageID: id, kind: unread ? .markUnread : .markRead)
    }

    func isFlagged(_ envelope: InboxEnvelope) -> Bool {
        localFlagOverrides[envelope.id] ?? envelope.flagged
    }

    func isUnread(_ envelope: InboxEnvelope) -> Bool {
        localReadOverrides[envelope.id] ?? envelope.unread
    }

    func isHiddenFromInbox(_ id: String, now: Date = .now) -> Bool {
        if archivedIDs.contains(id) || trashedIDs.contains(id) { return true }
        if mutedThreadIDs.contains(id) { return true }
        if let wake = snoozedUntil[id], wake > now { return true }
        return false
    }

    // MARK: - Outbox & Undo-Send (CMP-09, CMP-10, SCH-01/02)

    /// Last outbox/dispatch problem, surfaced for the UI (no silent swallowing).
    private(set) var outboxIssue: String?

    func recordOutboxIssue(_ message: String) {
        outboxIssue = message
    }

    /// Configurable undo-send window in seconds (SCH-01); 0 sends immediately.
    var undoSendDelay: TimeInterval {
        get { defaults.double(forKey: "undoSendDelay") }
        set { defaults.set(newValue, forKey: "undoSendDelay") }
    }

    /// Routes a draft through the durable outbox instead of sending inline:
    /// future `queuedFor` dates become `.scheduled`, an undo window becomes
    /// `.undoWindow`, otherwise the job is `.queued` for the next dispatch
    /// pass. The dispatcher owns the queued→sending→sent/failed pipeline.
    func enqueueSend(_ draft: MailDraft) async {
        guard let db = localStore.database else { return }
        let payload = (try? JSONEncoder().encode(draft)).flatMap { String(data: $0, encoding: .utf8) }
        guard let payload else {
            recordOutboxIssue("Could not serialize the queued message.")
            return
        }
        var job = OutboxJobRecord(
            draftID: draft.id.uuidString,
            accountID: draft.account,
            payloadSnapshotJSON: payload,
            payloadHash: String(payload.hashValue),
            status: .queued
        )
        if let queuedFor = draft.queuedFor, queuedFor > .now {
            job.status = .scheduled
            job.scheduledAt = queuedFor
        } else if undoSendDelay > 0 {
            job.status = .undoWindow
            job.undoUntil = .now.addingTimeInterval(undoSendDelay)
        }
        do {
            try await db.upsertOutboxJob(job)
        } catch {
            recordOutboxIssue("Could not queue the message: \(error.localizedDescription)")
        }
    }

    // MARK: - Mute (INB-08)

    /// Session mirror of the DB mute flag so the inbox hides muted threads
    /// immediately, matching the snapshot filter's `is_muted = 0`.
    private(set) var mutedThreadIDs: Set<String> = []

    func setMuted(_ id: String, muted: Bool) {
        if muted { mutedThreadIDs.insert(id) } else { mutedThreadIDs.remove(id) }
        guard let db = localStore.database,
              let accountID = id.split(separator: ":").first.map(String.init) else { return }
        Task {
            do {
                try await db.setThreadMuted(threadID: id, accountID: accountID, muted: muted)
            } catch {
                recordOutboxIssue("Mute change failed: \(error.localizedDescription)")
            }
        }
    }

    /// Pin (INB-09): pinned threads sort first in the DB snapshot query.
    func setPinned(_ id: String, pinned: Bool) {
        guard let db = localStore.database,
              let accountID = id.split(separator: ":").first.map(String.init) else { return }
        Task {
            do {
                try await db.setThreadPinned(threadID: id, pinned: pinned)
            } catch {
                recordOutboxIssue("Pin change failed: \(error.localizedDescription)")
            }
        }
    }

    /// Waiting on Them (INB-05): marks a thread for the queue and schedules
    /// the follow-up reminder that powers the nudge.
    func setWaitingOnThem(_ id: String, waiting: Bool) {
        guard let db = localStore.database,
              let accountID = id.split(separator: ":").first.map(String.init) else { return }
        Task {
            do {
                try await db.setThreadWaitingOnThem(threadID: id, waiting: waiting)
                if waiting {
                    // Nudge in 3 days unless a qualifying reply arrives first
                    // (the reconciler cancels the reminder on a reply).
                    try await db.upsertReminder(ReminderRecord(
                        threadID: id,
                        accountID: accountID,
                        dueAt: Calendar.current.date(byAdding: .day, value: 3, to: .now) ?? .now,
                        status: "active"
                    ))
                }
            } catch {
                recordOutboxIssue("Waiting-on-Them change failed: \(error.localizedDescription)")
            }
        }
    }

    func performOneClickUnsubscribe(_ url: URL) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("List-Unsubscribe=One-Click".utf8)
        let (_, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<400).contains(http.statusCode) else {
            throw LinkMailError.message("The sender's one-click endpoint rejected the automatic request. Try opening the link in your browser.")
        }
    }

    private let defaults: UserDefaults
    private let key = "linkedMailAccounts"
    let localStore: LocalMailStore
    var microsoftClientID: String {
        didSet { OAuthClientIDStore.save(microsoftClientID, keychainKey: OAuthClientIDStore.microsoftKeychainKey) }
    }

    init(defaults: UserDefaults = .standard, localStore: LocalMailStore = .shared) {
        self.defaults = defaults
        self.localStore = localStore
        replyQueue = Set(defaults.stringArray(forKey: "linkedReplyQueue") ?? [])
        archivedIDs = Set(defaults.stringArray(forKey: "linkedArchivedIDs") ?? [])
        trashedIDs = Set(defaults.stringArray(forKey: "linkedTrashedIDs") ?? [])
        snoozedUntil = defaults.data(forKey: "linkedSnoozedUntil").flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        localFlagOverrides = defaults.data(forKey: "linkedFlagOverrides").flatMap { try? JSONDecoder().decode([String: Bool].self, from: $0) } ?? [:]
        localReadOverrides = defaults.data(forKey: "linkedReadOverrides").flatMap { try? JSONDecoder().decode([String: Bool].self, from: $0) } ?? [:]
        accounts = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([MailIdentity].self, from: $0) } ?? []
        // R1: the Keychain entry (set in Settings → Accounts) wins; the
        // Info.plist build setting is the fallback. The old UserDefaults
        // mirror migrates into the Keychain on first launch.
        let legacyID = defaults.string(forKey: "microsoftPublicClientID") ?? ""
        if UUID(uuidString: legacyID) != nil, OAuthClientIDStore.saved(OAuthClientIDStore.microsoftKeychainKey).isEmpty {
            OAuthClientIDStore.save(legacyID, keychainKey: OAuthClientIDStore.microsoftKeychainKey)
            defaults.removeObject(forKey: "microsoftPublicClientID")
        }
        microsoftClientID = OAuthClientIDStore.microsoft

        let initialAccounts = accounts
        let initialReply = replyQueue
        let initialArchived = archivedIDs
        let initialTrashed = trashedIDs
        let initialSnoozed = snoozedUntil
        let initialFlags = localFlagOverrides
        let initialReads = localReadOverrides
        Task {
            await localStore.migrateAndSyncAccounts(
                initialAccounts,
                replyQueue: initialReply,
                archivedIDs: initialArchived,
                trashedIDs: initialTrashed,
                snoozedUntil: initialSnoozed,
                flagOverrides: initialFlags,
                readOverrides: initialReads
            )
            // Hydrate session mirrors from durable state so mute survives
            // relaunch and the reconciler can release snoozes set before
            // this launch.
            do {
                guard let db = localStore.database else {
                    throw LinkMailError.message("The local mail database is unavailable.")
                }
                let muted = try await db.fetchMutedThreadIDs()
                mutedThreadIDs = Set(muted)
            } catch {
                recordOutboxIssue("Mute hydration failed: \(error.localizedDescription)")
            }
        }
    }

    func connect(_ candidate: MailIdentity, secret: String, accessToken: String? = nil,
                 smtpPassword: String? = nil,
                 report: (MailEndpoint, ConnectionCheck) -> Void = { _, _ in }) async throws -> MailIdentity {
        if candidate.provider == .outlook {
            guard let accessToken else { throw LinkMailError.message("Microsoft sign-in expired.") }
            var request = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/mailFolders/inbox?$select=id")!)
            request.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            try requireSuccess(response, data: data)
        } else if candidate.provider == .icloud {
            var failure: Error?
            for endpoint in [MailEndpoint.incoming, .outgoing] {
                try Task.checkCancellation()
                report(endpoint, .checking)
                do {
                    switch endpoint {
                    case .incoming:
                        let server = try await openInbox(candidate, secret: secret)
                        try await server.disconnect()
                    case .outgoing:
                        let server = try await openSMTP(candidate, secret: smtpPassword ?? secret)
                        try await server.disconnect()
                    }
                    try Task.checkCancellation()
                    report(endpoint, .connected)
                } catch {
                    try Task.checkCancellation()
                    failure = error
                    report(endpoint, .failed(error.localizedDescription))
                }
            }
            if let failure { throw failure }
        } else {
            let server = try await openInbox(candidate, secret: secret)
            try await server.disconnect()
            let smtp = try await openSMTP(candidate, secret: secret)
            try await smtp.disconnect()
        }
        try Task.checkCancellation()
        let existing = accounts.first { $0.provider == candidate.provider &&
            $0.address.caseInsensitiveCompare(candidate.address) == .orderedSame }
        var account = MailIdentity(id: existing?.id ?? candidate.id, name: candidate.name,
                                   address: candidate.address, provider: candidate.provider,
                                   credentialKey: existing?.credentialKey ?? candidate.credentialKey,
                                   oauthClientID: candidate.oauthClientID)
        account.setup = candidate.setup
        if let smtpPassword {
            let key = UUID().uuidString
            try CredentialVault.save(smtpPassword, for: key)
            account.smtpCredentialKey = key
        }
        do { try CredentialVault.save(secret, for: account.credentialKey) }
        catch {
            if let key = account.smtpCredentialKey { CredentialVault.delete(key) }
            throw error
        }
        accounts.removeAll { $0.id == account.id }
        accounts.append(account)
        persist()
        if let key = existing?.smtpCredentialKey { CredentialVault.delete(key) }
        Task { await localStore.persistAccount(account) }
        return account
    }

    private func openInbox(_ account: MailIdentity, secret: String) async throws -> IMAPServer {
        let endpoint = try Self.incomingEndpoint(for: account)
        let server = IMAPServer(host: endpoint.host, port: endpoint.port,
                               transportSecurity: Self.swiftMailSecurity(endpoint.security))
        try await server.connect()
        do {
            if account.provider == .gmail, let client = account.oauthClientID {
                let token = try await GoogleMailSignIn.accessToken(client: client, refresh: secret)
                try await server.authenticateXOAUTH2(email: account.address, accessToken: token)
            } else {
                let username = account.provider == .icloud ? String(account.address.prefix { $0 != "@" }) : account.address
                let override = account.setup?.username ?? ""
                try await server.login(username: override.isEmpty ? username : override, password: secret)
            }
            return server
        } catch { try? await server.disconnect(); throw error }
    }

    private func openSMTP(_ account: MailIdentity, secret: String) async throws -> SMTPServer {
        let endpoint = try Self.outgoingEndpoint(for: account)
        let smtp = SMTPServer(host: endpoint.host, port: endpoint.port,
                             transportSecurity: Self.swiftMailSecurity(endpoint.security))
        try await smtp.connect()
        do {
            if account.provider == .gmail, let client = account.oauthClientID {
                let token = try await GoogleMailSignIn.accessToken(client: client, refresh: secret)
                try await smtp.authenticateXOAUTH2(email: account.address, accessToken: token)
            } else {
                let setup = account.setup
                let username = [setup?.smtpUsername, setup?.username, account.address].compactMap { $0 }.first { !$0.isEmpty }
                try await smtp.login(username: username ?? account.address, password: secret)
            }
            return smtp
        } catch { try? await smtp.disconnect(); throw error }
    }

    // MARK: - Endpoint resolution (R1)

    /// Effective IMAP endpoint for an account: setup values first, then the
    /// provider domain fallback (`imap.<domain>`). Manual accounts have no
    /// domain and must carry explicit hosts.
    static func incomingEndpoint(for account: MailIdentity) throws -> ResolvedMailEndpoint {
        try AccountConnectionResolver.incoming(
            domain: account.provider.mailDomain,
            host: account.setup?.incomingHost,
            port: account.setup?.incomingPort,
            security: account.setup?.incomingSecurity
        )
    }

    /// Effective SMTP endpoint. iCloud keeps its historic STARTTLS default;
    /// every other provider defaults to implicit TLS on 465.
    static func outgoingEndpoint(for account: MailIdentity) throws -> ResolvedMailEndpoint {
        try AccountConnectionResolver.outgoing(
            domain: account.provider.mailDomain,
            host: account.setup?.outgoingHost,
            port: account.setup?.outgoingPort,
            security: account.setup?.outgoingSecurity,
            providerDefaultsToSTARTTLS: account.provider == .icloud
        )
    }

    private static func swiftMailSecurity(_ setting: MailTransportSetting) -> MailTransportSecurity {
        switch setting {
        case .implicitTLS: .implicitTLS
        case .startTLS: .startTLS
        case .unencrypted: .plainText
        }
    }

    func unlink(_ account: MailIdentity) {
        if let key = account.smtpCredentialKey { CredentialVault.delete(key) }
        CredentialVault.delete(account.credentialKey)
        accounts.removeAll { $0.id == account.id }
        persist()
        Task { await localStore.purgeAccount(id: account.id) }
    }

    // MARK: - Credential re-auth (R1)

    /// Per-account connectivity diagnostic for the Accounts & diagnostics pane.
    struct AccountDiagnostic: Equatable {
        var incoming = MailEndpointTestResult()
        var outgoing = MailEndpointTestResult()
        var isSuccess: Bool { incoming.isSuccess && outgoing.isSuccess }
    }

    /// Relaunches the OAuth (or device-code) flow for an OAuth-backed account
    /// and refreshes its stored credential in place — folders, rules, and
    /// history survive; no unlink/relink. Password accounts reconnect through
    /// their sign-in form instead.
    @discardableResult
    func reconnect(_ account: MailIdentity, from window: NSWindow) async throws -> MailIdentity {
        switch account.provider {
        case .outlook:
            let clientID = account.oauthClientID ?? microsoftClientID
            guard UUID(uuidString: clientID) != nil else {
                throw LinkMailError.message("Add a Microsoft client ID in Settings → Accounts before reconnecting.")
            }
            let device = try await MicrosoftSignIn.begin(clientID: clientID)
            let (_, refresh, access) = try await MicrosoftSignIn.complete(device)
            return try await connect(account, secret: refresh, accessToken: access)
        case .gmail:
            guard !OAuthClientIDStore.google.isEmpty else {
                throw LinkMailError.message("Add a Google client ID in Settings → Accounts before reconnecting.")
            }
            let auth = GoogleMailSignIn(window: window)
            let (_, secret) = try await auth.authorize(address: account.address)
            return try await connect(account, secret: secret)
        default:
            throw LinkMailError.message("This account signs in with a password. Reconnect it from its sign-in form.")
        }
    }

    /// Saves a fresh password for a password-backed account and verifies both
    /// endpoints before persisting — the in-place reconnect for manual and
    /// app-password providers.
    @discardableResult
    func reconnect(_ account: MailIdentity, password: String, smtpPassword: String? = nil,
                   report: (MailEndpoint, ConnectionCheck) -> Void = { _, _ in }) async throws -> MailIdentity {
        try await connect(account, secret: password, smtpPassword: smtpPassword, report: report)
    }

    // MARK: - Per-account diagnostics (R1)

    /// Tests both endpoints of an account with a real handshake and reports
    /// latency or the error string. Outlook is Graph-only: one authenticated
    /// Graph call validates the saved token; SMTP does not apply.
    func runConnectionTest(_ account: MailIdentity) async -> AccountDiagnostic {
        guard let secret = try? CredentialVault.read(account.credentialKey) else {
            let missing = MailEndpointTestResult(errorMessage: "No saved sign-in. Reconnect this account.")
            return AccountDiagnostic(incoming: missing, outgoing: missing)
        }
        if account.provider == .outlook {
            // Graph handles both directions; one authenticated call proves
            // the saved token works. No separate SMTP check applies.
            let result = await Self.measureEndpoint {
                try await Self.verifyOutlookToken(account: account, refresh: secret)
            }
            return AccountDiagnostic(incoming: result, outgoing: result)
        }
        async let incoming = Self.measureEndpoint {
            let server = try await self.openInbox(account, secret: secret)
            try await server.disconnect()
        }
        async let outgoing = Self.measureEndpoint {
            let smtp = try await self.openSMTP(account, secret: secret)
            try await smtp.disconnect()
        }
        return await AccountDiagnostic(incoming: incoming, outgoing: outgoing)
    }

    private static func measureEndpoint(_ attempt: @escaping () async throws -> Void) async -> MailEndpointTestResult {
        let start = Date()
        do {
            try await attempt()
            return MailEndpointTestResult(latencyMs: max(1, Int(Date().timeIntervalSince(start) * 1000)))
        } catch {
            return MailEndpointTestResult(errorMessage: error.localizedDescription)
        }
    }

    private static func verifyOutlookToken(account: MailIdentity, refresh: String) async throws {
        let token = try await MicrosoftSignIn.token(refreshToken: refresh, clientID: account.oauthClientID ?? "")
        var request = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/mailFolders/inbox?$select=id")!)
        request.setValue("Bearer \(token.0)", forHTTPHeaderField: "Authorization")
        let (_, response) = try await URLSession.shared.data(for: request)
        try requireSuccess(response, data: Data())
    }


    func fetchInbox(_ account: MailIdentity) async throws -> [InboxEnvelope] {
        var collected: [InboxEnvelope] = []
        try await syncInboxProgressively(account, batchSize: 25) { batch in
            collected.append(contentsOf: batch)
        }
        return collected.sorted { ($0.received ?? .distantPast) > ($1.received ?? .distantPast) }
    }

    // MARK: Provider-side search (SRC-02/07)

    /// Searches the account's INBOX on the server and returns lightweight hits.
    /// `SearchMerger` dedupes these against local results by internet message id.
    func remoteSearch(account: MailIdentity, text: String) async throws -> [SearchMerger.RemoteHit] {
        guard !text.isEmpty, account.provider.mailDomain != nil else { return [] }
        if account.provider == .outlook {
            return try await remoteSearchOutlook(account: account, text: text)
        }
        let password = try CredentialVault.read(account.credentialKey)
        let server = try await openInbox(account, secret: password)
        do {
            try await server.selectMailbox("INBOX")
            let uids: [SwiftMail.UID] = try await server.search(
                criteria: [.or(.from(text), .subject(text))],
                sortCriteria: []
            )
            guard !uids.isEmpty else {
                try? await server.disconnect()
                return []
            }
            var uidSet = MessageIdentifierSet<SwiftMail.UID>()
            for uid in uids { uidSet.insert(uid) }
            let infos = try await server.fetchMessageInfosBulk(using: uidSet, headerFields: Self.imapRequestedHeaders)
            try? await server.disconnect()
            return infos.compactMap { info in
                guard let subject = info.subject, !subject.isEmpty else { return nil }
                let sender = info.fromAddresses.mailboxes.first
                return SearchMerger.RemoteHit(
                    accountID: account.id,
                    internetMessageID: info.messageId?.description,
                    subject: subject,
                    sender: sender?.address ?? sender?.name ?? "",
                    received: info.internalDate ?? info.date,
                    snippet: ""
                )
            }
        } catch {
            try? await server.disconnect()
            throw error
        }
    }

    /// Graph-backed provider search for Outlook accounts (SRC-02).
    private func remoteSearchOutlook(account: MailIdentity, text: String) async throws -> [SearchMerger.RemoteHit] {
        let refresh = try CredentialVault.read(account.credentialKey)
        let token = try await MicrosoftSignIn.token(refreshToken: refresh, clientID: account.oauthClientID ?? microsoftClientID)
        if token.1 != refresh { try CredentialVault.save(token.1, for: account.credentialKey) }

        let query = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
        var request = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/messages?$search=\"\(query)\"&$top=25&$select=id,subject,from,receivedDateTime,bodyPreview")!)
        request.setValue("Bearer \(token.0)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        try requireSuccess(response, data: data)
        let page = try JSONDecoder().decode(GraphPage.self, from: data)
        return page.value.map { message in
            SearchMerger.RemoteHit(
                accountID: account.id,
                internetMessageID: nil,
                subject: message.subject ?? "",
                sender: message.from?.emailAddress.address ?? message.from?.emailAddress.name ?? "",
                received: message.receivedDateTime.flatMap(parseISODate),
                snippet: message.bodyPreview ?? ""
            )
        }
    }

    /// Progressive inbox sync:
    /// 1) Fetches total message count first (`syncStates[account.id].totalCount`)
    /// 2) Downloads the latest `batchSize` (25) messages first so the list fills immediately
    /// 3) Streams remaining older batches of `batchSize` while updating `downloadedCount` / `remainingCount`.
    func syncInboxProgressively(
        _ account: MailIdentity,
        batchSize: Int = 25,
        onBatch: @MainActor ([InboxEnvelope]) -> Void
    ) async throws {
        syncStates[account.id] = AccountSyncState(phase: .counting, totalCount: 0, downloadedCount: 0)
        do {
            // Reconcile first: any locally-applied mutation that has not yet
            // reached the server retries at the start of every sync (INB-07).
            await propagatePendingMutations(for: account.id)
            if account.provider == .outlook {
                try await syncOutlookProgressively(account, batchSize: batchSize, onBatch: onBatch)
                return
            }
            let password = try CredentialVault.read(account.credentialKey)
            let server = try await openInbox(account, secret: password)
            do {
                let selected = try await server.selectMailbox("INBOX")
                let totalCount = selected.messageCount
                syncStates[account.id] = AccountSyncState(
                    phase: totalCount == 0 ? .completed : .downloading,
                    totalCount: totalCount,
                    downloadedCount: 0
                )
                guard totalCount > 0 else {
                    try await server.logout()
                    return
                }

                var upperSeq = totalCount
                while upperSeq >= 1 {
                    try Task.checkCancellation()
                    let lowerSeq = max(1, upperSeq - batchSize + 1)
                    let seqSet = SequenceNumberSet(SequenceNumber(lowerSeq)...SequenceNumber(upperSeq))
                    let infos = try await server.fetchMessageInfosBulk(using: seqSet, headerFields: Self.imapRequestedHeaders)

                    // Emit newest headers first without downloading bodies/attachments yet
                    let orderedInfos = infos.sorted { ($0.sequenceNumber.value) > ($1.sequenceNumber.value) }
                    var batchOutput: [InboxEnvelope] = []
                    batchOutput.reserveCapacity(orderedInfos.count)
                    for info in orderedInfos {
                        try Task.checkCancellation()
                        guard let uid = info.uid else { continue }
                        let envelope = buildMinimalIMAPEnvelope(account: account, uid: uid, info: info)
                        imapInfosByEnvelopeID[envelope.id] = info
                        batchOutput.append(envelope)
                    }

                    if !batchOutput.isEmpty {
                        var current = syncStates[account.id] ?? AccountSyncState(phase: .downloading, totalCount: totalCount, downloadedCount: 0)
                        current.downloadedCount = min(totalCount, current.downloadedCount + batchOutput.count)
                        syncStates[account.id] = current

                        await localStore.persistEnvelopes(batchOutput, for: account, folderRole: .inbox)
                        onBatch(batchOutput)
                    }
                    upperSeq = lowerSeq - 1
                }

                try await server.logout()
                var finalState = syncStates[account.id] ?? AccountSyncState()
                finalState.phase = .completed
                finalState.downloadedCount = totalCount
                syncStates[account.id] = finalState
            } catch {
                try? await server.logout()
                throw error
            }
        } catch is CancellationError {
            var cancelledState = syncStates[account.id] ?? AccountSyncState()
            cancelledState.phase = .idle
            syncStates[account.id] = cancelledState
            throw CancellationError()
        } catch {
            var errState = syncStates[account.id] ?? AccountSyncState()
            errState.phase = .failed(error.localizedDescription)
            syncStates[account.id] = errState
            throw error
        }
    }

    /// Downloads the full message body, inline images, and attachments on demand when a user opens an email.
    func fetchFullMessage(for envelope: InboxEnvelope, account: MailIdentity) async throws -> InboxEnvelope {
        if envelope.hasFullBody {
            return await localStore.hydratePayloads(for: envelope)
        }
        if account.provider == .outlook {
            return try await fetchFullOutlookMessage(for: envelope, account: account)
        }

        let password = try CredentialVault.read(account.credentialKey)
        let server = try await openInbox(account, secret: password)
        do {
            let selected = try await server.selectMailbox("INBOX")
            let info = try await resolveIMAPMessageInfo(for: envelope, selectedCount: selected.messageCount, server: server)
            let uid = info.uid ?? SwiftMail.UID(envelope.providerUID ?? 0)
            let message = try await server.fetchMessage(from: info)
            let full = buildIMAPEnvelope(account: account, uid: uid, info: info, message: message)
            try await server.logout()
            imapInfosByEnvelopeID[full.id] = info
            await localStore.persistEnvelopes([full], for: account, folderRole: .inbox)
            // RCP-03: an inbound read receipt (message/disposition-notification
            // part) is recorded against the original message so the sent view
            // can show it. Best-effort: a malformed report never blocks the read.
            await recordIncomingMDN(in: message, account: account)
            return full
        } catch {
            try? await server.logout()
            throw error
        }
    }

    /// RCP-03: records an inbound read receipt. When the fetched message
    /// carries a `message/disposition-notification` part, the parsed report is
    /// persisted as a `MessageReceiptRecord` keyed to the original message id
    /// (from `Original-Message-ID` / `In-Reply-To`), so the sent view can show
    /// that a recipient read the message. Best-effort: failures are recorded
    /// as an outbox-style issue, never thrown.
    private func recordIncomingMDN(in message: SwiftMail.Message, account: MailIdentity) async {
        guard let part = message.parts.first(where: {
            $0.contentType.lowercased().contains("message/disposition-notification")
        }), let data = part.data,
           let body = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
           let report = MDN.parseReport(body) else { return }
        let originalID = report.originalMessageID
            ?? message.header.inReplyTo.map { ThreadHeaderScanner.sanitizeID("\($0)") }
        guard let originalID else { return }
        do {
            guard let db = localStore.database else { return }
            try await db.recordMessageReceipt(MessageReceiptRecord(
                accountID: account.id,
                messageID: originalID,
                recipientAddress: report.finalRecipient ?? "",
                receiptType: "mdn",
                status: report.disposition.rawValue
            ))
        } catch {
            recordOutboxIssue("Could not record the read receipt: \(error.localizedDescription)")
        }
    }

    private func resolveIMAPMessageInfo(
        for envelope: InboxEnvelope,
        selectedCount: Int,
        server: IMAPServer
    ) async throws -> MessageInfo {
        let targetUID = envelope.providerUID ?? UInt32(envelope.id.split(separator: ":").last ?? "")
        if let cached = imapInfosByEnvelopeID[envelope.id],
           targetUID == nil || cached.uid?.value == targetUID {
            return cached
        }
        if let seq = envelope.sequenceNumber, Int(seq) >= 1, Int(seq) <= selectedCount {
            let seqSet = SequenceNumberSet(SequenceNumber(Int(seq))...SequenceNumber(Int(seq)))
            let infos = try await server.fetchMessageInfosBulk(using: seqSet, headerFields: Self.imapRequestedHeaders)
            if let match = infos.first(where: { targetUID == nil || $0.uid?.value == targetUID }) {
                return match
            }
        }
        if let targetUID {
            var upperSeq = selectedCount
            let pageSize = 50
            while upperSeq >= 1 {
                try Task.checkCancellation()
                let lowerSeq = max(1, upperSeq - pageSize + 1)
                let seqSet = SequenceNumberSet(SequenceNumber(lowerSeq)...SequenceNumber(upperSeq))
                let infos = try await server.fetchMessageInfosBulk(using: seqSet, headerFields: Self.imapRequestedHeaders)
                if let match = infos.first(where: { $0.uid?.value == targetUID }) {
                    return match
                }
                upperSeq = lowerSeq - 1
            }
        }
        throw LinkMailError.message("This message is no longer available in INBOX.")
    }

    private func extractIMAPHeadersAndAddresses(from info: MessageInfo) -> (rawHeaders: [MailCore.HeaderField], to: String, cc: String, replyAddress: String, hasListHeader: Bool, threadHeaders: ThreadHeaderScanner.ThreadHeaders) {
        var rawHeaders: [MailCore.HeaderField] = []
        if let ordered = info.additionalHeaderFields, !ordered.isEmpty {
            rawHeaders = ordered.map { MailCore.HeaderField(name: $0.name, value: $0.value) }
        } else if let fields = info.additionalFields {
            rawHeaders = fields.map { MailCore.HeaderField(name: $0.key, value: $0.value) }
                .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        if let mid = info.messageId, !rawHeaders.contains(where: { $0.name.caseInsensitiveCompare("Message-ID") == .orderedSame }) {
            rawHeaders.append(MailCore.HeaderField(name: "Message-ID", value: "\(mid)"))
        }
        if let replyToID = info.inReplyTo, !rawHeaders.contains(where: { $0.name.caseInsensitiveCompare("In-Reply-To") == .orderedSame }) {
            rawHeaders.append(MailCore.HeaderField(name: "In-Reply-To", value: "\(replyToID)"))
        }
        let toAddresses = info.toAddresses.mailboxes.map(\.address).joined(separator: ", ")
        let ccAddresses = info.ccAddresses.mailboxes.map(\.address).joined(separator: ", ")
        let replyAddress = (info.replyToAddresses.isEmpty ? info.fromAddresses : info.replyToAddresses).mailboxes.map(\.address).joined(separator: ", ")
        let hasListHeader = rawHeaders.contains { ["list-id", "list-unsubscribe"].contains($0.name.lowercased()) }
        // Prefer the typed ENVELOPE fields; fall back to scanning the raw list.
        let scanned = ThreadHeaderScanner.scan(rawHeaders)
        let threadHeaders = ThreadHeaderScanner.ThreadHeaders(
            messageID: info.messageId.map { ThreadHeaderScanner.sanitizeID("\($0)") } ?? scanned.messageID,
            inReplyTo: info.inReplyTo.map { ThreadHeaderScanner.sanitizeID("\($0)") } ?? scanned.inReplyTo,
            references: info.references.map { $0.map { ThreadHeaderScanner.sanitizeID("\($0)") } } ?? scanned.references
        )
        return (rawHeaders, toAddresses, ccAddresses, replyAddress, hasListHeader, threadHeaders)
    }

    private func buildMinimalIMAPEnvelope(
        account: MailIdentity,
        uid: SwiftMail.UID,
        info: MessageInfo
    ) -> InboxEnvelope {
        let meta = extractIMAPHeadersAndAddresses(from: info)
        return InboxEnvelope(
            accountID: account.id,
            flagged: info.flags.contains { if case .flagged = $0 { true } else { false } },
            subscription: meta.hasListHeader,
            id: "\(account.id):\(uid.value)",
            subject: info.subject ?? "(No subject)",
            sender: info.from ?? "Unknown sender",
            replyAddress: meta.replyAddress,
            unread: !info.flags.contains(where: { if case .seen = $0 { true } else { false } }),
            received: info.internalDate ?? info.date,
            snippet: "",
            body: nil,
            htmlBody: nil,
            toAddresses: meta.to,
            ccAddresses: meta.cc,
            inlineImages: [:],
            attachments: [],
            rawHeaders: meta.rawHeaders,
            hasFullBody: false,
            providerUID: uid.value,
            sequenceNumber: info.sequenceNumber.value,
            internetMessageID: meta.threadHeaders.messageID,
            inReplyTo: meta.threadHeaders.inReplyTo,
            references: meta.threadHeaders.references
        )
    }

    private func buildIMAPEnvelope(
        account: MailIdentity,
        uid: SwiftMail.UID,
        info: MessageInfo,
        message: SwiftMail.Message
    ) -> InboxEnvelope {
        let htmlBody = message.htmlBody
        let plainBody = message.textBody ?? htmlBody.map(HTMLSanitizer.plainText(from:)) ?? ""
        var inlineImages: [String: InlineImageResource] = [:]
        for part in message.parts {
            if let rawCID = part.contentId, let data = part.data {
                let cid = rawCID.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\n"))
                if !cid.isEmpty {
                    inlineImages[cid] = InlineImageResource(
                        contentID: cid,
                        mimeType: part.contentType.lowercased(),
                        data: data
                    )
                }
            }
        }
        let attachments = message.attachments.enumerated().map { idx, part in
            let rawName = part.filename ?? "attachment-\(idx + 1)"
            let cleanName = URL(fileURLWithPath: rawName.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
            return EmailAttachment(
                id: "\(account.id):\(uid.value):\(idx)",
                filename: cleanName.isEmpty ? "attachment" : cleanName,
                mimeType: part.contentType.lowercased(),
                byteSize: part.size ?? part.data?.count ?? 0,
                data: part.data
            )
        }
        let meta = extractIMAPHeadersAndAddresses(from: info)

        return InboxEnvelope(
            accountID: account.id,
            flagged: info.flags.contains { if case .flagged = $0 { true } else { false } },
            subscription: meta.hasListHeader || plainBody.localizedCaseInsensitiveContains("unsubscribe"),
            id: "\(account.id):\(uid.value)",
            subject: info.subject ?? "(No subject)",
            sender: info.from ?? "Unknown sender",
            replyAddress: meta.replyAddress,
            unread: !info.flags.contains(where: { if case .seen = $0 { true } else { false } }),
            received: info.internalDate ?? info.date,
            snippet: String(plainBody.prefix(180)),
            body: plainBody,
            htmlBody: htmlBody,
            toAddresses: meta.to,
            ccAddresses: meta.cc,
            inlineImages: inlineImages,
            attachments: attachments,
            rawHeaders: meta.rawHeaders,
            hasFullBody: true,
            providerUID: uid.value,
            sequenceNumber: info.sequenceNumber.value,
            internetMessageID: meta.threadHeaders.messageID,
            inReplyTo: meta.threadHeaders.inReplyTo,
            references: meta.threadHeaders.references
        )
    }

    func send(_ draft: MailDraft, store: ComposeStore) async throws {
        guard let account = accounts.first(where: { $0.id == draft.account }) else {
            throw LinkMailError.message("Choose a linked account in From before sending.")
        }
        let recipients = try parseAddresses(draft.to)
        guard !recipients.isEmpty else { throw LinkMailError.message("Add at least one valid To address.") }
        if account.provider == .outlook {
            try await sendOutlook(draft, account: account, store: store)
        } else {
            try await sendSMTP(draft, account: account, recipients: recipients, store: store)
        }
    }

    private func sendOutlook(_ draft: MailDraft, account: MailIdentity, store: ComposeStore) async throws {
        let refresh = try CredentialVault.read(account.credentialKey)
        let token = try await MicrosoftSignIn.token(refreshToken: refresh, clientID: account.oauthClientID ?? microsoftClientID)
        try CredentialVault.save(token.1, for: account.credentialKey)
        func rows(_ source: String) throws -> [[String: Any]] {
            try parseAddresses(source).map { ["emailAddress": ["address": $0.address]] }
        }
        let files = try draft.attachments.map { item -> [String: Any] in
            let data = try Data(contentsOf: store.file(item, in: draft.id))
            guard data.count <= 3_000_000 else {
                throw LinkMailError.message("Outlook’s simple attachment send supports files up to 3 MB. Remove the larger file or use Outlook to send it.")
            }
            let mime = UTType(filenameExtension: item.name.split(separator: ".").last.map(String.init) ?? "")?.preferredMIMEType ?? "application/octet-stream"
            return ["@odata.type": "#microsoft.graph.fileAttachment", "name": item.name,
                    "contentType": mime, "contentBytes": data.base64EncodedString()]
        }
        var message: [String: Any] = [
            "subject": draft.subject,
            "body": ["contentType": "Text", "content": String(draft.body.characters)],
            "toRecipients": try rows(draft.to), "ccRecipients": try rows(draft.cc), "bccRecipients": try rows(draft.bcc)
        ]
        // ACC-04: an explicit alias From address overrides the account default.
        let fromAddress = draft.from.trimmingCharacters(in: .whitespaces)
        if !fromAddress.isEmpty, fromAddress.caseInsensitiveCompare(account.address) != .orderedSame {
            message["from"] = ["emailAddress": ["address": fromAddress]]
        }
        if !files.isEmpty { message["attachments"] = files }
        let payload: [String: Any] = ["message": message, "saveToSentItems": true]
        var request = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/sendMail")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token.0)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        try requireSuccess(response, data: data)
    }

    private func sendSMTP(_ draft: MailDraft, account: MailIdentity, recipients: [EmailAddress], store: ComposeStore) async throws {
        let attachments = try draft.attachments.map { attachment in
            let url = store.file(attachment, in: draft.id)
            return try Attachment(fileURL: url)
        }
        // ACC-04: an explicit alias From address overrides the account default.
        let fromAddress = draft.from.trimmingCharacters(in: .whitespaces)
        let sender = fromAddress.isEmpty
            ? EmailAddress(address: account.address)
            : EmailAddress(name: account.name, address: fromAddress)
        var email = Email(sender: sender,
                          recipients: recipients,
                          ccRecipients: try parseAddresses(draft.cc),
                          bccRecipients: try parseAddresses(draft.bcc),
                          subject: draft.subject, textBody: String(draft.body.characters),
                          attachments: attachments.isEmpty ? nil : attachments)
        // RCP-01/02: per-message opt-in read-receipt request, headers only.
        // additionalHeaders is a public var on SwiftMail's Email (a struct) at
        // the pinned revision; the initializer does not take it, so set it
        // here. Swift only reports unused-var warnings, never errors, so a
        // `var` assignment is safe even on the no-receipt path.
        if draft.requestReadReceipt == true {
            email.additionalHeaders = ReadReceiptHeaders.headers(replyAddress: sender.address)
        }
        let smtp = try await openSMTP(account, secret: CredentialVault.read(account.smtpCredentialKey ?? account.credentialKey))
        defer { Task { try? await smtp.disconnect() } }
        _ = try await smtp.sendEmail(email)
    }

    /// RCP-03: sends an RFC 3798 read receipt for `message` when the sender
    /// asked for one (`Disposition-Notification-To` in its headers). The MDN
    /// is assembled locally (MailCore) and transmitted verbatim via the
    /// public `sendRawMessage` — no backend, no tracking pixels. Never
    /// automatic: the user taps the action in the reader.
    func sendReadReceipt(for message: InboxEnvelope, from accountID: String?) async throws {
        guard let account = accounts.first(where: { $0.id == (accountID ?? message.accountID) }) else {
            throw MailConnectionError.accountNotFound
        }
        let originalID = message.internetMessageID.map { "<\($0)>" } ?? "<\(message.id)@macmail.local>"
        let mdnID = "<\(UUID().uuidString.lowercased())@macmail.mdn>"
        let raw = MDN.reportMessage(
            from: account.address,
            to: message.replyAddress,
            originalSubject: message.subject,
            originalMessageID: originalID,
            disposition: .displayed,
            finalRecipient: account.address,
            messageID: mdnID
        )
        let smtp = try await openSMTP(account, secret: CredentialVault.read(account.smtpCredentialKey ?? account.credentialKey))
        defer { Task { try? await smtp.disconnect() } }
        _ = try await smtp.sendRawMessage(
            raw,
            from: EmailAddress(address: account.address),
            to: [EmailAddress(address: message.replyAddress)]
        )
    }

    private enum MailConnectionError: Error {
        case accountNotFound
    }

    private struct GraphFolderInfo: Decodable { let totalItemCount: Int? }
    private struct GraphPage: Decodable {
        let value: [GraphMessage]
        let nextLink: String?
        enum CodingKeys: String, CodingKey {
            case value
            case nextLink = "@odata.nextLink"
        }
    }
    private struct GraphAttachmentPage: Decodable { let value: [GraphAttachment] }
    private struct GraphAttachment: Decodable {
        let id: String
        let name: String?
        let contentType: String?
        let size: Int?
        let isInline: Bool?
        let contentId: String?
        let contentBytes: String?
    }
    private struct GraphMessage: Decodable {
        let id: String
        let subject: String?
        let from: Recipient?
        let toRecipients: [Recipient]?
        let ccRecipients: [Recipient]?
        let replyTo: [Recipient]?
        let receivedDateTime: String?
        let isRead: Bool?
        let hasAttachments: Bool?
        struct FollowUp: Decodable { let flagStatus: String? }
        struct Header: Decodable { let name: String; let value: String? }
        let flag: FollowUp?
        let internetMessageHeaders: [Header]?
        let bodyPreview: String?
        let body: GraphBody?
        struct Recipient: Decodable { let emailAddress: Email }
        struct Email: Decodable { let name: String?; let address: String? }
        struct GraphBody: Decodable { let contentType: String?; let content: String? }
    }

    private func syncOutlookProgressively(
        _ account: MailIdentity,
        batchSize: Int,
        onBatch: @MainActor ([InboxEnvelope]) -> Void
    ) async throws {
        let refresh = try CredentialVault.read(account.credentialKey)
        let token = try await MicrosoftSignIn.token(refreshToken: refresh, clientID: account.oauthClientID ?? microsoftClientID)
        if token.1 != refresh { try CredentialVault.save(token.1, for: account.credentialKey) }

        // 1. Fetch total count first
        var countRequest = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/mailFolders/inbox?$select=totalItemCount")!)
        countRequest.setValue("Bearer \(token.0)", forHTTPHeaderField: "Authorization")
        let (countData, countResponse) = try await URLSession.shared.data(for: countRequest)
        try requireSuccess(countResponse, data: countData)
        let totalCount = try JSONDecoder().decode(GraphFolderInfo.self, from: countData).totalItemCount ?? 0
        syncStates[account.id] = AccountSyncState(
            phase: totalCount == 0 ? .completed : .downloading,
            totalCount: totalCount,
            downloadedCount: 0
        )
        guard totalCount > 0 else { return }

        // 2. Paginate minimal list metadata (no full body/attachments until clicked)
        var nextURL: String? = "https://graph.microsoft.com/v1.0/me/mailFolders/inbox/messages?$top=\(batchSize)&$orderby=receivedDateTime%20desc&$select=id,subject,from,toRecipients,ccRecipients,replyTo,receivedDateTime,isRead,bodyPreview,hasAttachments,flag,internetMessageHeaders"
        while let urlString = nextURL, let url = URL(string: urlString) {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.setValue("Bearer \(token.0)", forHTTPHeaderField: "Authorization")
            let (data, response) = try await URLSession.shared.data(for: request)
            try requireSuccess(response, data: data)
            let page = try JSONDecoder().decode(GraphPage.self, from: data)
            let batch = page.value.map { mapGraphMessage($0, account: account, includeBody: false) }
            if !batch.isEmpty {
                await localStore.persistEnvelopes(batch, for: account, folderRole: .inbox)
                onBatch(batch)
            }
            var current = syncStates[account.id] ?? AccountSyncState(phase: .downloading, totalCount: totalCount, downloadedCount: 0)
            current.downloadedCount = min(max(totalCount, current.downloadedCount + batch.count), current.downloadedCount + batch.count)
            if current.totalCount < current.downloadedCount { current.totalCount = current.downloadedCount }
            syncStates[account.id] = current
            nextURL = page.nextLink
        }

        var done = syncStates[account.id] ?? AccountSyncState()
        done.phase = .completed
        if done.totalCount == 0 { done.totalCount = done.downloadedCount }
        syncStates[account.id] = done
    }

    private func fetchFullOutlookMessage(for envelope: InboxEnvelope, account: MailIdentity) async throws -> InboxEnvelope {
        let prefix = account.id + ":"
        let graphID = envelope.id.hasPrefix(prefix) ? String(envelope.id.dropFirst(prefix.count)) : envelope.id
        let encodedID = graphID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? graphID

        let refresh = try CredentialVault.read(account.credentialKey)
        let token = try await MicrosoftSignIn.token(refreshToken: refresh, clientID: account.oauthClientID ?? microsoftClientID)
        if token.1 != refresh { try CredentialVault.save(token.1, for: account.credentialKey) }

        var msgRequest = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/messages/\(encodedID)?$select=id,subject,from,toRecipients,ccRecipients,replyTo,receivedDateTime,isRead,bodyPreview,body,hasAttachments,flag,internetMessageHeaders")!)
        msgRequest.setValue("Bearer \(token.0)", forHTTPHeaderField: "Authorization")
        let (msgData, msgResponse) = try await URLSession.shared.data(for: msgRequest)
        try requireSuccess(msgResponse, data: msgData)
        let graphMsg = try JSONDecoder().decode(GraphMessage.self, from: msgData)

        var attachments: [EmailAttachment] = []
        var inlineImages: [String: InlineImageResource] = [:]
        if graphMsg.hasAttachments == true {
            var attRequest = URLRequest(url: URL(string: "https://graph.microsoft.com/v1.0/me/messages/\(encodedID)/attachments")!)
            attRequest.setValue("Bearer \(token.0)", forHTTPHeaderField: "Authorization")
            let (attData, attResponse) = try await URLSession.shared.data(for: attRequest)
            try requireSuccess(attResponse, data: attData)
            let attPage = try JSONDecoder().decode(GraphAttachmentPage.self, from: attData)
            for item in attPage.value {
                let rawData = item.contentBytes.flatMap { Data(base64Encoded: $0) }
                let mime = (item.contentType ?? "application/octet-stream").lowercased()
                if item.isInline == true, let rawCID = item.contentId, let rawData {
                    let cid = rawCID.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\n"))
                    if !cid.isEmpty {
                        inlineImages[cid] = InlineImageResource(contentID: cid, mimeType: mime, data: rawData)
                    }
                } else {
                    let rawName = item.name ?? "attachment"
                    let cleanName = URL(fileURLWithPath: rawName.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
                    attachments.append(
                        EmailAttachment(
                            id: "\(envelope.id):\(item.id)",
                            filename: cleanName.isEmpty ? "attachment" : cleanName,
                            mimeType: mime,
                            byteSize: item.size ?? rawData?.count ?? 0,
                            data: rawData
                        )
                    )
                }
            }
        }

        let full = mapGraphMessage(graphMsg, account: account, includeBody: true, inlineImages: inlineImages, attachments: attachments)
        await localStore.persistEnvelopes([full], for: account, folderRole: .inbox)
        return full
    }

    private func mapGraphMessage(
        _ message: GraphMessage,
        account: MailIdentity,
        includeBody: Bool,
        inlineImages: [String: InlineImageResource] = [:],
        attachments: [EmailAttachment] = []
    ) -> InboxEnvelope {
        let address = message.from?.emailAddress.address ?? "Unknown sender"
        let sender = message.from?.emailAddress.name.map { "\($0) <\(address)>" } ?? address
        let isHTML = includeBody && message.body?.contentType?.lowercased() == "html"
        let rawContent = includeBody ? message.body?.content : nil
        let htmlBody = isHTML ? rawContent : nil
        let textBody: String? = includeBody
            ? (isHTML ? rawContent.map(HTMLSanitizer.plainText(from:)) : (rawContent ?? message.bodyPreview))
            : nil
        func formatList(_ list: [GraphMessage.Recipient]?) -> String {
            (list ?? []).compactMap { item in
                guard let addr = item.emailAddress.address else { return nil }
                return item.emailAddress.name.map { "\($0) <\(addr)>" } ?? addr
            }.joined(separator: ", ")
        }
        let rawHeaders = (message.internetMessageHeaders ?? []).map {
            MailCore.HeaderField(name: $0.name, value: $0.value ?? "")
        }
        let threadHeaders = ThreadHeaderScanner.scan(rawHeaders)
        return InboxEnvelope(accountID: account.id, flagged: message.flag?.flagStatus == "flagged",
                             subscription: rawHeaders.contains { ["list-id", "list-unsubscribe"].contains($0.name.lowercased()) } || (rawContent ?? "").localizedCaseInsensitiveContains("unsubscribe"),
                             id: "\(account.id):\(message.id)", subject: message.subject ?? "(No subject)",
                             sender: sender, replyAddress: (message.replyTo?.isEmpty == false ? message.replyTo ?? [] : [message.from].compactMap { $0 }).compactMap { $0.emailAddress.address }.joined(separator: ", "), unread: !(message.isRead ?? true),
                             received: message.receivedDateTime.flatMap(parseISODate),
                             snippet: message.bodyPreview ?? "", body: textBody,
                             htmlBody: htmlBody,
                             toAddresses: formatList(message.toRecipients),
                             ccAddresses: formatList(message.ccRecipients),
                             inlineImages: inlineImages,
                             attachments: attachments,
                             rawHeaders: rawHeaders,
                             hasFullBody: includeBody,
                             internetMessageID: threadHeaders.messageID,
                             inReplyTo: threadHeaders.inReplyTo,
                             references: threadHeaders.references)
    }

    private func persist() {
        defaults.set(try? JSONEncoder().encode(accounts), forKey: key)
    }
}