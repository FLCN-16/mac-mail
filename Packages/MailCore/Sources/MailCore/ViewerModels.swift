import Foundation
import Observation
#if canImport(os)
import os
#endif

/// User-selectable layout modes for reading conversations and messages.
public enum EmailViewMode: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Automatically choose Thread view for conversational mail and Email view for rich HTML/broadcasts.
    case auto
    /// Conversational chat-style timeline for interpersonal threads.
    case thread
    /// Traditional full-width email document view with full headers and rich HTML.
    case email

    public var id: Self { self }

    public var title: String {
        switch self {
        case .auto: "Auto"
        case .thread: "Message Thread"
        case .email: "Email View"
        }
    }

    public var shortTitle: String {
        switch self {
        case .auto: "Auto"
        case .thread: "Thread"
        case .email: "Email"
        }
    }

    public var symbolName: String {
        switch self {
        case .auto: "sparkles.rectangle.stack"
        case .thread: "bubble.left.and.bubble.right"
        case .email: "doc.richtext"
        }
    }
}

/// Concrete resolved rendering mode (never `.auto`).
public enum ResolvedEmailViewMode: String, Sendable, Equatable {
    case thread
    case email
}

/// Indicates which rule determined the resolved viewer mode for a conversation.
public enum ViewerModeSource: Equatable, Sendable {
    case threadOverride
    case senderOverride(String)
    case globalDefault(EmailViewMode)

    public var label: String {
        switch self {
        case .threadOverride: "Thread override"
        case .senderOverride: "Sender override"
        case .globalDefault(.auto): "Auto"
        case .globalDefault(.thread): "Default"
        case .globalDefault(.email): "Default"
        }
    }
}

public enum RemoteImagePolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case blockByDefault
    case alwaysLoad

    public var id: Self { self }

    public var title: String {
        switch self {
        case .blockByDefault: "Block remote images by default"
        case .alwaysLoad: "Always load remote images"
        }
    }
}

public struct EmailViewerConfiguration: Codable, Equatable, Sendable {
    public var defaultMode: EmailViewMode
    public var collapseQuotedHistory: Bool
    public var remoteImagePolicy: RemoteImagePolicy
    public var preferPlainText: Bool
    public var showRawHeaders: Bool
    public var loadHeaderAvatars: Bool

    public init(
        defaultMode: EmailViewMode = .auto,
        collapseQuotedHistory: Bool = true,
        remoteImagePolicy: RemoteImagePolicy = .blockByDefault,
        preferPlainText: Bool = false,
        showRawHeaders: Bool = false,
        loadHeaderAvatars: Bool = true
    ) {
        self.defaultMode = defaultMode
        self.collapseQuotedHistory = collapseQuotedHistory
        self.remoteImagePolicy = remoteImagePolicy
        self.preferPlainText = preferPlainText
        self.showRawHeaders = showRawHeaders
        self.loadHeaderAvatars = loadHeaderAvatars
    }
}

public struct EmailParticipant: Codable, Equatable, Hashable, Sendable {
    public let name: String?
    public let address: String

    public init(name: String? = nil, address: String) {
        self.name = name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        self.address = address.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var displayName: String {
        name ?? address
    }

    public var formatted: String {
        if let name, !name.isEmpty, name.caseInsensitiveCompare(address) != .orderedSame {
            return "\(name) <\(address)>"
        }
        return address
    }
}

public struct InlineImageResource: Codable, Equatable, Sendable {
    public let contentID: String
    public let mimeType: String
    public let data: Data

    public init(contentID: String, mimeType: String, data: Data) {
        self.contentID = contentID
        self.mimeType = mimeType
        self.data = data
    }
}

public struct EmailAttachment: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let filename: String
    public let mimeType: String
    public let byteSize: Int
    public let data: Data?

    public init(id: String = UUID().uuidString, filename: String, mimeType: String, byteSize: Int, data: Data? = nil) {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.data = data
    }
}

public struct MessageAuthStatus: Codable, Equatable, Sendable {
    public let spf: String?
    public let dkim: String?
    public let dmarc: String?

    public init(spf: String? = nil, dkim: String? = nil, dmarc: String? = nil) {
        self.spf = spf
        self.dkim = dkim
        self.dmarc = dmarc
    }
}

public struct HeaderField: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(name):\(value)" }
    public let name: String
    public let value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

public struct EmailMessage: Identifiable, Equatable, Sendable {
    private final class DerivedCache: @unchecked Sendable {
        struct State {
            var verificationReport: EmailVerificationReport?
            var sanitizedHTML: SanitizedHTMLResult??
            var readablePlainText: String?
        }
        let lock = MailLock(initialState: State())
    }

    public let id: String
    public let sender: EmailParticipant
    public let to: [EmailParticipant]
    public let cc: [EmailParticipant]
    public let replyTo: [EmailParticipant]
    public let subject: String
    public let sentAt: Date?
    public let formattedTime: String
    public let isFromMe: Bool
    public let isUnread: Bool
    public let textBody: String?
    public let htmlBody: String?
    public let inlineImages: [String: InlineImageResource]
    public let attachments: [EmailAttachment]
    public let rawHeaders: [HeaderField]
    public let rawSource: String?
    public let authStatus: MessageAuthStatus?
    public let listUnsubscribeURL: URL?
    private let derivedCache = DerivedCache()

    public init(
        id: String,
        sender: EmailParticipant,
        to: [EmailParticipant] = [],
        cc: [EmailParticipant] = [],
        replyTo: [EmailParticipant] = [],
        subject: String,
        sentAt: Date? = nil,
        formattedTime: String = "",
        isFromMe: Bool = false,
        isUnread: Bool = false,
        textBody: String? = nil,
        htmlBody: String? = nil,
        inlineImages: [String: InlineImageResource] = [:],
        attachments: [EmailAttachment] = [],
        rawHeaders: [HeaderField] = [],
        rawSource: String? = nil,
        authStatus: MessageAuthStatus? = nil,
        listUnsubscribeURL: URL? = nil
    ) {
        self.id = id
        self.sender = sender
        self.to = to
        self.cc = cc
        self.replyTo = replyTo
        self.subject = subject
        self.sentAt = sentAt
        self.formattedTime = formattedTime
        self.isFromMe = isFromMe
        self.isUnread = isUnread
        self.textBody = textBody
        self.htmlBody = htmlBody
        self.inlineImages = inlineImages
        self.attachments = attachments
        self.rawHeaders = rawHeaders
        self.rawSource = rawSource
        self.authStatus = authStatus
        self.listUnsubscribeURL = listUnsubscribeURL
    }

    public static func == (lhs: EmailMessage, rhs: EmailMessage) -> Bool {
        lhs.id == rhs.id
            && lhs.sender == rhs.sender
            && lhs.to == rhs.to
            && lhs.cc == rhs.cc
            && lhs.replyTo == rhs.replyTo
            && lhs.subject == rhs.subject
            && lhs.sentAt == rhs.sentAt
            && lhs.formattedTime == rhs.formattedTime
            && lhs.isFromMe == rhs.isFromMe
            && lhs.isUnread == rhs.isUnread
            && lhs.textBody == rhs.textBody
            && lhs.htmlBody == rhs.htmlBody
            && lhs.inlineImages == rhs.inlineImages
            && lhs.attachments == rhs.attachments
            && lhs.rawHeaders == rhs.rawHeaders
            && lhs.rawSource == rhs.rawSource
            && lhs.authStatus == rhs.authStatus
            && lhs.listUnsubscribeURL == rhs.listUnsubscribeURL
    }

    public var hasHTML: Bool {
        guard let htmlBody else { return false }
        return !htmlBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var readablePlainText: String {
        if let cached = derivedCache.lock.withLock({ $0.readablePlainText }) {
            return cached
        }
        let computed: String
        if let textBody, !textBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            computed = textBody
        } else if let htmlBody {
            computed = HTMLSanitizer.plainText(from: htmlBody)
        } else {
            computed = ""
        }
        derivedCache.lock.withLock { $0.readablePlainText = computed }
        return computed
    }

    public var verificationReport: EmailVerificationReport {
        if let cached = derivedCache.lock.withLock({ $0.verificationReport }) {
            return cached
        }
        let computed = EmailHeaderAnalyzer.analyze(
            headers: rawHeaders,
            fromAddress: sender.address,
            replyToAddresses: replyTo.map(\.address),
            fallbackAuthStatus: authStatus,
            fallbackUnsubscribeURL: listUnsubscribeURL
        )
        derivedCache.lock.withLock { $0.verificationReport = computed }
        return computed
    }

    public var sanitizedHTML: SanitizedHTMLResult? {
        if let cached = derivedCache.lock.withLock({ $0.sanitizedHTML }) {
            return cached
        }
        let computed: SanitizedHTMLResult?
        if let htmlBody, !htmlBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            computed = HTMLSanitizer.sanitize(htmlBody)
        } else {
            computed = nil
        }
        derivedCache.lock.withLock { $0.sanitizedHTML = .some(computed) }
        return computed
    }
}

public struct EmailThread: Identifiable, Equatable, Sendable {
    public let id: String
    public let accountName: String
    public let accountColorRGB: Int?
    public let subject: String
    public let primarySender: EmailParticipant
    public let messages: [EmailMessage]
    public let summary: String?
    public let category: String
    public let isNewsletterLike: Bool

    public init(
        id: String,
        accountName: String,
        accountColorRGB: Int? = nil,
        subject: String,
        primarySender: EmailParticipant,
        messages: [EmailMessage],
        summary: String? = nil,
        category: String = "Primary",
        isNewsletterLike: Bool = false
    ) {
        self.id = id
        self.accountName = accountName
        self.accountColorRGB = accountColorRGB
        self.subject = subject
        self.primarySender = primarySender
        self.messages = messages
        self.summary = summary
        self.category = category
        self.isNewsletterLike = isNewsletterLike
    }

    /// Heuristic for `.auto` mode: rich single HTML broadcasts/newsletters use Email view;
    /// multi-message exchanges or plain conversational mail use Message Thread view.
    public var recommendedAutoMode: ResolvedEmailViewMode {
        if isNewsletterLike || category.caseInsensitiveCompare("Promos") == .orderedSame {
            return .email
        }
        if messages.count > 1 {
            return .thread
        }
        if let only = messages.first, only.hasHTML {
            let html = only.htmlBody ?? ""
            let looksDesigned = html.localizedCaseInsensitiveContains("<table")
                || html.localizedCaseInsensitiveContains("<style")
                || html.localizedCaseInsensitiveContains("<img")
                || only.verificationReport.hasUnsubscribeOption
            return looksDesigned ? .email : .thread
        }
        return .thread
    }

    /// Combined verification status for the primary/latest incoming message in the thread.
    public var primaryVerification: EmailVerificationReport {
        (messages.last(where: { !$0.isFromMe }) ?? messages.last)?.verificationReport ?? EmailVerificationReport()
    }
}

/// Persistent preferences store for Email Viewer modes, per-thread/per-sender overrides,
/// and remote-image sender allowlists.
@MainActor @Observable
public final class EmailViewerPreferencesStore {
    public var configuration: EmailViewerConfiguration {
        didSet { persist() }
    }
    public private(set) var threadOverrides: [String: EmailViewMode] {
        didSet { persist() }
    }
    public private(set) var senderOverrides: [String: EmailViewMode] {
        didSet { persist() }
    }
    public private(set) var allowedRemoteImageSenders: Set<String> {
        didSet { persist() }
    }

    private let defaults: UserDefaults
    private let configKey = "macmail.viewer.configuration"
    private let threadOverridesKey = "macmail.viewer.threadOverrides"
    private let senderOverridesKey = "macmail.viewer.senderOverrides"
    private let allowedSendersKey = "macmail.viewer.allowedRemoteImageSenders"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: configKey),
           let decoded = try? decoder.decode(EmailViewerConfiguration.self, from: data) {
            self.configuration = decoded
        } else {
            self.configuration = EmailViewerConfiguration()
        }
        if let data = defaults.data(forKey: threadOverridesKey),
           let decoded = try? decoder.decode([String: EmailViewMode].self, from: data) {
            self.threadOverrides = decoded
        } else {
            self.threadOverrides = [:]
        }
        if let data = defaults.data(forKey: senderOverridesKey),
           let decoded = try? decoder.decode([String: EmailViewMode].self, from: data) {
            self.senderOverrides = decoded
        } else {
            self.senderOverrides = [:]
        }
        if let data = defaults.data(forKey: allowedSendersKey),
           let decoded = try? decoder.decode(Set<String>.self, from: data) {
            self.allowedRemoteImageSenders = decoded
        } else {
            self.allowedRemoteImageSenders = []
        }
    }

    public func resolvedMode(for thread: EmailThread) -> (mode: ResolvedEmailViewMode, source: ViewerModeSource) {
        if let override = threadOverrides[thread.id], override != .auto {
            return (override == .thread ? .thread : .email, .threadOverride)
        }
        let senderKey = normalizedSenderKey(thread.primarySender.address)
        if let senderOverride = senderOverrides[senderKey], senderOverride != .auto {
            return (senderOverride == .thread ? .thread : .email, .senderOverride(senderKey))
        }
        switch configuration.defaultMode {
        case .auto:
            return (thread.recommendedAutoMode, .globalDefault(.auto))
        case .thread:
            return (.thread, .globalDefault(.thread))
        case .email:
            return (.email, .globalDefault(.email))
        }
    }

    public func overrideMode(forThread id: String) -> EmailViewMode? {
        threadOverrides[id]
    }

    public func setThreadOverride(_ mode: EmailViewMode?, forThread id: String) {
        if let mode {
            threadOverrides[id] = mode
        } else {
            threadOverrides.removeValue(forKey: id)
        }
    }

    public func overrideMode(forSender address: String) -> EmailViewMode? {
        senderOverrides[normalizedSenderKey(address)]
    }

    public func setSenderOverride(_ mode: EmailViewMode?, forSender address: String) {
        let key = normalizedSenderKey(address)
        if let mode {
            senderOverrides[key] = mode
        } else {
            senderOverrides.removeValue(forKey: key)
        }
    }

    public func isRemoteImagesAllowed(forSender address: String) -> Bool {
        if configuration.remoteImagePolicy == .alwaysLoad { return true }
        return allowedRemoteImageSenders.contains(normalizedSenderKey(address))
    }

    public func allowRemoteImages(forSender address: String, allowed: Bool = true) {
        let key = normalizedSenderKey(address)
        if allowed {
            allowedRemoteImageSenders.insert(key)
        } else {
            allowedRemoteImageSenders.remove(key)
        }
    }

    private func normalizedSenderKey(_ address: String) -> String {
        address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func persist() {
        let encoder = JSONEncoder()
        if let data = try? encoder.encode(configuration) { defaults.set(data, forKey: configKey) }
        if let data = try? encoder.encode(threadOverrides) { defaults.set(data, forKey: threadOverridesKey) }
        if let data = try? encoder.encode(senderOverrides) { defaults.set(data, forKey: senderOverridesKey) }
        if let data = try? encoder.encode(allowedRemoteImageSenders) { defaults.set(data, forKey: allowedSendersKey) }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
