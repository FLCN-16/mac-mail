import Foundation

// MARK: - Dock badge reconciliation (SYS-02)

/// Pure logic for reconciling the dock unread badge with the unread query.
/// Kept UI-free so `swift test` covers the full decision matrix (Phase 4.1).
public enum DockBadgePolicy {
    /// Returns the dock badge label for an unread total, or `nil` when the
    /// badge must be cleared. Negative and zero counts both clear the badge;
    /// `NSApp.dockTile.badgeLabel` only accepts digit strings.
    public static func badgeLabel(unreadCount: Int) -> String? {
        guard unreadCount > 0 else { return nil }
        return String(unreadCount)
    }

    /// Reconciles the per-account unread totals used by the menu-bar extra
    /// and the dock badge: clamps negatives, and keeps accounts that failed
    /// to report at their last known contribution instead of zeroing out.
    public static func reconciledUnreadCount(contributions: [Int?]) -> Int {
        contributions.reduce(0) { partial, contribution in
            partial + max(0, contribution ?? 0)
        }
    }
}

// MARK: - Deep links (SYS-03)

/// Deep-link routing for `macmail://` URLs, shared by the widget
/// (`widgetURL`) and the app (`.onOpenURL`). Pure parse/render logic.
public enum MacMailDeepLink: Equatable, Sendable {
    /// Opens a conversation in the reader. `accountID` scopes routing when
    /// the same thread id exists in multiple accounts.
    case thread(id: String, accountID: String?)
    /// Opens the composer for a fresh message, optionally pre-addressed.
    case compose(accountID: String?)
    /// Opens the settings window.
    case settings

    public static let scheme = "macmail"

    /// Parses a deep link. Returns `nil` for foreign schemes and malformed
    /// values rather than defaulting to an arbitrary surface.
    public static func parse(_ url: URL) -> MacMailDeepLink? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let queryItems = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        func value(_ name: String) -> String? {
            queryItems.first(where: { $0.name == name })?.value
        }

        switch url.host?.lowercased() {
        case "thread":
            guard let id = value("id"), !id.isEmpty else { return nil }
            let accountID = value("account")
            return .thread(id: id, accountID: accountID?.isEmpty == true ? nil : accountID)
        case "compose":
            return .compose(accountID: value("account"))
        case "settings":
            return .settings
        default:
            return nil
        }
    }

    /// Renders the deep link back to a URL. Round-trips with `parse(_:)`.
    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case let .thread(id, accountID):
            components.host = "thread"
            components.queryItems = [URLQueryItem(name: "id", value: id)]
            if let accountID {
                components.queryItems?.append(URLQueryItem(name: "account", value: accountID))
            }
        case let .compose(accountID):
            components.host = "compose"
            if let accountID {
                components.queryItems = [URLQueryItem(name: "account", value: accountID)]
            }
        case .settings:
            components.host = "settings"
        }
        return components.url ?? URL(string: "\(Self.scheme)://")!
    }
}

// MARK: - Outbound request catalog (SEC-09)

/// One category of outbound network traffic MacMail can make. The privacy
/// dashboard renders this catalog verbatim — the list must stay exhaustive
/// against the codebase, so the count is pinned in tests.
public struct OutboundPath: Identifiable, Hashable, Sendable {
    public let id: String
    /// User-facing category name (localized key).
    public let title: String
    /// What leaves the device, and why (localized key).
    public let detail: String
    /// True when content from the mailbox leaves the device.
    public let carriesMailboxContent: Bool

    public init(id: String, title: String, detail: String, carriesMailboxContent: Bool) {
        self.id = id
        self.title = title
        self.detail = detail
        self.carriesMailboxContent = carriesMailboxContent
    }
}

public enum OutboundPathCatalog {
    /// Every outbound request category in the app, mirroring the connection
    /// surfaces in `MailConnection.swift` (IMAP/SMTP/Graph/OAuth/unsubscribe)
    /// and `HTMLMessageView` (remote images). Device-only AI summaries are
    /// intentionally absent: FoundationModels never sends mailbox content
    /// off-device, which the dashboard states separately.
    public static let all: [OutboundPath] = [
        OutboundPath(
            id: "imap",
            title: "IMAP sync",
            detail: "Fetches headers and message bodies from your mail provider. Message content travels to and from the provider's server.",
            carriesMailboxContent: true
        ),
        OutboundPath(
            id: "smtp",
            title: "SMTP sending",
            detail: "Delivers messages you send, including recipients, body, and attachments, to your mail provider.",
            carriesMailboxContent: true
        ),
        OutboundPath(
            id: "graph",
            title: "Microsoft Graph (Outlook)",
            detail: "For Outlook accounts: sync, send, and profile lookups through Microsoft Graph. Message content travels to Microsoft servers.",
            carriesMailboxContent: true
        ),
        OutboundPath(
            id: "oauth",
            title: "Account sign-in",
            detail: "OAuth device-code or browser flows against your provider's sign-in endpoints. Sends client IDs and authorization codes only.",
            carriesMailboxContent: false
        ),
        OutboundPath(
            id: "unsubscribe",
            title: "One-click unsubscribe",
            detail: "RFC 8058 unsubscribe POSTs to a newsletter's own server when you unsubscribe. Sends only the unsubscribe token from that message.",
            carriesMailboxContent: false
        ),
        OutboundPath(
            id: "remote-images",
            title: "Remote images in mail",
            detail: "Off-device image loads from sender-hosted servers. Disabled unless you allow remote content; your IP is visible to the sender when allowed.",
            carriesMailboxContent: false
        ),
        OutboundPath(
            id: "provider-search",
            title: "Provider-side search",
            detail: "Search queries forwarded to your provider for results beyond the local cache. Sends the query terms only.",
            carriesMailboxContent: false
        ),
    ]

    /// Summary shown above the catalog: what never leaves the device.
    public static let onDeviceOnlySummary =
        "Summaries, drafts, rules, and search run on-device. No mailbox content is sent to any AI or analytics service."
}

// MARK: - Keyboard shortcut presets (UX-02)

/// Command shortcuts per preset. Values are the user-facing key descriptors;
/// the app maps these onto the shared command surface.
public struct ShortcutBinding: Hashable, Identifiable, Sendable {
    public enum Action: String, Hashable, Sendable, CaseIterable {
        case newMessage, reply, replyAll, archive, trash, flag, search, settings
    }

    public let action: Action
    public let key: String
    public let needsCommand: Bool
    public let needsShift: Bool

    public var id: Action { action }
}

public enum KeyboardShortcutPreset: String, CaseIterable, Sendable {
    case appleMail, gmail
    public var displayName: String {
        switch self {
        case .appleMail: return "Apple Mail"
        case .gmail: return "Gmail"
        }
    }

    public var bindings: [ShortcutBinding] {
        switch self {
        case .appleMail:
            return [
                ShortcutBinding(action: .newMessage, key: "n", needsCommand: true, needsShift: false),
                ShortcutBinding(action: .reply, key: "r", needsCommand: true, needsShift: false),
                ShortcutBinding(action: .replyAll, key: "r", needsCommand: true, needsShift: true),
                ShortcutBinding(action: .archive, key: "e", needsCommand: true, needsShift: false),
                ShortcutBinding(action: .trash, key: "d", needsCommand: true, needsShift: false),
                ShortcutBinding(action: .flag, key: "l", needsCommand: true, needsShift: false),
                ShortcutBinding(action: .search, key: "f", needsCommand: true, needsShift: true),
                ShortcutBinding(action: .settings, key: ",", needsCommand: true, needsShift: false),
            ]
        case .gmail:
            return [
                ShortcutBinding(action: .newMessage, key: "c", needsCommand: false, needsShift: false),
                ShortcutBinding(action: .reply, key: "r", needsCommand: false, needsShift: false),
                ShortcutBinding(action: .replyAll, key: "a", needsCommand: false, needsShift: false),
                ShortcutBinding(action: .archive, key: "e", needsCommand: false, needsShift: false),
                ShortcutBinding(action: .trash, key: "#", needsCommand: false, needsShift: false),
                ShortcutBinding(action: .flag, key: "l", needsCommand: false, needsShift: false),
                ShortcutBinding(action: .search, key: "/", needsCommand: false, needsShift: false),
                ShortcutBinding(action: .settings, key: ",", needsCommand: true, needsShift: false),
            ]
        }
    }

    public static func `default`() -> KeyboardShortcutPreset { .appleMail }
}

public extension ShortcutBinding.Action {
    /// User-facing action name (settings UI, menus).
    var label: String {
        switch self {
        case .newMessage: return "New message"
        case .reply: return "Reply"
        case .replyAll: return "Reply all"
        case .archive: return "Archive"
        case .trash: return "Trash"
        case .flag: return "Flag"
        case .search: return "Search"
        case .settings: return "Settings…"
        }
    }
}

public extension ShortcutBinding {
    /// Glyph rendering of the binding, e.g. "⌘N" or "E".
    var displayKeys: String {
        var out = ""
        if needsCommand { out += "⌘" }
        if needsShift { out += "⇧" }
        out += (key.count == 1 && key.first?.isLetter == true) ? key.uppercased() : key
        return out
    }
}
