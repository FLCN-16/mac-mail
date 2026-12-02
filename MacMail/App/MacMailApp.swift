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
    }

    var body: some Scene {
        WindowGroup {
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
                .task {
                    outbox.start()
                    rules.startObservingIngest()
                    followUps.startObservingIngest()
                }
                .onDisappear { outbox.stop() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 680)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Message") {
                    if let sender = linkedSenderID ?? linked.accounts.first?.id, let id = store.newMessage(account: sender) {
                        openWindow(id: "compose", value: id)
                    }
                }.keyboardShortcut("n").disabled(linked.accounts.isEmpty)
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
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 760, height: 560)
    }
}

extension FocusedValues {
    @Entry var linkedSenderID: String?
}
