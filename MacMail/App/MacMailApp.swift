import MailCore
import MailStorage
import SwiftUI

@main
struct MacMailApp: App {
    @State private var linked: LinkedAccounts
    @FocusedValue(\.linkedSenderID) private var linkedSenderID
    @State private var store: ComposeStore
    @State private var viewerPreferences = EmailViewerPreferencesStore()
    @State private var outbox: OutboxDispatcher
    @State private var mailStore = LocalMailStore.shared
    @State private var settings = AppSettingsStore()
    @State private var identities: IdentityStore
    @State private var assistantProvider = AssistantProvider()
    @State private var rules: RulesStore
    @State private var followUps: FollowUpCoordinator
    @State private var governance: AgentGovernanceStore
    @State private var deepLinkRouter: DeepLinkRouter
    @State private var notifications: NotificationCoordinator
    @State private var badges: UnreadBadgeController
    @State private var notch: NotchSurfaceController
    @Environment(\.openWindow) private var openWindow

    init() {
        let linked = LinkedAccounts()
        let store = ComposeStore()
        _linked = State(initialValue: linked)
        _store = State(initialValue: store)
        _outbox = State(initialValue: OutboxDispatcher(linked: linked, composeStore: store))
        _identities = State(initialValue: IdentityStore())
        _rules = State(initialValue: RulesStore(linked: linked))
        _followUps = State(initialValue: FollowUpCoordinator(linked: linked))
        _governance = State(initialValue: AgentGovernanceStore(linked: linked))
        let router = DeepLinkRouter()
        let notifications = NotificationCoordinator(deepLinkRouter: router)
        _deepLinkRouter = State(initialValue: router)
        _notifications = State(initialValue: notifications)
        _badges = State(initialValue: UnreadBadgeController())
        _notch = State(initialValue: NotchSurfaceController(linked: linked, composeStore: store))
        outbox.notificationCoordinator = notifications
        notch.notificationCoordinator = notifications
    }

    var body: some Scene {
        WindowGroup("MacMail", id: "main") {
            InboxView()
                .environment(store)
                .environment(linked)
                .environment(viewerPreferences)
                .environment(outbox)
                .environment(mailStore)
                .environment(settings)
                .environment(identities)
                .environment(assistantProvider)
                .environment(rules)
                .environment(followUps)
                .environment(governance)
                .environment(deepLinkRouter)
                .environment(badges)
                .environment(notch)
                .onOpenURL { url in
                    guard let link = MacMailDeepLink.parse(url) else { return }
                    switch link {
                    case .settings:
                        openWindow(id: "settings")
                    case .compose(let accountID):
                        if let sender = accountID ?? linked.accounts.first?.id,
                           let id = store.newMessage(account: sender) {
                            openWindow(id: "compose", value: id)
                        }
                    case .thread:
                        deepLinkRouter.route(link)
                    }
                }
                .task {
                    outbox.start()
                    rules.startObservingIngest()
                    followUps.startObservingIngest()
                    badges.start()
                    notifications.requestAuthorizationIfNeeded()
                    // R2: assistant choice and first-run onboarding need the
                    // persisted preferences before any decision is made.
                    await settings.load()
                    await assistantProvider.loadPersisted()
                    if linked.accounts.isEmpty && !settings.onboarding.isCompleted {
                        openWindow(id: "onboarding")
                    }
                }
                // NCH-01/02: quick reply from the notch opens the compose
                // window for the draft the notch created.
                .onReceive(NotificationCenter.default.publisher(for: .openComposeWindow)) { note in
                    guard let id = note.userInfo?["draftID"] as? UUID else { return }
                    openWindow(id: "compose", value: id)
                }
                .onDisappear {
                    outbox.stop()
                    badges.stop()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 680)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Message") {
                    if let sender = linkedSenderID ?? linked.accounts.first?.id, let id = store.newMessage(account: sender) {
                        openWindow(id: "compose", value: id)
                    }
                }
                .keyboardShortcut(newMessageShortcut)
                .disabled(linked.accounts.isEmpty)
            }
            CommandGroup(after: .appSettings) {
                Button("MacMail Settings…") {
                    openWindow(id: "settings")
                }.keyboardShortcut(",")
            }
        }
        WindowGroup("Message", id: "compose", for: UUID.self) { $id in
            if let id { ComposeView(id: id).environment(store).environment(linked).environment(mailStore).environment(identities).environment(assistantProvider) }
        }
        .defaultSize(width: 700, height: 560)

        WindowGroup("Outbox", id: "outbox") {
            OutboxView()
                .environment(linked)
                .environment(outbox)
        }
        .defaultSize(width: 560, height: 480)

        WindowGroup("Settings", id: "settings") {
            SettingsScreen()
                .environment(linked)
                .environment(mailStore)
                .environment(settings)
                .environment(identities)
                .environment(viewerPreferences)
                .environment(rules)
                .environment(governance)
                .environment(assistantProvider)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 760, height: 560)

        // R2: first-run onboarding and guided account setup.
        WindowGroup("Welcome", id: "onboarding") {
            OnboardingView()
                .environment(linked)
                .environment(settings)
                .environment(assistantProvider)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 560, height: 480)

        MenuBarExtra("MacMail", systemImage: "tray.fill") {
            MailMenuBarContent()
                .environment(linked)
                .environment(store)
                .environment(badges)
        }
        .menuBarExtraStyle(.window)
    }
}

extension FocusedValues {
    @Entry var linkedSenderID: String?
}

extension MacMailApp {
    /// The New Message binding resolved from the user's keyboard preset (UX-02).
    var newMessageShortcut: KeyEquivalent {
        let preset = KeyboardShortcutPreset(rawValue: settings.general.shortcutPreset ?? "") ?? .default()
        let binding = preset.bindings.first { $0.action == .newMessage }
        return KeyEquivalent(Character(binding?.key ?? "n"))
    }
}
