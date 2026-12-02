import MailStorage
import SwiftUI

struct InboxView: View {
    @Environment(LinkedAccounts.self) private var linked
    @State private var linking = false
    @SceneStorage("linkedInboxSelection") private var selectedAccountID: String?
    @SceneStorage("linkedInboxCategory") private var selectedCategory = "all"
    @State private var selectedTagID: String?
    @State private var creatingTag = false
    @State private var newTagName = ""

    private var selectedAccount: MailIdentity? {
        linked.accounts.first { $0.id == selectedAccountID }
    }

    private var mailboxAccounts: [MailIdentity] {
        if let selectedAccount { return [selectedAccount] }
        return linked.accounts.filter { $0.setup?.includeInUnifiedInbox != false }
    }

    private var senderID: String? { mailboxAccounts.first?.id ?? linked.accounts.first?.id }

    private func composeLinked() {
        guard let senderID else { linking = true; return }
        if let id = composeStore.newMessage(account: senderID) { openWindow(id: "compose", value: id) }
    }

    @Environment(ComposeStore.self) private var composeStore
    @Environment(OutboxDispatcher.self) private var dispatcher
    @Environment(\.openWindow) private var openWindow

    @SceneStorage("linkedMailboxFolder") private var folder = "All inboxes"
    @State private var senders: [String: String] = [:]
    @State private var sending: Set<String> = []
    @State private var drafts: [String: String] = [:]
    @State private var showSidebar = true
    @State private var showingFolders = false
    @State private var showingScreening = false

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 10) {
                if showSidebar {
                    sidebar.frame(width: geo.size.width < 1000 ? 178 : 204)
                }
                if linked.accounts.isEmpty {
                    ContentUnavailableView {
                        Label("Link a mail account", systemImage: "envelope")
                    } actions: {
                        Button("Add Account") { linking = true }
                    }
                } else {
                    LinkedInboxView(accounts: mailboxAccounts,
                                    folder: selectedAccount == nil ? folder : "Inbox",
                                    category: selectedCategory,
                                    tagID: selectedTagID,
                                    toggleSidebar: { showSidebar.toggle() },
                                    compose: composeLinked,
                                    texts: $drafts, senders: $senders, sending: $sending)
                        .safeAreaInset(edge: .top, spacing: 0) {
                            if !showSidebar { WindowControlRow() }
                        }
                }
            }
            .padding(10)
        }
        .ignoresSafeArea(.container, edges: .top)
        .frame(minWidth: 780, minHeight: 450)
        .background {
            ZStack {
                Color(nsColor: .windowBackgroundColor)
                LinearGradient(colors: [.brown.opacity(0.19), .indigo.opacity(0.32), .purple.opacity(0.22)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                RadialGradient(colors: [.teal.opacity(0.32), .clear], center: .bottomLeading,
                               startRadius: 0, endRadius: 420)
                    .blur(radius: 24)
            }
            .drawingGroup()
            .ignoresSafeArea()
        }
        .focusedSceneValue(\.linkedSenderID, senderID)
        .sheet(isPresented: $linking) {
            LinkMailAccountView(linked: linked) { selectedAccountID = $0.id }
        }
        .sheet(isPresented: $showingFolders) {
            FolderManagementView()
                .environment(linked)
                .environment(linked.localStore)
        }
        .sheet(isPresented: $showingScreening) {
            ScreeningView()
                .environment(linked)
                .environment(linked.localStore)
        }
        .alert("Composer unavailable", isPresented: Binding(get: { composeStore.error != nil }, set: { if !$0 { composeStore.error = nil } })) {
            Button("OK") { composeStore.error = nil }
        } message: { Text(composeStore.error ?? "") }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            WindowControlRow().frame(height: 36)
            Button { composeLinked() } label: {
                Label("New Message", systemImage: "square.and.pencil")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .help("New message (⌘N)")
            .padding(.horizontal, 12).padding(.vertical, 8)

            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    sectionTitle("Mailboxes")
                    folderButton("All inboxes", "tray.full")
                    folderButton("Flagged", "flag")
                    folderButton("To Reply", "arrowshape.turn.up.left")
                    folderButton("Waiting on Them", "hourglass")
                    folderButton("Subscriptions", "newspaper")
                    folderButton("Archive", "archivebox")
                    folderButton("Sent", "paperplane")
                    folderButton("Trash", "trash")

                    sectionTitle("Categories")
                    categoryButton("All", slug: "all", symbol: "tray.2")
                    categoryButton("Primary", slug: "primary", symbol: "person.2")
                    categoryButton("Updates", slug: "updates", symbol: "bell.badge")
                    categoryButton("Promotions", slug: "promotions", symbol: "tag")

                    HStack {
                        sectionTitle("Tags")
                        Spacer()
                        Button {
                            newTagName = ""
                            creatingTag = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 12).padding(.trailing, 8)
                        .help("New tag")
                        .popover(isPresented: $creatingTag) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("New Tag").font(.headline)
                                TextField("Tag name", text: $newTagName)
                                    .onSubmit { saveNewTag() }
                                HStack {
                                    Spacer()
                                    Button("Add") { saveNewTag() }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(newTagName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                            .padding(14)
                            .frame(width: 220)
                        }
                    }
                    ForEach(linked.localStore.tags) { tag in
                        tagButton(tag)
                    }
                    if !linked.accounts.isEmpty {
                        sectionTitle("Accounts")
                        ForEach(linked.accounts) { account in
                            Button { selectedAccountID = account.id } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack {
                                        if let setup = account.setup { Circle().fill(Color(accountRGB: setup.color)).frame(width: 8, height: 8) }
                                        Text(account.name).fontWeight(.medium)
                                    }
                                    Text(account.address).font(.caption).foregroundStyle(.secondary)
                                }.lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8).contentShape(Rectangle())
                                .background(selectedAccountID == account.id ? Color.accentColor.opacity(0.14) : .clear,
                                            in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain).help(account.address)
                        }
                    }
                    sectionTitle("Tools")
                    Button { openWindow(id: "settings") } label: {
                        Label("Settings", systemImage: "gearshape")
                            .padding(9).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Settings (⌘,")
                    Button { showingScreening = true } label: {
                        Label("Screening", systemImage: "shield.lefthalf.filled.badge.person")
                            .padding(9).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Review first-time senders")
                    Button { showingFolders = true } label: {
                        Label("Folders & Import", systemImage: "folder.badge.gearshape")
                            .padding(9).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Manage folders and import mail")

                    sectionTitle("On My Mac")
                    draftGroup("Drafts", symbol: "doc", queued: false)
                    Button {
                        openWindow(id: "outbox")
                    } label: {
                        HStack {
                            Label("Local outbox", systemImage: "tray.and.arrow.up")
                            Spacer()
                            if dispatcher.jobs.contains(where: { $0.status == .failed }) {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(.red).font(.caption)
                            }
                        }.padding(12).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.padding(.horizontal, 8).padding(.bottom, 12)
            }
            Divider()
            Button { linking = true } label: {
                Label(linked.accounts.isEmpty ? "Link Mail Account" : "Manage Accounts", systemImage: "person.crop.circle.badge.plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
        .floatingPanel(sidebar: true)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.leading, 9).padding(.top, 12).padding(.bottom, 3)
            .accessibilityAddTraits(.isHeader)
    }

    private func draftGroup(_ title: String, symbol: String, queued: Bool) -> some View {
        let items = composeStore.messages.filter { ($0.queuedFor != nil) == queued }
        return DisclosureGroup {
            ForEach(items) { item in
                Button {
                    openWindow(id: "compose", value: item.id)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).lineLimit(1)
                        Text(item.to.isEmpty ? item.account : item.to)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).help(item.title)
            }
        } label: {
            HStack {
                Label(title, systemImage: symbol)
                Spacer()
                Text(items.count, format: .number).foregroundStyle(.secondary).monospacedDigit()
            }
        }.disabled(items.isEmpty).padding(.horizontal, 9).padding(.vertical, 5)
    }

    private func folderButton(_ name: String, _ symbol: String) -> some View {
        let isSelected = selectedAccount == nil && folder == name && selectedTagID == nil
        return Button {
            selectedAccountID = nil
            selectedTagID = nil
            folder = name
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(name == "Flagged" ? Color.orange : .blue)
                    .frame(width: 20)
                Text(name).font(.body.weight(isSelected ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).padding(.vertical, 6).contentShape(Rectangle())
            .background(isSelected ? Color.blue.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func categoryButton(_ name: String, slug: String, symbol: String) -> some View {
        let isSelected = selectedCategory == slug && selectedTagID == nil
        return Button {
            selectedTagID = nil
            selectedCategory = slug
        } label: {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 20)
                Text(name).font(.body.weight(isSelected ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).padding(.vertical, 5).contentShape(Rectangle())
            .background(isSelected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
    }

    private func tagButton(_ tag: TagRecord) -> some View {
        let isSelected = selectedTagID == tag.id
        return Button {
            selectedTagID = isSelected ? nil : tag.id
        } label: {
            HStack(spacing: 10) {
                Circle().fill(Color(accountRGB: tag.colorRGB)).frame(width: 8, height: 8).frame(width: 20)
                Text(tag.name).font(.body.weight(isSelected ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9).padding(.vertical, 5).contentShape(Rectangle())
            .background(isSelected ? Color.accentColor.opacity(0.14) : .clear, in: RoundedRectangle(cornerRadius: 9))
        }.buttonStyle(.plain)
    }

    private func saveNewTag() {
        let name = newTagName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        creatingTag = false
        newTagName = ""
        Task { await linked.localStore.createTag(name: name, accountID: selectedAccountID) }
    }
}

private extension View {
    func floatingPanel(sidebar: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return background(Color(nsColor: .textBackgroundColor).opacity(sidebar ? 0.35 : 0.45))
            .glassEffect(.regular, in: shape)
            .overlay { shape.strokeBorder(.white.opacity(0.14)) }
            .shadow(color: .black.opacity(0.13), radius: 8, y: 2)
    }

}

private struct WindowControlRow: NSViewRepresentable {
    func makeNSView(context: Context) -> Guide { Guide() }
    func updateNSView(_ view: Guide, context: Context) { view.needsLayout = true }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Guide, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 100, height: 36)
    }

    final class Guide: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            needsLayout = true
        }

        override func layout() {
            super.layout()
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let host = close.superview else { return }
            let buttons = [close, window.standardWindowButton(.miniaturizeButton),
                           window.standardWindowButton(.zoomButton)].compactMap { $0 }
            let anchor = convert(NSPoint(x: 15, y: bounds.midY), to: host)
            let delta = NSPoint(x: anchor.x - close.frame.minX, y: anchor.y - close.frame.midY)
            for button in buttons where button.superview === host {
                button.setFrameOrigin(NSPoint(x: button.frame.minX + delta.x, y: button.frame.minY + delta.y))
            }
        }
    }
}
