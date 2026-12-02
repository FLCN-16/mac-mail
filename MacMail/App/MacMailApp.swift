import MailCore
import SwiftUI

@main
struct MacMailApp: App {
    @State private var linked = LinkedAccounts()
    @FocusedValue(\.linkedSenderID) private var linkedSenderID
    @State private var store = ComposeStore()
    @State private var viewerPreferences = EmailViewerPreferencesStore()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup {
            InboxView()
                .environment(store)
                .environment(linked)
                .environment(viewerPreferences)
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
        }
        WindowGroup("Message", id: "compose", for: UUID.self) { $id in
            if let id { ComposeView(id: id).environment(store).environment(linked) }
        }
        .defaultSize(width: 700, height: 560)
    }
}

extension FocusedValues {
    @Entry var linkedSenderID: String?
}
