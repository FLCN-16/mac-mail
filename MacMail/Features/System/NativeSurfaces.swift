import AppKit
import MailCore
import MailStorage
import SwiftUI
import UserNotifications

// MARK: - Dock unread badge (SYS-02)

/// Keeps the dock badge reconciled with the unread query in the shared
/// database. The decision logic lives in `DockBadgePolicy` (MailCore) so it
/// is unit-testable; this controller only applies it.
@MainActor @Observable
final class UnreadBadgeController {
    private(set) var unreadCount = 0
    private var refreshTask: Task<Void, Never>?

    private let localStore: LocalMailStore
    private var reader: MailDatabaseReader?

    init(localStore: LocalMailStore = .shared) {
        self.localStore = localStore
        if let database = localStore.database, let url = database.databaseURL {
            let key = try? SharedDatabaseKeyStore.loadOrCreateKey(appGroupID: MailDatabase.sharedAppGroupID)
            self.reader = try? MailDatabaseReader(databaseURL: url, encryptionKey: key)
        }
    }

    func start() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
    }

    func refresh() async {
        guard let reader else { return }
        do {
            unreadCount = try reader.totalUnreadCount()
        } catch {
            // Keep the last known count; a transient reader failure must not
            // wipe the badge or the menu-bar total.
        }
        apply()
    }

    func apply() {
        NSApp.dockTile.badgeLabel = DockBadgePolicy.badgeLabel(unreadCount: unreadCount)
    }
}

// MARK: - Deep-link routing (SYS-03)

/// Routes `macmail://` deep links (widget taps, notification taps, external
/// links) into the right surface. `pendingThreadID` is consumed by the inbox
/// list, which selects the thread.
@MainActor @Observable
final class DeepLinkRouter {
    private(set) var pendingThreadID: String?
    private(set) var pendingComposeAccountID: String?

    func route(_ url: URL) {
        guard let link = MacMailDeepLink.parse(url) else { return }
        route(link)
    }

    func route(_ link: MacMailDeepLink) {
        switch link {
        case let .thread(id, _):
            pendingThreadID = id
        case let .compose(accountID):
            pendingComposeAccountID = accountID
        case .settings:
            break // handled in MacMailApp via openWindow
        }
    }

    func consumeThread() {
        pendingThreadID = nil
    }
}

// MARK: - Notification authorization & handlers (SYS-02)

/// Requests notification authorization and posts the local notifications the
/// app surface owns: new-mail digests and failed-send alerts. Tapping a
/// thread notification routes through `DeepLinkRouter`.
@MainActor
final class NotificationCoordinator: NSObject, UNUserNotificationCenterDelegate {
    nonisolated static let threadIDKey = "macmail.threadID"

    private let deepLinkRouter: DeepLinkRouter

    init(deepLinkRouter: DeepLinkRouter) {
        self.deepLinkRouter = deepLinkRouter
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    /// Idempotent; safe to call on every launch.
    func requestAuthorizationIfNeeded() {
        let center = UNUserNotificationCenter.current()
        Task {
            let settings = await center.notificationSettings()
            guard settings.authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound])
        }
    }

    func postSendFailure(subject: String) {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Message not sent")
        content.body = String(localized: "“\(subject)” is still in the outbox. Open MacMail to retry.")
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        Task {
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    /// NCH-07: the standard-notification fallback for a new message — used
    /// when the notch surface is disabled or Focus suppresses the notch. The
    /// system applies the user's Focus settings to this notification itself.
    func postNewMail(subject: String, sender: String, threadID: String) {
        let content = UNMutableNotificationContent()
        content.title = sender
        content.body = subject
        content.userInfo = [Self.threadIDKey: threadID]
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        Task {
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    /// Delegate: notification taps carrying a thread id deep-link to it.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        if let threadID = userInfo[Self.threadIDKey] as? String {
            Task { @MainActor in
                deepLinkRouter.route(.thread(id: threadID, accountID: nil))
            }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}

// MARK: - Menu-bar extra (SYS-02)

/// Menu-bar unread summary. Shares the reconciled unread count with the dock
/// badge through `UnreadBadgeController` so the two surfaces never disagree.
struct MailMenuBarContent: View {
    @Environment(LinkedAccounts.self) private var linked
    @Environment(ComposeStore.self) private var composeStore
    @Environment(UnreadBadgeController.self) private var badges
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("MacMail")
                    .font(.headline)
                Spacer()
                if badges.unreadCount > 0 {
                    Text("\(badges.unreadCount) unread")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            if linked.accounts.isEmpty {
                Text("No accounts linked yet")
                    .foregroundStyle(.secondary)
            } else {
                Button("Open MacMail") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "main")
                }
                .keyboardShortcut("o")
            }
            Button("New Message") {
                if let sender = linked.accounts.first?.id {
                    if let id = composeStore.newMessage(account: sender) {
                        openWindow(id: "compose", value: id)
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }
            }
            .keyboardShortcut("n")
            .disabled(linked.accounts.isEmpty)
        }
        .padding(4)
        .frame(width: 240)
        .buttonStyle(.glass)
    }
}
