import Foundation
import MailCore

// MARK: - Accounts, Identities & Addresses

public enum MailProviderKind: String, Codable, CaseIterable, Sendable {
    case icloud, outlook, gmail, yahoo, fastmail, imap, jmap, local
}

public struct AccountRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var provider: MailProviderKind
    public var displayName: String
    public var email: String
    public var colorRGB: Int
    public var credentialRef: String
    public var smtpCredentialRef: String?
    public var oauthClientID: String?
    public var username: String?
    public var smtpUsername: String?
    public var imapHost: String?
    public var imapPort: Int?
    public var imapTLS: String?
    public var smtpHost: String?
    public var smtpPort: Int?
    public var smtpTLS: String?
    public var jmapSessionURL: String?
    public var includeInUnified: Bool
    public var enabled: Bool
    public var capabilitiesJSON: String
    public var syncStatus: String
    public var lastSyncError: String?
    public var cloudSyncEnabled: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        provider: MailProviderKind,
        displayName: String,
        email: String,
        colorRGB: Int = 0x4285F4,
        credentialRef: String,
        smtpCredentialRef: String? = nil,
        oauthClientID: String? = nil,
        username: String? = nil,
        smtpUsername: String? = nil,
        imapHost: String? = nil,
        imapPort: Int? = nil,
        imapTLS: String? = nil,
        smtpHost: String? = nil,
        smtpPort: Int? = nil,
        smtpTLS: String? = nil,
        jmapSessionURL: String? = nil,
        includeInUnified: Bool = true,
        enabled: Bool = true,
        capabilitiesJSON: String = "{}",
        syncStatus: String = "idle",
        lastSyncError: String? = nil,
        cloudSyncEnabled: Bool = false,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.provider = provider
        self.displayName = displayName
        self.email = email
        self.colorRGB = colorRGB
        self.credentialRef = credentialRef
        self.smtpCredentialRef = smtpCredentialRef
        self.oauthClientID = oauthClientID
        self.username = username
        self.smtpUsername = smtpUsername
        self.imapHost = imapHost
        self.imapPort = imapPort
        self.imapTLS = imapTLS
        self.smtpHost = smtpHost
        self.smtpPort = smtpPort
        self.smtpTLS = smtpTLS
        self.jmapSessionURL = jmapSessionURL
        self.includeInUnified = includeInUnified
        self.enabled = enabled
        self.capabilitiesJSON = capabilitiesJSON
        self.syncStatus = syncStatus
        self.lastSyncError = lastSyncError
        self.cloudSyncEnabled = cloudSyncEnabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct IdentityRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String
    public var address: String
    public var displayName: String
    public var signatureID: String?
    public var isDefault: Bool
    public var verified: Bool
    public var cloudID: String?
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        accountID: String,
        address: String,
        displayName: String,
        signatureID: String? = nil,
        isDefault: Bool = false,
        verified: Bool = true,
        cloudID: String? = nil,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.accountID = accountID
        self.address = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.displayName = displayName
        self.signatureID = signatureID
        self.isDefault = isDefault
        self.verified = verified
        self.cloudID = cloudID
        self.updatedAt = updatedAt
    }
}

public struct AddressRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String?
    public var normalizedAddress: String
    public var displayName: String?
    public var source: String
    public var preferredIdentityID: String?
    public var avatarRef: String?
    public var messageCount: Int
    public var lastSeenAt: Date

    public init(
        id: String = UUID().uuidString,
        accountID: String? = nil,
        normalizedAddress: String,
        displayName: String? = nil,
        source: String = "message",
        preferredIdentityID: String? = nil,
        avatarRef: String? = nil,
        messageCount: Int = 1,
        lastSeenAt: Date = .now
    ) {
        self.id = id
        self.accountID = accountID
        self.normalizedAddress = normalizedAddress.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.displayName = displayName
        self.source = source
        self.preferredIdentityID = preferredIdentityID
        self.avatarRef = avatarRef
        self.messageCount = messageCount
        self.lastSeenAt = lastSeenAt
    }
}

public struct SenderRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String?
    public var email: String
    public var domain: String
    public var displayName: String?
    public var avatarURL: String?
    public var avatarMimeType: String?
    public var avatarImageData: Data?
    public var avatarBlobRef: String?
    public var avatarSourceKind: String?
    public var firstMessageID: String?
    public var firstReceivedAt: Date
    public var lastMessageID: String?
    public var lastReceivedAt: Date
    public var messageCount: Int
    public var isVerifiedBIMI: Bool
    public var isNewsletter: Bool
    public var listUnsubscribe: String?
    public var unsubscribeURL: String?
    public var unsubscribeMailto: String?
    public var supportsOneClickUnsubscribe: Bool
    public var listID: String?
    public var unsubscribedAt: Date?
    public var screenerState: ScreenerState
    public var category: String
    public var isTrusted: Bool
    public var isBlocked: Bool
    public var alwaysLoadImages: Bool
    public var displayModeOverride: String?
    public var notes: String?
    public var metadataJSON: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        accountID: String? = nil,
        email: String,
        domain: String? = nil,
        displayName: String? = nil,
        avatarURL: String? = nil,
        avatarMimeType: String? = nil,
        avatarImageData: Data? = nil,
        avatarBlobRef: String? = nil,
        avatarSourceKind: String? = nil,
        firstMessageID: String? = nil,
        firstReceivedAt: Date = .now,
        lastMessageID: String? = nil,
        lastReceivedAt: Date? = nil,
        messageCount: Int = 1,
        isVerifiedBIMI: Bool = false,
        isNewsletter: Bool = false,
        listUnsubscribe: String? = nil,
        unsubscribeURL: String? = nil,
        unsubscribeMailto: String? = nil,
        supportsOneClickUnsubscribe: Bool = false,
        listID: String? = nil,
        unsubscribedAt: Date? = nil,
        screenerState: ScreenerState = .pending,
        category: String = "primary",
        isTrusted: Bool = false,
        isBlocked: Bool = false,
        alwaysLoadImages: Bool = false,
        displayModeOverride: String? = nil,
        notes: String? = nil,
        metadataJSON: String = "{}",
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        let normalizedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.id = id
        self.accountID = accountID
        self.email = normalizedEmail
        self.domain = domain?.lowercased() ?? (normalizedEmail.split(separator: "@").last.map(String.init) ?? "")
        self.displayName = displayName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true ? nil : displayName
        self.avatarURL = avatarURL
        self.avatarMimeType = avatarMimeType
        self.avatarImageData = avatarImageData
        self.avatarBlobRef = avatarBlobRef
        self.avatarSourceKind = avatarSourceKind
        self.firstMessageID = firstMessageID
        self.firstReceivedAt = firstReceivedAt
        self.lastMessageID = lastMessageID ?? firstMessageID
        self.lastReceivedAt = lastReceivedAt ?? firstReceivedAt
        self.messageCount = messageCount
        self.isVerifiedBIMI = isVerifiedBIMI
        self.isNewsletter = isNewsletter
        self.listUnsubscribe = listUnsubscribe ?? unsubscribeURL ?? unsubscribeMailto
        self.unsubscribeURL = unsubscribeURL
        self.unsubscribeMailto = unsubscribeMailto
        self.supportsOneClickUnsubscribe = supportsOneClickUnsubscribe
        self.listID = listID
        self.unsubscribedAt = unsubscribedAt
        self.screenerState = screenerState
        self.category = category.lowercased()
        self.isTrusted = isTrusted
        self.isBlocked = isBlocked
        self.alwaysLoadImages = alwaysLoadImages
        self.displayModeOverride = displayModeOverride
        self.notes = notes
        self.metadataJSON = metadataJSON
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var resolvedAvatarSource: EmailAvatarSource? {
        if let data = avatarImageData, let mime = avatarMimeType {
            return .embedded(data: data, mimeType: mime)
        }
        if let urlStr = avatarURL, let url = URL(string: urlStr) {
            return .url(url)
        }
        return nil
    }

    public var preferredUnsubscribeURL: URL? {
        if let unsubscribeURL, let url = URL(string: unsubscribeURL) {
            return url
        }
        if let listUnsubscribe, let url = URL(string: listUnsubscribe) {
            return url
        }
        if let unsubscribeMailto, let url = URL(string: unsubscribeMailto) {
            return url
        }
        return nil
    }
}

// MARK: - Folders & Memberships

public enum FolderRole: String, Codable, CaseIterable, Sendable {
    case inbox, sent, drafts, archive, trash, spam, custom, label, local
}

public struct FolderRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String?
    public var providerID: String
    public var name: String
    public var role: FolderRole
    public var parentID: String?
    public var isLocal: Bool
    public var isHiddenFromAgents: Bool
    public var uidValidity: Int64?
    public var highestModseq: Int64?
    public var syncCursor: String?
    public var unreadCount: Int
    public var totalCount: Int
    public var sortOrder: Int
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        accountID: String?,
        providerID: String,
        name: String,
        role: FolderRole = .custom,
        parentID: String? = nil,
        isLocal: Bool = false,
        isHiddenFromAgents: Bool? = nil,
        uidValidity: Int64? = nil,
        highestModseq: Int64? = nil,
        syncCursor: String? = nil,
        unreadCount: Int = 0,
        totalCount: Int = 0,
        sortOrder: Int = 0,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.accountID = accountID
        self.providerID = providerID
        self.name = name
        self.role = role
        self.parentID = parentID
        self.isLocal = isLocal || accountID == nil || role == .local
        self.isHiddenFromAgents = isHiddenFromAgents ?? (role == .spam || role == .trash)
        self.uidValidity = uidValidity
        self.highestModseq = highestModseq
        self.syncCursor = syncCursor
        self.unreadCount = unreadCount
        self.totalCount = totalCount
        self.sortOrder = sortOrder
        self.updatedAt = updatedAt
    }
}

public struct MessageFolderMembership: Codable, Equatable, Sendable {
    public var messageID: String
    public var folderID: String
    public var providerUID: Int64?
    public var uidValidity: Int64?
    public var flagsBitmask: Int
    public var changeVersion: Int
    public var addedAt: Date

    public init(
        messageID: String,
        folderID: String,
        providerUID: Int64? = nil,
        uidValidity: Int64? = nil,
        flagsBitmask: Int = 0,
        changeVersion: Int = 1,
        addedAt: Date = .now
    ) {
        self.messageID = messageID
        self.folderID = folderID
        self.providerUID = providerUID
        self.uidValidity = uidValidity
        self.flagsBitmask = flagsBitmask
        self.changeVersion = changeVersion
        self.addedAt = addedAt
    }
}

// MARK: - Categories, Inbox Tabs, Tags & Sender Policies

public struct InboxTabRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String?
    public var name: String
    public var slug: String
    public var queryPredicate: String?
    public var sortOrder: Int
    public var isSystem: Bool
    public var enabled: Bool
    public var cloudID: String?
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        accountID: String? = nil,
        name: String,
        slug: String,
        queryPredicate: String? = nil,
        sortOrder: Int = 0,
        isSystem: Bool = false,
        enabled: Bool = true,
        cloudID: String? = nil,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.accountID = accountID
        self.name = name
        self.slug = slug.lowercased()
        self.queryPredicate = queryPredicate
        self.sortOrder = sortOrder
        self.isSystem = isSystem
        self.enabled = enabled
        self.cloudID = cloudID
        self.updatedAt = updatedAt
    }

    /// Copy with a new enabled flag (settings toggle, INB-03).
    public func withEnabled(_ enabled: Bool) -> Self {
        var copy = self
        copy.enabled = enabled
        copy.updatedAt = .now
        return copy
    }
}

public struct TagRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String?
    public var name: String
    public var normalizedName: String
    public var providerLabelID: String?
    public var colorRGB: Int
    public var iconName: String?
    public var isSystem: Bool
    public var sortOrder: Int
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        accountID: String? = nil,
        name: String,
        providerLabelID: String? = nil,
        colorRGB: Int = 0x4285F4,
        iconName: String? = nil,
        isSystem: Bool = false,
        sortOrder: Int = 0,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.accountID = accountID
        self.name = name
        self.normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.providerLabelID = providerLabelID
        self.colorRGB = colorRGB
        self.iconName = iconName
        self.isSystem = isSystem
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum ScreenerState: String, Codable, Sendable {
    case pending, allowed, blocked
}

public struct SenderCategoryPolicy: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String?
    public var addressOrDomain: String
    public var scope: String // 'address' | 'domain'
    public var category: String
    public var screenerState: ScreenerState
    public var isTrusted: Bool
    public var isBlocked: Bool
    public var displayModeOverride: String?
    public var alwaysLoadImages: Bool
    public var userOverride: Bool
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        accountID: String? = nil,
        addressOrDomain: String,
        scope: String = "address",
        category: String = "primary",
        screenerState: ScreenerState = .pending,
        isTrusted: Bool = false,
        isBlocked: Bool = false,
        displayModeOverride: String? = nil,
        alwaysLoadImages: Bool = false,
        userOverride: Bool = false,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.accountID = accountID
        self.addressOrDomain = addressOrDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.scope = scope
        self.category = category.lowercased()
        self.screenerState = screenerState
        self.isTrusted = isTrusted
        self.isBlocked = isBlocked
        self.displayModeOverride = displayModeOverride
        self.alwaysLoadImages = alwaysLoadImages
        self.userOverride = userOverride
        self.updatedAt = updatedAt
    }
}

// MARK: - Threads, Messages, Attachments & Inline Pictures

public struct ThreadRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String
    public var providerThreadID: String?
    public var normalizedSubject: String
    public var participantSummary: [EmailParticipant]
    public var snippet: String
    public var latestMessageAt: Date
    public var messageCount: Int
    public var unreadCount: Int
    public var isFlagged: Bool
    public var isPinned: Bool
    public var isMuted: Bool
    public var hasAttachments: Bool
    public var category: String
    public var categoryOverride: Bool
    public var needsReply: Bool
    public var waitingOnThem: Bool
    public var displayModeOverride: String?
    public var isLocal: Bool
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        accountID: String,
        providerThreadID: String? = nil,
        normalizedSubject: String,
        participantSummary: [EmailParticipant] = [],
        snippet: String = "",
        latestMessageAt: Date = .now,
        messageCount: Int = 1,
        unreadCount: Int = 0,
        isFlagged: Bool = false,
        isPinned: Bool = false,
        isMuted: Bool = false,
        hasAttachments: Bool = false,
        category: String = "primary",
        categoryOverride: Bool = false,
        needsReply: Bool = false,
        waitingOnThem: Bool = false,
        displayModeOverride: String? = nil,
        isLocal: Bool = false,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.accountID = accountID
        self.providerThreadID = providerThreadID
        self.normalizedSubject = normalizedSubject
        self.participantSummary = participantSummary
        self.snippet = snippet
        self.latestMessageAt = latestMessageAt
        self.messageCount = messageCount
        self.unreadCount = unreadCount
        self.isFlagged = isFlagged
        self.isPinned = isPinned
        self.isMuted = isMuted
        self.hasAttachments = hasAttachments
        self.category = category.lowercased()
        self.categoryOverride = categoryOverride
        self.needsReply = needsReply
        self.waitingOnThem = waitingOnThem
        self.displayModeOverride = displayModeOverride
        self.isLocal = isLocal
        self.updatedAt = updatedAt
    }
}

public struct MessageRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String
    public var threadID: String
    public var providerMessageID: String?
    public var internetMessageID: String?
    public var inReplyTo: String?
    public var references: [String]
    public var fromName: String?
    public var fromAddress: String
    public var replyTo: [EmailParticipant]
    public var to: [EmailParticipant]
    public var cc: [EmailParticipant]
    public var bcc: [EmailParticipant]
    public var subject: String
    public var snippet: String
    public var textBody: String?
    public var htmlBodySanitized: String?
    public var rawHeaders: [HeaderField]
    public var rawSourceBlobRef: String?
    public var authResults: MessageAuthStatus?
    public var listUnsubscribe: String?
    public var isFromMe: Bool
    public var isUnread: Bool
    public var isFlagged: Bool
    public var isDraft: Bool
    public var isSubscription: Bool
    public var isLocal: Bool
    public var isBodyDownloaded: Bool
    public var hasAttachments: Bool
    public var byteSize: Int
    public var sentAt: Date?
    public var receivedAt: Date
    public var updatedAt: Date

    /// Returns a copy re-parented onto another thread (thread assignment).
    public func withThreadID(_ newThreadID: String) -> MessageRecord {
        var copy = self
        copy.threadID = newThreadID
        return copy
    }

    public init(
        id: String = UUID().uuidString,
        accountID: String,
        threadID: String,
        providerMessageID: String? = nil,
        internetMessageID: String? = nil,
        inReplyTo: String? = nil,
        references: [String] = [],
        fromName: String? = nil,
        fromAddress: String,
        replyTo: [EmailParticipant] = [],
        to: [EmailParticipant] = [],
        cc: [EmailParticipant] = [],
        bcc: [EmailParticipant] = [],
        subject: String,
        snippet: String = "",
        textBody: String? = nil,
        htmlBodySanitized: String? = nil,
        rawHeaders: [HeaderField] = [],
        rawSourceBlobRef: String? = nil,
        authResults: MessageAuthStatus? = nil,
        listUnsubscribe: String? = nil,
        isFromMe: Bool = false,
        isUnread: Bool = true,
        isFlagged: Bool = false,
        isDraft: Bool = false,
        isSubscription: Bool = false,
        isLocal: Bool = false,
        isBodyDownloaded: Bool = true,
        hasAttachments: Bool = false,
        byteSize: Int = 0,
        sentAt: Date? = nil,
        receivedAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.accountID = accountID
        self.threadID = threadID
        self.providerMessageID = providerMessageID
        self.internetMessageID = internetMessageID
        self.inReplyTo = inReplyTo
        self.references = references
        self.fromName = fromName
        self.fromAddress = fromAddress
        self.replyTo = replyTo
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.snippet = snippet
        self.textBody = textBody
        self.htmlBodySanitized = htmlBodySanitized
        self.rawHeaders = rawHeaders
        self.rawSourceBlobRef = rawSourceBlobRef
        self.authResults = authResults
        self.listUnsubscribe = listUnsubscribe
        self.isFromMe = isFromMe
        self.isUnread = isUnread
        self.isFlagged = isFlagged
        self.isDraft = isDraft
        self.isSubscription = isSubscription
        self.isLocal = isLocal
        self.isBodyDownloaded = isBodyDownloaded
        self.hasAttachments = hasAttachments
        self.byteSize = byteSize
        self.sentAt = sentAt
        self.receivedAt = receivedAt
        self.updatedAt = updatedAt
    }

    public var senderParticipant: EmailParticipant {
        EmailParticipant(name: fromName, address: fromAddress)
    }
}

public struct AttachmentRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var messageID: String?
    public var draftID: String?
    public var filename: String
    public var mimeType: String
    public var byteSize: Int
    public var contentID: String?
    public var isInline: Bool
    public var sha256: String?
    public var localBlobRef: String?
    public var downloadStatus: String

    public init(
        id: String = UUID().uuidString,
        messageID: String? = nil,
        draftID: String? = nil,
        filename: String,
        mimeType: String,
        byteSize: Int = 0,
        contentID: String? = nil,
        isInline: Bool = false,
        sha256: String? = nil,
        localBlobRef: String? = nil,
        downloadStatus: String = "pending"
    ) {
        self.id = id
        self.messageID = messageID
        self.draftID = draftID
        self.filename = AttachmentBlobStore.sanitizeFilename(filename)
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.contentID = contentID
        self.isInline = isInline
        self.sha256 = sha256
        self.localBlobRef = localBlobRef
        self.downloadStatus = downloadStatus
    }
}

public struct InlinePictureRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String
    public var messageID: String
    public var contentID: String
    public var mimeType: String
    public var byteSize: Int
    public var sha256: String
    public var blobData: Data?
    public var localBlobRef: String?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        accountID: String,
        messageID: String,
        contentID: String,
        mimeType: String,
        byteSize: Int? = nil,
        sha256: String? = nil,
        blobData: Data? = nil,
        localBlobRef: String? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.accountID = accountID
        self.messageID = messageID
        self.contentID = contentID
        self.mimeType = mimeType
        self.byteSize = byteSize ?? blobData?.count ?? 0
        self.sha256 = sha256 ?? blobData.map(AttachmentBlobStore.sha256Hex) ?? ""
        self.blobData = blobData
        self.localBlobRef = localBlobRef
        self.createdAt = createdAt
    }
}

// MARK: - Drafts, Outbox, Signatures & Templates

public struct DraftRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String
    public var identityID: String?
    public var threadID: String?
    public var kind: String?
    public var to: [EmailParticipant]
    public var cc: [EmailParticipant]
    public var bcc: [EmailParticipant]
    public var subject: String
    public var richBodyRTF: Data?
    public var htmlBody: String
    public var plainBody: String
    public var origin: String
    public var revision: Int
    public var queuedFor: Date?
    public var cleanupPending: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        accountID: String,
        identityID: String? = nil,
        threadID: String? = nil,
        kind: String? = nil,
        to: [EmailParticipant] = [],
        cc: [EmailParticipant] = [],
        bcc: [EmailParticipant] = [],
        subject: String = "",
        richBodyRTF: Data? = nil,
        htmlBody: String = "",
        plainBody: String = "",
        origin: String = "user",
        revision: Int = 1,
        queuedFor: Date? = nil,
        cleanupPending: Bool = false,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.accountID = accountID
        self.identityID = identityID
        self.threadID = threadID
        self.kind = kind
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.richBodyRTF = richBodyRTF
        self.htmlBody = htmlBody
        self.plainBody = plainBody
        self.origin = origin
        self.revision = revision
        self.queuedFor = queuedFor
        self.cleanupPending = cleanupPending
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct ServerDraftIDRecord: Codable, Equatable, Sendable {
    public var draftID: String
    public var accountID: String
    public var folderID: String?
    public var serverDraftID: String
    public var providerUID: Int64?
    public var lastSyncedRevision: Int
    public var updatedAt: Date

    public init(
        draftID: String,
        accountID: String,
        folderID: String? = nil,
        serverDraftID: String,
        providerUID: Int64? = nil,
        lastSyncedRevision: Int = 1,
        updatedAt: Date = .now
    ) {
        self.draftID = draftID
        self.accountID = accountID
        self.folderID = folderID
        self.serverDraftID = serverDraftID
        self.providerUID = providerUID
        self.lastSyncedRevision = lastSyncedRevision
        self.updatedAt = updatedAt
    }
}

public enum OutboxStatus: String, Codable, Sendable {
    case undoWindow = "undo_window"
    case scheduled
    case queued
    case sending
    case sent
    case failed
    case unknown
}

public struct OutboxJobRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var draftID: String
    public var accountID: String
    public var idempotencyKey: String
    public var payloadSnapshotJSON: String
    public var payloadHash: String
    public var status: OutboxStatus
    public var undoUntil: Date?
    public var scheduledAt: Date?
    public var timezoneID: String?
    public var archiveAfterSend: Bool
    public var followUpDueAt: Date?
    public var attemptCount: Int
    public var lastError: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        draftID: String,
        accountID: String,
        idempotencyKey: String = UUID().uuidString,
        payloadSnapshotJSON: String,
        payloadHash: String,
        status: OutboxStatus,
        undoUntil: Date? = nil,
        scheduledAt: Date? = nil,
        timezoneID: String? = TimeZone.current.identifier,
        archiveAfterSend: Bool = false,
        followUpDueAt: Date? = nil,
        attemptCount: Int = 0,
        lastError: String? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.draftID = draftID
        self.accountID = accountID
        self.idempotencyKey = idempotencyKey
        self.payloadSnapshotJSON = payloadSnapshotJSON
        self.payloadHash = payloadHash
        self.status = status
        self.undoUntil = undoUntil
        self.scheduledAt = scheduledAt
        self.timezoneID = timezoneID
        self.archiveAfterSend = archiveAfterSend
        self.followUpDueAt = followUpDueAt
        self.attemptCount = attemptCount
        self.lastError = lastError
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct SentDraftRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var draftID: String
    public var accountID: String
    public var outboxJobID: String?
    public var internetMessageID: String?
    public var serverMessageID: String?
    public var sentAt: Date
    public var cleanupStatus: String

    public init(
        id: String = UUID().uuidString,
        draftID: String,
        accountID: String,
        outboxJobID: String? = nil,
        internetMessageID: String? = nil,
        serverMessageID: String? = nil,
        sentAt: Date = .now,
        cleanupStatus: String = "pending"
    ) {
        self.id = id
        self.draftID = draftID
        self.accountID = accountID
        self.outboxJobID = outboxJobID
        self.internetMessageID = internetMessageID
        self.serverMessageID = serverMessageID
        self.sentAt = sentAt
        self.cleanupStatus = cleanupStatus
    }
}

public struct SignatureRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String?
    public var name: String
    public var htmlBody: String
    public var plainBody: String
    public var cloudID: String?
    public var updatedAt: Date

    public init(id: String = UUID().uuidString, accountID: String? = nil, name: String, htmlBody: String, plainBody: String, cloudID: String? = nil, updatedAt: Date = .now) {
        self.id = id
        self.accountID = accountID
        self.name = name
        self.htmlBody = htmlBody
        self.plainBody = plainBody
        self.cloudID = cloudID
        self.updatedAt = updatedAt
    }
}

public struct TemplateRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String?
    public var name: String
    public var subjectTemplate: String
    public var bodyTemplate: String
    public var cloudID: String?
    public var updatedAt: Date

    public init(id: String = UUID().uuidString, accountID: String? = nil, name: String, subjectTemplate: String = "", bodyTemplate: String, cloudID: String? = nil, updatedAt: Date = .now) {
        self.id = id
        self.accountID = accountID
        self.name = name
        self.subjectTemplate = subjectTemplate
        self.bodyTemplate = bodyTemplate
        self.cloudID = cloudID
        self.updatedAt = updatedAt
    }
}

// MARK: - Rules, Snoozes, Reminders, Promises & Autopilot

public struct RuleRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountScope: [String]
    public var name: String
    public var conditionTreeJSON: String
    public var actionsJSON: String
    public var sortOrder: Int
    public var stopProcessing: Bool
    public var enabled: Bool
    public var version: Int
    public var cloudID: String?
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        accountScope: [String] = ["*"],
        name: String,
        conditionTreeJSON: String,
        actionsJSON: String,
        sortOrder: Int = 0,
        stopProcessing: Bool = false,
        enabled: Bool = true,
        version: Int = 1,
        cloudID: String? = nil,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.accountScope = accountScope
        self.name = name
        self.conditionTreeJSON = conditionTreeJSON
        self.actionsJSON = actionsJSON
        self.sortOrder = sortOrder
        self.stopProcessing = stopProcessing
        self.enabled = enabled
        self.version = version
        self.cloudID = cloudID
        self.updatedAt = updatedAt
    }
}

public struct RuleVerdictRecord: Codable, Equatable, Sendable {
    public var ruleID: String
    public var ruleVersion: Int
    public var messageID: String
    public var matched: Bool
    public var verdictJSON: String
    public var outcome: String
    public var errorText: String?
    public var isManualOverride: Bool
    public var executedAt: Date

    public init(
        ruleID: String,
        ruleVersion: Int,
        messageID: String,
        matched: Bool,
        verdictJSON: String = "{}",
        outcome: String,
        errorText: String? = nil,
        isManualOverride: Bool = false,
        executedAt: Date = .now
    ) {
        self.ruleID = ruleID
        self.ruleVersion = ruleVersion
        self.messageID = messageID
        self.matched = matched
        self.verdictJSON = verdictJSON
        self.outcome = outcome
        self.errorText = errorText
        self.isManualOverride = isManualOverride
        self.executedAt = executedAt
    }
}

public struct SnoozeRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var threadID: String
    public var accountID: String
    public var wakeAt: Date
    public var timezoneID: String
    public var originalFolderID: String?
    public var status: String
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        threadID: String,
        accountID: String,
        wakeAt: Date,
        timezoneID: String = TimeZone.current.identifier,
        originalFolderID: String? = nil,
        status: String = "active",
        createdAt: Date = .now
    ) {
        self.id = id
        self.threadID = threadID
        self.accountID = accountID
        self.wakeAt = wakeAt
        self.timezoneID = timezoneID
        self.originalFolderID = originalFolderID
        self.status = status
        self.createdAt = createdAt
    }
}

public struct ReminderRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var threadID: String
    public var accountID: String
    public var outboundMessageID: String?
    public var dueAt: Date
    public var qualifyingPolicy: String
    public var status: String
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        threadID: String,
        accountID: String,
        outboundMessageID: String? = nil,
        dueAt: Date,
        qualifyingPolicy: String = "any_external_reply",
        status: String = "active",
        createdAt: Date = .now
    ) {
        self.id = id
        self.threadID = threadID
        self.accountID = accountID
        self.outboundMessageID = outboundMessageID
        self.dueAt = dueAt
        self.qualifyingPolicy = qualifyingPolicy
        self.status = status
        self.createdAt = createdAt
    }
}

public struct PromiseRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var threadID: String
    public var messageID: String
    public var accountID: String
    public var owner: String
    public var description: String
    public var dueAt: Date?
    public var status: String
    public var createdAt: Date
    public var completedAt: Date?

    public init(
        id: String = UUID().uuidString,
        threadID: String,
        messageID: String,
        accountID: String,
        owner: String,
        description: String,
        dueAt: Date? = nil,
        status: String = "open",
        createdAt: Date = .now,
        completedAt: Date? = nil
    ) {
        self.id = id
        self.threadID = threadID
        self.messageID = messageID
        self.accountID = accountID
        self.owner = owner
        self.description = description
        self.dueAt = dueAt
        self.status = status
        self.createdAt = createdAt
        self.completedAt = completedAt
    }
}

public struct AutopilotItemRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var threadID: String
    public var accountID: String
    public var actionType: String
    public var draftID: String?
    public var rationale: String
    public var status: String
    public var inverseOpJSON: String?
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString,
        threadID: String,
        accountID: String,
        actionType: String,
        draftID: String? = nil,
        rationale: String,
        status: String = "pending_review",
        inverseOpJSON: String? = nil,
        createdAt: Date = .now
    ) {
        self.id = id
        self.threadID = threadID
        self.accountID = accountID
        self.actionType = actionType
        self.draftID = draftID
        self.rationale = rationale
        self.status = status
        self.inverseOpJSON = inverseOpJSON
        self.createdAt = createdAt
    }
}

// MARK: - AI Summaries & Writing Profiles

public struct ThreadSummaryRecord: Codable, Equatable, Sendable {
    public var threadID: String
    public var messageCountAtGen: Int
    public var summaryMarkdown: String
    public var actionItems: [String]
    public var modelID: String
    public var updatedAt: Date

    public init(threadID: String, messageCountAtGen: Int, summaryMarkdown: String, actionItems: [String] = [], modelID: String, updatedAt: Date = .now) {
        self.threadID = threadID
        self.messageCountAtGen = messageCountAtGen
        self.summaryMarkdown = summaryMarkdown
        self.actionItems = actionItems
        self.modelID = modelID
        self.updatedAt = updatedAt
    }
}

public struct WritingProfileRecord: Codable, Equatable, Sendable {
    public var accountID: String
    public var toneSummary: String
    public var greetingPatterns: [String]
    public var signoffPatterns: [String]
    public var sampleCount: Int
    public var updatedAt: Date

    public init(accountID: String, toneSummary: String, greetingPatterns: [String] = [], signoffPatterns: [String] = [], sampleCount: Int = 0, updatedAt: Date = .now) {
        self.accountID = accountID
        self.toneSummary = toneSummary
        self.greetingPatterns = greetingPatterns
        self.signoffPatterns = signoffPatterns
        self.sampleCount = sampleCount
        self.updatedAt = updatedAt
    }
}

public struct WritingLearnedRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String
    public var recipientAddress: String?
    public var subjectSample: String?
    public var styleNotesJSON: String
    public var greeting: String?
    public var signoff: String?
    public var learnedAt: Date

    public init(id: String = UUID().uuidString, accountID: String, recipientAddress: String? = nil, subjectSample: String? = nil, styleNotesJSON: String = "{}", greeting: String? = nil, signoff: String? = nil, learnedAt: Date = .now) {
        self.id = id
        self.accountID = accountID
        self.recipientAddress = recipientAddress
        self.subjectSample = subjectSample
        self.styleNotesJSON = styleNotesJSON
        self.greeting = greeting
        self.signoff = signoff
        self.learnedAt = learnedAt
    }
}

// MARK: - Tracking, Receipts & Reactions

public struct SentTrackingRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String
    public var outboundMessageID: String
    public var opaqueToken: String
    public var openCount: Int
    public var firstOpenedAt: Date?
    public var lastOpenedAt: Date?
    public var proxyFilteredCount: Int
    public var expiresAt: Date

    public init(id: String = UUID().uuidString, accountID: String, outboundMessageID: String, opaqueToken: String = UUID().uuidString, openCount: Int = 0, firstOpenedAt: Date? = nil, lastOpenedAt: Date? = nil, proxyFilteredCount: Int = 0, expiresAt: Date) {
        self.id = id
        self.accountID = accountID
        self.outboundMessageID = outboundMessageID
        self.opaqueToken = opaqueToken
        self.openCount = openCount
        self.firstOpenedAt = firstOpenedAt
        self.lastOpenedAt = lastOpenedAt
        self.proxyFilteredCount = proxyFilteredCount
        self.expiresAt = expiresAt
    }
}

public struct MessageOpenRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var trackingID: String
    public var accountID: String
    public var messageID: String
    public var openedAt: Date
    public var userAgent: String?
    public var isProxy: Bool
    public var ipHash: String?

    public init(id: String = UUID().uuidString, trackingID: String, accountID: String, messageID: String, openedAt: Date = .now, userAgent: String? = nil, isProxy: Bool = false, ipHash: String? = nil) {
        self.id = id
        self.trackingID = trackingID
        self.accountID = accountID
        self.messageID = messageID
        self.openedAt = openedAt
        self.userAgent = userAgent
        self.isProxy = isProxy
        self.ipHash = ipHash
    }
}

public struct MessageReceiptRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String
    public var messageID: String
    public var recipientAddress: String
    public var receiptType: String
    public var status: String
    public var receivedAt: Date

    public init(id: String = UUID().uuidString, accountID: String, messageID: String, recipientAddress: String, receiptType: String = "mdn", status: String, receivedAt: Date = .now) {
        self.id = id
        self.accountID = accountID
        self.messageID = messageID
        self.recipientAddress = recipientAddress
        self.receiptType = receiptType
        self.status = status
        self.receivedAt = receivedAt
    }
}

public struct ReadNoticeRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String
    public var messageID: String
    public var recipientAddress: String
    public var notifiedAt: Date
    public var acknowledged: Bool

    public init(id: String = UUID().uuidString, accountID: String, messageID: String, recipientAddress: String, notifiedAt: Date = .now, acknowledged: Bool = false) {
        self.id = id
        self.accountID = accountID
        self.messageID = messageID
        self.recipientAddress = recipientAddress
        self.notifiedAt = notifiedAt
        self.acknowledged = acknowledged
    }
}

public struct MessageReactionRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var accountID: String
    public var messageID: String
    public var senderAddress: String
    public var emoji: String
    public var createdAt: Date

    public init(id: String = UUID().uuidString, accountID: String, messageID: String, senderAddress: String, emoji: String, createdAt: Date = .now) {
        self.id = id
        self.accountID = accountID
        self.messageID = messageID
        self.senderAddress = senderAddress
        self.emoji = emoji
        self.createdAt = createdAt
    }
}

// MARK: - MCP / Agent Governance

public struct AgentGrantRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var clientName: String
    public var permittedAccountIDs: [String]
    public var scopes: [String]
    public var enabled: Bool
    public var createdAt: Date
    public var revokedAt: Date?

    public init(id: String = UUID().uuidString, clientName: String, permittedAccountIDs: [String] = [], scopes: [String] = [], enabled: Bool = true, createdAt: Date = .now, revokedAt: Date? = nil) {
        self.id = id
        self.clientName = clientName
        self.permittedAccountIDs = permittedAccountIDs
        self.scopes = scopes
        self.enabled = enabled
        self.createdAt = createdAt
        self.revokedAt = revokedAt
    }
}

public struct AgentRequestRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var grantID: String
    public var actionType: String
    public var accountID: String
    public var targetRef: String
    public var payloadJSON: String
    public var payloadHash: String
    public var status: String
    public var expiresAt: Date
    public var createdAt: Date
    public var resolvedAt: Date?

    public init(id: String = UUID().uuidString, grantID: String, actionType: String, accountID: String, targetRef: String, payloadJSON: String, payloadHash: String, status: String = "pending", expiresAt: Date, createdAt: Date = .now, resolvedAt: Date? = nil) {
        self.id = id
        self.grantID = grantID
        self.actionType = actionType
        self.accountID = accountID
        self.targetRef = targetRef
        self.payloadJSON = payloadJSON
        self.payloadHash = payloadHash
        self.status = status
        self.expiresAt = expiresAt
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
    }
}

public struct AgentTrustReplyRecord: Codable, Equatable, Sendable {
    public var sessionID: String
    public var accountID: String
    public var threadID: String
    public var recipientAddress: String
    public var grantedAt: Date
    public var expiresAt: Date

    public init(sessionID: String, accountID: String, threadID: String, recipientAddress: String, grantedAt: Date = .now, expiresAt: Date) {
        self.sessionID = sessionID
        self.accountID = accountID
        self.threadID = threadID
        self.recipientAddress = recipientAddress.lowercased()
        self.grantedAt = grantedAt
        self.expiresAt = expiresAt
    }
}

public struct AgentActivityRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var actor: String
    public var action: String
    public var accountID: String?
    public var targetRefs: [String]
    public var outcome: String
    public var redactedMetadataJSON: String
    public var inverseOpJSON: String?
    public var reversibleUntil: Date?
    public var createdAt: Date

    public init(id: String = UUID().uuidString, actor: String, action: String, accountID: String? = nil, targetRefs: [String] = [], outcome: String, redactedMetadataJSON: String = "{}", inverseOpJSON: String? = nil, reversibleUntil: Date? = nil, createdAt: Date = .now) {
        self.id = id
        self.actor = actor
        self.action = action
        self.accountID = accountID
        self.targetRefs = targetRefs
        self.outcome = outcome
        self.redactedMetadataJSON = redactedMetadataJSON
        self.inverseOpJSON = inverseOpJSON
        self.reversibleUntil = reversibleUntil
        self.createdAt = createdAt
    }
}

// MARK: - Sync, Search & Storage Diagnostics

public struct JMAPIDRecord: Codable, Equatable, Sendable {
    public var accountID: String
    public var entityType: String
    public var localID: String
    public var jmapID: String
    public var state: String?
    public var updatedAt: Date

    public init(accountID: String, entityType: String, localID: String, jmapID: String, state: String? = nil, updatedAt: Date = .now) {
        self.accountID = accountID
        self.entityType = entityType
        self.localID = localID
        self.jmapID = jmapID
        self.state = state
        self.updatedAt = updatedAt
    }
}

public struct SyncStateRecord: Codable, Equatable, Sendable {
    public var accountID: String
    public var scope: String
    public var cursor: String?
    public var lastSuccessfulSyncAt: Date?
    public var bytesCached: Int64
    public var paused: Bool
    public var cloudCursor: String?
    public var updatedAt: Date

    public init(accountID: String, scope: String, cursor: String? = nil, lastSuccessfulSyncAt: Date? = nil, bytesCached: Int64 = 0, paused: Bool = false, cloudCursor: String? = nil, updatedAt: Date = .now) {
        self.accountID = accountID
        self.scope = scope
        self.cursor = cursor
        self.lastSuccessfulSyncAt = lastSuccessfulSyncAt
        self.bytesCached = bytesCached
        self.paused = paused
        self.cloudCursor = cloudCursor
        self.updatedAt = updatedAt
    }
}

public struct AccountStorageStats: Equatable, Sendable {
    public let accountID: String
    public let folderCount: Int
    public let threadCount: Int
    public let messageCount: Int
    public let attachmentCount: Int
    public let inlinePictureCount: Int
    public let messageBytes: Int64
    public let blobBytes: Int64
}

public struct MailSearchQuery: Equatable, Sendable {
    public var text: String
    public var accountIDs: [String]?
    public var folderID: String?
    public var folderRole: FolderRole?
    public var category: String?
    public var tagIDs: [String]?
    public var from: String?
    public var to: String?
    public var subject: String?
    public var isUnread: Bool?
    public var isFlagged: Bool?
    public var hasAttachment: Bool?
    public var after: Date?
    public var before: Date?
    public var excludeSpamAndTrash: Bool
    public var limit: Int

    public init(
        text: String = "",
        accountIDs: [String]? = nil,
        folderID: String? = nil,
        folderRole: FolderRole? = nil,
        category: String? = nil,
        tagIDs: [String]? = nil,
        from: String? = nil,
        to: String? = nil,
        subject: String? = nil,
        isUnread: Bool? = nil,
        isFlagged: Bool? = nil,
        hasAttachment: Bool? = nil,
        after: Date? = nil,
        before: Date? = nil,
        excludeSpamAndTrash: Bool = true,
        limit: Int = 50
    ) {
        self.text = text
        self.accountIDs = accountIDs
        self.folderID = folderID
        self.folderRole = folderRole
        self.category = category
        self.tagIDs = tagIDs
        self.from = from
        self.to = to
        self.subject = subject
        self.isUnread = isUnread
        self.isFlagged = isFlagged
        self.hasAttachment = hasAttachment
        self.after = after
        self.before = before
        self.excludeSpamAndTrash = excludeSpamAndTrash
        self.limit = limit
    }

    /// Parses structured search tokens (`from:`, `to:`, `subject:`, `has:attachment`, `is:unread`, `is:flagged`, `in:`, `label:`, `category:`, `after:`, `before:`).
    public static func parse(_ raw: String, accountIDs: [String]? = nil, excludeSpamAndTrash: Bool = true, limit: Int = 50) -> MailSearchQuery {
        var result = MailSearchQuery(accountIDs: accountIDs, excludeSpamAndTrash: excludeSpamAndTrash, limit: limit)
        var freeTerms: [String] = []
        let iso = ISO8601DateFormatter()
        let dayFormatter = DateFormatter()
        dayFormatter.dateFormat = "yyyy-MM-dd"
        dayFormatter.timeZone = TimeZone(secondsFromGMT: 0)

        for token in raw.split(whereSeparator: \.isWhitespace).map(String.init) {
            let lower = token.lowercased()
            if lower.hasPrefix("from:") {
                result.from = String(token.dropFirst(5))
            } else if lower.hasPrefix("to:") {
                result.to = String(token.dropFirst(3))
            } else if lower.hasPrefix("subject:") {
                result.subject = String(token.dropFirst(8))
            } else if lower == "has:attachment" || lower == "has:attachments" {
                result.hasAttachment = true
            } else if lower == "is:unread" {
                result.isUnread = true
            } else if lower == "is:read" {
                result.isUnread = false
            } else if lower == "is:flagged" || lower == "is:starred" {
                result.isFlagged = true
            } else if lower.hasPrefix("category:") {
                result.category = String(lower.dropFirst(9))
            } else if lower.hasPrefix("in:") {
                let roleName = String(lower.dropFirst(3))
                result.folderRole = FolderRole(rawValue: roleName)
            } else if lower.hasPrefix("after:") {
                let val = String(token.dropFirst(6))
                result.after = iso.date(from: val) ?? dayFormatter.date(from: val)
            } else if lower.hasPrefix("before:") {
                let val = String(token.dropFirst(7))
                result.before = iso.date(from: val) ?? dayFormatter.date(from: val)
            } else {
                freeTerms.append(token)
            }
        }
        result.text = freeTerms.joined(separator: " ")
        return result
    }
}

public struct SearchMatch: Identifiable, Equatable, Sendable {
    public var id: String { message.id }
    public let message: MessageRecord
    public let highlightedSnippet: String
    public let tags: [TagRecord]
    public let folderIDs: [String]
}

public struct ThreadListFilter: Equatable, Sendable {
    public var accountIDs: [String]?
    public var folderID: String?
    public var folderRole: FolderRole?
    public var category: String?
    public var tagID: String?
    public var onlyUnread: Bool
    public var onlyFlagged: Bool
    public var onlyNeedsReply: Bool
    public var onlyWaitingOnThem: Bool
    public var includeMuted: Bool
    public var excludeSpamAndTrash: Bool
    public var limit: Int
    public var offset: Int

    public init(
        accountIDs: [String]? = nil,
        folderID: String? = nil,
        folderRole: FolderRole? = nil,
        category: String? = nil,
        tagID: String? = nil,
        onlyUnread: Bool = false,
        onlyFlagged: Bool = false,
        onlyNeedsReply: Bool = false,
        onlyWaitingOnThem: Bool = false,
        includeMuted: Bool = false,
        excludeSpamAndTrash: Bool = true,
        limit: Int = 200,
        offset: Int = 0
    ) {
        self.accountIDs = accountIDs
        self.folderID = folderID
        self.folderRole = folderRole
        self.category = category
        self.tagID = tagID
        self.onlyUnread = onlyUnread
        self.onlyFlagged = onlyFlagged
        self.onlyNeedsReply = onlyNeedsReply
        self.onlyWaitingOnThem = onlyWaitingOnThem
        self.includeMuted = includeMuted
        self.excludeSpamAndTrash = excludeSpamAndTrash
        self.limit = limit
        self.offset = offset
    }
}

public struct ThreadListSnapshot: Sendable {
    public let thread: ThreadRecord
    public let latestMessage: MessageRecord
    public let attachments: [AttachmentRecord]
    public let tags: [TagRecord]

    public init(
        thread: ThreadRecord,
        latestMessage: MessageRecord,
        attachments: [AttachmentRecord],
        tags: [TagRecord]
    ) {
        self.thread = thread
        self.latestMessage = latestMessage
        self.attachments = attachments
        self.tags = tags
    }
}

public struct PersistedMessageBatchItem: @unchecked Sendable {
    public let message: MessageRecord
    public let threadCategory: String
    public let folderMemberships: [(folderID: String, providerUID: Int64?, uidValidity: Int64?, flagsBitmask: Int)]
    public let attachments: [(record: AttachmentRecord, data: Data?)]
    public let inlinePictures: [InlinePictureRecord]
    public let senderAvatarURL: String?
    public let senderAvatarMimeType: String?
    public let senderAvatarData: Data?
    public let senderAvatarSourceKind: String?
    public let isVerifiedBIMI: Bool
    public let unsubscribeURL: String?
    public let unsubscribeMailto: String?
    public let supportsOneClickUnsubscribe: Bool
    public let listID: String?

    public init(
        message: MessageRecord,
        threadCategory: String,
        folderMemberships: [(folderID: String, providerUID: Int64?, uidValidity: Int64?, flagsBitmask: Int)],
        attachments: [(record: AttachmentRecord, data: Data?)],
        inlinePictures: [InlinePictureRecord],
        senderAvatarURL: String?,
        senderAvatarMimeType: String?,
        senderAvatarData: Data?,
        senderAvatarSourceKind: String?,
        isVerifiedBIMI: Bool,
        unsubscribeURL: String? = nil,
        unsubscribeMailto: String? = nil,
        supportsOneClickUnsubscribe: Bool = false,
        listID: String? = nil
    ) {
        self.message = message
        self.threadCategory = threadCategory
        self.folderMemberships = folderMemberships
        self.attachments = attachments
        self.inlinePictures = inlinePictures
        self.senderAvatarURL = senderAvatarURL
        self.senderAvatarMimeType = senderAvatarMimeType
        self.senderAvatarData = senderAvatarData
        self.senderAvatarSourceKind = senderAvatarSourceKind
        self.isVerifiedBIMI = isVerifiedBIMI
        self.unsubscribeURL = unsubscribeURL
        self.unsubscribeMailto = unsubscribeMailto
        self.supportsOneClickUnsubscribe = supportsOneClickUnsubscribe
        self.listID = listID
    }

    /// Returns a copy carrying a re-threaded message (thread assignment may
    /// change the thread ID after the item was first built).
    public func withMessage(_ newMessage: MessageRecord) -> PersistedMessageBatchItem {
        PersistedMessageBatchItem(
            message: newMessage,
            threadCategory: threadCategory,
            folderMemberships: folderMemberships,
            attachments: attachments,
            inlinePictures: inlinePictures,
            senderAvatarURL: senderAvatarURL,
            senderAvatarMimeType: senderAvatarMimeType,
            senderAvatarData: senderAvatarData,
            senderAvatarSourceKind: senderAvatarSourceKind,
            isVerifiedBIMI: isVerifiedBIMI,
            unsubscribeURL: unsubscribeURL,
            unsubscribeMailto: unsubscribeMailto,
            supportsOneClickUnsubscribe: supportsOneClickUnsubscribe,
            listID: listID
        )
    }
}
