import AppKit
import MailCore
import MailStorage
import SwiftUI
extension Color {
    init(accountRGB rgb: Int) {
        self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
}


extension MailIdentity.Provider {
    var symbol: String {
        switch self {
        case .icloud: "icloud.fill"
        case .gmail: "envelope.fill"
        case .outlook: "rectangle.stack.fill"
        case .yahoo: "y.square.fill"
        case .fastmail: "paperplane.fill"
        case .other: "server.rack"
        }
    }
    var tint: Color {
        switch self {
        case .icloud: .cyan
        case .gmail: .red
        case .outlook: .blue
        case .yahoo: .purple
        case .fastmail: .indigo
        case .other: .gray
        }
    }
    var passwordHelp: URL? {
        switch self {
        case .icloud: URL(string: "https://account.apple.com/account/manage")
        case .gmail: URL(string: "https://myaccount.google.com/apppasswords")
        case .yahoo: URL(string: "https://login.yahoo.com/account/security")
        case .fastmail: URL(string: "https://app.fastmail.com/settings/security/devicekeys")
        case .outlook, .other: nil
        }
    }
}

struct LinkMailAccountView: View {
    @Bindable var linked: LinkedAccounts
    let select: (MailIdentity) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var provider: MailIdentity.Provider?
    @State private var address = ""
    @State private var password = ""
    @State private var error: String?
    @State private var pending: MicrosoftSignIn.DeviceCodePending?
    @State private var work: Task<Void, Never>?
    @State private var google: GoogleMailSignIn?
    @State private var setup = ICloudSetup()
    @State private var smtpPassword = ""
    @State private var checks: [MailEndpoint: ConnectionCheck] = [:]
    @State private var chooseHost = false
    @State private var editingClientID = false

    private var email: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validEmail: Bool {
        email.range(of: #"^[^\s@<>;,]+@[^\s@<>;,]+\.[^\s@<>;,]+$"#, options: .regularExpression) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if let provider, provider != .icloud {
                    Image(systemName: provider.symbol).font(.title2).foregroundStyle(provider.tint)
                }
                Text(provider == .icloud ? "Add your iCloud account" : (provider?.title ?? "Mail accounts")).font(.title2.weight(.semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Close")
                    .keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 26).padding(.top, 22).padding(.bottom, provider == .icloud ? 0 : 20)
            if provider != .icloud { Divider() }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let provider { signIn(provider) } else { chooser }
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle").font(.callout)
                            .foregroundStyle(.red).textSelection(.enabled)
                    }
                }.padding(22).frame(maxWidth: .infinity, alignment: .leading)
            }
            if provider != nil {
                Divider()
                HStack {
                    Button("Back") { reset() }
                    Spacer()
                    if work != nil {
                        ProgressView().controlSize(.small)
                        Text(pending == nil ? "Connecting…" : "Waiting for Microsoft…").foregroundStyle(.secondary)
                    } else {
                        Button(actionTitle) { start() }.buttonStyle(.borderedProminent)
                            .disabled(!ready).keyboardShortcut(.defaultAction)
                    }
                }.padding(16)
            }
        }.frame(width: provider == .icloud ? 860 : 490, height: provider == .icloud ? 584 : 458)
        .preferredColorScheme(provider == .icloud ? .dark : nil)
        .onChange(of: setup) { checks = [:] }
        .onChange(of: address) { checks = [:] }
        .onChange(of: password) { checks = [:] }
        .onChange(of: smtpPassword) { checks = [:] }
        .onDisappear { work?.cancel(); google?.cancel() }
    }

    private var chooser: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a mailbox").font(.headline)
            HStack {
                TextField("Email address", text: $address).onSubmit { suggest() }
                Button("Continue") { suggest() }.disabled(!validEmail).buttonStyle(.borderedProminent)
            }
            Text(chooseHost ? "Choose the provider that hosts this address." : "Choose a provider")
                .font(.callout).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(MailIdentity.Provider.allCases) { item in
                    Button { provider = item; error = nil } label: {
                        HStack {
                            Image(systemName: item.symbol).foregroundStyle(item.tint).frame(width: 25)
                            Text(item.title).fontWeight(.medium)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }.padding(10).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            if !linked.accounts.isEmpty {
                Divider()
                Text("Connected accounts").font(.headline)
                ForEach(linked.accounts) { account in
                    HStack {
                        Image(systemName: account.provider.symbol).foregroundStyle(account.provider.tint)
                        Text(account.address).lineLimit(1)
                        Spacer()
                        Button("Unlink") { linked.unlink(account) }.controlSize(.small)
                    }
                }
            }
        }
    }

    private func input<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            content().textFieldStyle(.plain).padding(8).frame(maxWidth: .infinity, alignment: .leading)
                .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.25)) }
        }
    }

    private func serverCard(_ endpoint: MailEndpoint) -> some View {
        let incoming = endpoint == .incoming
        let state = checks[endpoint] ?? .idle
        let title: String = switch state {
        case .idle: "Unchecked"
        case .checking: "Checking…"
        case .connected: "Connected"
        case .failed: "Failed"
        }
        let color: Color = switch state {
        case .idle: .secondary
        case .checking: .orange
        case .connected: .green
        case .failed: .red
        }
        let securityBinding = Binding<MailTransportSetting>(
            get: { (incoming ? setup.incomingSecurity : setup.outgoingSecurity) ?? .implicitTLS },
            set: { if incoming { setup.incomingSecurity = $0 } else { setup.outgoingSecurity = $0 } }
        )
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(incoming ? "Incoming · IMAP" : "Outgoing · SMTP").fontWeight(.semibold)
                Spacer()
                HStack(spacing: 5) {
                    Circle().fill(color).frame(width: 6, height: 6)
                    Text(title).font(.caption)
                }.padding(.horizontal, 8).padding(.vertical, 3).background(.quaternary, in: Capsule())
            }
            HStack {
                TextField("Server", text: incoming ? $setup.incomingHost : $setup.outgoingHost).textFieldStyle(.plain)
                Spacer()
                TextField("Port", value: incoming ? $setup.incomingPort : $setup.outgoingPort, format: .number.grouping(.never))
                    .textFieldStyle(.plain).multilineTextAlignment(.trailing).frame(width: 42)
            }.padding(7).background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
            Picker("Security", selection: securityBinding) {
                ForEach(MailTransportSetting.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }.pickerStyle(.segmented).controlSize(.small)
            if case .failed(let reason) = state {
                Text(reason).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.2)) }
    }

    private var cloudForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Use an app-specific password from your Apple Account to connect to iCloud Mail.")
                .foregroundStyle(.secondary)
            Link("How to create an app-specific password…", destination: URL(string: "https://support.apple.com/102654")!)
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 14) {
                GridRow {
                    input("Email address") { TextField("name@icloud.com", text: $address) }
                    input("Password") { SecureField("App-specific password", text: $password) }
                }
                GridRow {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Account color").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            ForEach([0xEF5350, 0xAF906F, 0xEFAB45, 0xF7D950, 0x66C96D, 0x55CDB4, 0x60C7DC, 0x4285F4, 0x8178ED, 0xBC51DA, 0xED508A], id: \.self) { rgb in
                                Button { setup.color = rgb } label: {
                                    Circle().fill(Color(accountRGB: rgb)).frame(width: 18, height: 18)
                                        .overlay { if setup.color == rgb { Circle().stroke(Color(accountRGB: rgb), lineWidth: 2).padding(-3) } }
                                }.buttonStyle(.plain).accessibilityLabel(Color(accountRGB: rgb).description)
                            }
                            ColorPicker("Custom color", selection: Binding(get: { Color(accountRGB: setup.color) }, set: { value in
                                guard let c = NSColor(value).usingColorSpace(.sRGB) else { return }
                                setup.color = Int(c.redComponent * 255) << 16 | Int(c.greenComponent * 255) << 8 | Int(c.blueComponent * 255)
                            }), supportsOpacity: false).labelsHidden()
                        }
                    }
                    HStack {
                        input("Username") { TextField(String(email.prefix { $0 != "@" }), text: $setup.username) }
                        input("Account label") { TextField("iCloud", text: $setup.label) }
                    }
                }
                GridRow { serverCard(.incoming); serverCard(.outgoing) }
                GridRow {
                    input("SMTP username") { TextField(setup.username.isEmpty ? email : "Same as IMAP", text: $setup.smtpUsername) }
                    input("SMTP password") { SecureField("Same as IMAP", text: $smtpPassword) }
                }
            }
            HStack {
                Text("Include in unified inbox")
                Spacer()
                Toggle("Include in unified inbox", isOn: $setup.includeInUnifiedInbox).labelsHidden().toggleStyle(.switch)
            }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        }.disabled(work != nil)
    }

    /// R1: first-class manual IMAP/SMTP setup for providers outside the
    /// built-in five — every field editable, including transport security.
    private var manualForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Enter the IMAP and SMTP settings your mail provider gives you. Any standards-compliant mailbox works.")
                .foregroundStyle(.secondary)
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 14) {
                GridRow {
                    input("Email address") { TextField("name@example.com", text: $address) }
                    input("Password") { SecureField("Account or app password", text: $password) }
                }
                GridRow {
                    input("IMAP username") { TextField("Same as email", text: $setup.username) }
                    input("SMTP username") { TextField("Same as IMAP", text: $setup.smtpUsername) }
                }
                GridRow { serverCard(.incoming); serverCard(.outgoing) }
                GridRow {
                    input("Account label") { TextField("Work", text: $setup.label) }
                    input("SMTP password (if different)") { SecureField("Same as IMAP", text: $smtpPassword) }
                }
            }
            HStack {
                Text("Include in unified inbox")
                Spacer()
                Toggle("Include in unified inbox", isOn: $setup.includeInUnifiedInbox).labelsHidden().toggleStyle(.switch)
            }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        }.disabled(work != nil)
    }

    @ViewBuilder private func signIn(_ provider: MailIdentity.Provider) -> some View {
        if provider == .icloud {
            cloudForm
        } else if provider == .other {
            manualForm
        } else if provider == .outlook {
            if (UUID(uuidString: linked.microsoftClientID) == nil || editingClientID) && pending == nil {
                Text("Microsoft app setup").font(.headline)
                Text("Enter the public client ID for this build. MacMail remembers it for subsequent sign-ins.")
                    .foregroundStyle(.secondary)
                TextField("Application (client) ID", text: $linked.microsoftClientID)
            } else if let pending {
                Text("Enter this code on Microsoft’s sign-in page.").font(.headline)
                HStack {
                    Text(pending.code).font(.system(.title, design: .monospaced)).textSelection(.enabled)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(pending.code, forType: .string)
                    }
                }
                Link("Open Microsoft sign-in", destination: pending.verificationURL)
            } else {
                Text("Continue with your personal Outlook or Microsoft 365 account in your browser.")
                Button("App registration settings") { editingClientID = true }.buttonStyle(.link)
            }
        } else if provider == .gmail && !GoogleMailSignIn.clientID.isEmpty {
            Text("Continue with Google to choose your Gmail or Workspace mailbox.")
        } else {
            Text("Email address").font(.headline)
            TextField("name@example.com", text: $address).textFieldStyle(.roundedBorder)
            Text("App password").font(.headline)
            SecureField("Enter app password", text: $password).textFieldStyle(.roundedBorder).onSubmit { start() }
            if provider == .gmail {
                Text("Use a Google app password from an account with 2-Step Verification and app passwords enabled.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if provider == .fastmail {
                Text("Use your Fastmail sign-in address and an app password with Mail access. Your plan must include IMAP.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let url = provider.passwordHelp { Link("Create an app password at " + provider.title, destination: url) }
        }
    }

    private var actionTitle: String {
        if provider == .outlook { return "Continue with Microsoft" }
        if provider == .gmail && !GoogleMailSignIn.clientID.isEmpty { return "Continue with Google" }
        if provider == .other { return "Connect manually" }
        return "Link account"
    }
    private var ready: Bool {
        if provider == .outlook { return UUID(uuidString: linked.microsoftClientID) != nil }
        if provider == .gmail && !GoogleMailSignIn.clientID.isEmpty { return true }
        if provider == .icloud || provider == .other {
            guard !setup.incomingHost.isEmpty, !setup.outgoingHost.isEmpty,
                  (1...65535).contains(setup.incomingPort), (1...65535).contains(setup.outgoingPort) else { return false }
        }
        return validEmail && !password.isEmpty
    }

    private func suggest() {
        guard validEmail else { return }
        provider = MailIdentity.Provider.suggested(for: email)
        chooseHost = provider == nil
    }

    private func reset() {
        work?.cancel()
        google?.cancel()
        work = nil
        google = nil
        setup = ICloudSetup()
        checks = [:]
        smtpPassword = ""
        provider = nil
        pending = nil
        editingClientID = false
        password = ""
        error = nil
    }

    private func start() {
        guard let provider, ready, work == nil else { return }
        error = nil
        work = Task {
            do {
                let identity: MailIdentity
                switch provider {
                case .icloud, .other:
                    let id = UUID().uuidString
                    let account = MailIdentity(id: id, name: setup.label.isEmpty ? provider.title : setup.label,
                                               address: email, provider: provider, credentialKey: id, setup: setup)
                    identity = try await linked.connect(account, secret: password, smtpPassword: smtpPassword.isEmpty ? nil : smtpPassword) {
                        checks[$0] = $1
                    }
                case .outlook:
                    let device = try await MicrosoftSignIn.begin(clientID: linked.microsoftClientID)
                    try Task.checkCancellation()
                    pending = device
                    let (account, refresh, access) = try await MicrosoftSignIn.complete(device)
                    identity = try await linked.connect(account, secret: refresh, accessToken: access)
                case .gmail where !GoogleMailSignIn.clientID.isEmpty:
                    guard let window = NSApp.keyWindow else { throw LinkMailError.message("Reopen account setup to sign in.") }
                    let auth = GoogleMailSignIn(window: window)
                    google = auth
                    let (account, secret) = try await auth.authorize(address: email)
                    identity = try await linked.connect(account, secret: secret)
                default:
                    let id = UUID().uuidString
                    let account = MailIdentity(id: id, name: provider.title, address: email, provider: provider, credentialKey: id)
                    let secret = password.trimmingCharacters(in: .whitespacesAndNewlines)
                    identity = try await linked.connect(account, secret: provider == .gmail ? secret.replacingOccurrences(of: " ", with: "") : secret)
                }
                try Task.checkCancellation()
                select(identity)
                dismiss()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = checks.values.contains { if case .failed = $0 { return true }; return false } ? nil : error.localizedDescription
                pending = nil
                work = nil
            }
        }
    }
}

private enum InboxQuickFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case unread = "Unread"
    case verified = "Verified"
    case trackers = "Trackers"
    case files = "Files"
    var id: Self { self }
}

private extension Set<String> {
    func toggledMembership(_ id: String) -> Set<String> {
        var copy = self
        if copy.contains(id) { copy.remove(id) } else { copy.insert(id) }
        return copy
    }
}

private struct UndoToast: Equatable {
    let message: String
    let revert: () -> Void
    static func == (lhs: UndoToast, rhs: UndoToast) -> Bool { lhs.message == rhs.message }
}

struct LinkedInboxView: View {
    let accounts: [MailIdentity]
    let folder: String
    var category: String = "all"
    var tagID: String? = nil
    let toggleSidebar: () -> Void
    let compose: () -> Void
    @Binding var texts: [String: String]
    @Binding var senders: [String: String]
    @Binding var sending: Set<String>
    @Environment(EmailViewerPreferencesStore.self) private var prefs
    @Environment(LinkedAccounts.self) private var linked
    @State private var pages: [String: [InboxEnvelope]] = [:]
    @State private var cachedEnvelopes: [InboxEnvelope] = []
    @State private var refreshID = UUID()
    private var messages: [InboxEnvelope] {
        let live = accounts.flatMap { pages[$0.id] ?? [] }
        if !cachedEnvelopes.isEmpty {
            return cachedEnvelopes
        }
        return live.sorted { ($0.received ?? .distantPast) > ($1.received ?? .distantPast) }
    }

    @State private var selection: String?
    @State private var query = ""
    @State private var quickFilter: InboxQuickFilter = .all
    @State private var loading = false
    @State private var syncTask: Task<Void, Never>?
    @State private var cacheLoadTask: Task<Void, Never>?
    @State private var presentationCache: [String: InboxRowPresentation] = [:]
    @State private var showSyncPopover = false
    @State private var inboxError: String?
    @State private var undoToast: UndoToast?
    @State private var bulkSelection: Set<String> = []
    @State private var lastBulkOutcome: BulkApply.Outcome?
    @State private var waitingOnThem: Set<String> = []
    @State private var pinnedThreads: Set<String> = []
    // NCH-01: message ids seen this session; the first sync pass seeds this
    // set silently, later arrivals are announced on the notch surface.
    @State private var seenMessageIDs: Set<String> = []
    @State private var doneInitialSync = false
    @Environment(AppSettingsStore.self) private var appSettings
    @Environment(IdentityStore.self) private var identities
    @Environment(DeepLinkRouter.self) private var deepLinkRouter
    @Environment(NotchSurfaceController.self) private var notch

    private func computeVisible(from source: [InboxEnvelope]) -> [InboxEnvelope] {
        source.filter { message in
            if folder != "Trash" && folder != "Archive" {
                guard !linked.isHiddenFromInbox(message.id) else { return false }
            }
            switch folder {
            case "Flagged":
                guard linked.isFlagged(message) else { return false }
            case "To Reply":
                guard linked.replyQueue.contains(message.id) else { return false }
            case "Subscriptions":
                guard message.subscription else { return false }
            default:
                break
            }
            switch quickFilter {
            case .all: break
            case .unread: guard linked.isUnread(message) else { return false }
            case .verified:
                if let cached = presentationCache[message.id], cached.isFullAnalysis {
                    guard cached.isVerifiedSender else { return false }
                } else {
                    let report = EmailHeaderAnalyzer.analyze(
                        headers: message.rawHeaders,
                        fromAddress: MIMEParser.parseParticipantList(message.sender).first?.address ?? message.replyAddress,
                        replyToAddresses: MIMEParser.parseParticipantList(message.replyAddress).map(\.address)
                    )
                    guard report.isVerifiedSender else { return false }
                }
            case .trackers:
                if let cached = presentationCache[message.id], cached.isFullAnalysis {
                    guard cached.hasPrivacyFindings else { return false }
                } else {
                    guard let html = message.htmlBody, HTMLSanitizer.sanitize(html).totalPrivacyFindingsCount > 0 else { return false }
                }
            case .files:
                guard !message.attachments.isEmpty else { return false }
            }
            if !cachedEnvelopes.isEmpty || query.isEmpty {
                return true
            }
            return message.subject.localizedStandardContains(query)
                || message.sender.localizedStandardContains(query)
                || (message.body ?? message.snippet).localizedStandardContains(query)
        }
    }

    private var visible: [InboxEnvelope] { computeVisible(from: messages) }
    private var selectedMessage: InboxEnvelope? { visible.first { $0.id == selection } }

    var body: some View {
        let currentMessages = messages
        let currentVisible = computeVisible(from: currentMessages)
        let currentSelected = currentVisible.first { $0.id == selection }
        let analysisSignature = "\(currentMessages.count)|\(currentMessages.first?.id ?? "")|\(currentMessages.last?.id ?? "")"

        HStack(spacing: 10) {
            listingPanel(totalLoaded: currentMessages.count, visibleEnvelopes: currentVisible)
                .frame(minWidth: 280, idealWidth: 330, maxWidth: 380)

            SelectedEmailViewerPane(
                baseMessage: currentSelected,
                accounts: accounts,
                selection: $selection,
                texts: $texts,
                senders: $senders,
                sending: $sending,
                onArchive: archiveMessage,
                onTrash: trashMessage,
                onSnooze: snoozeMessage,
                onEnvelopeLoaded: updateLoadedEnvelope
            )
            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { startSync() }
        .onDisappear {
            syncTask?.cancel()
            cacheLoadTask?.cancel()
        }
        .onChange(of: accounts.map(\.id)) { _, _ in startSync() }
        .task(id: "\(folder)|\(category)|\(tagID ?? "")|\(query)|\(accounts.map(\.id).joined(separator: ","))") {
            await loadCached()
        }
        .task(id: "identities|\(accounts.map(\.id).joined(separator: ","))") {
            await identities.refresh(accountIDs: accounts.map(\.id))
        }
        .task(id: analysisSignature) {
            await analyzePresentations(for: currentMessages)
        }
        .onChange(of: folder) { query = ""; quickFilter = .all }
        .onChange(of: currentVisible.map(\.id)) { _, ids in
            if let selection, !ids.contains(selection) {
                self.selection = nil
            }
        }
        // SYS-03: widget/notification taps land here as a pending thread id.
        // The id is a message id (thread roots mint the id); grouped threads
        // resolve to the newest visible sibling so the tap still lands.
        .onChange(of: deepLinkRouter.pendingThreadID) { _, pending in
            guard let pending else { return }
            if currentVisible.contains(where: { $0.id == pending }) {
                selection = pending
                deepLinkRouter.consumeThread()
                return
            }
            Task {
                let siblings = await linked.localStore.loadThreadEnvelopes(containingMessageID: pending)
                let target = siblings
                    .sorted { ($0.received ?? .distantPast) > ($1.received ?? .distantPast) }
                    .first { sibling in currentVisible.contains(where: { $0.id == sibling.id }) }
                if let target {
                    selection = target.id
                    deepLinkRouter.consumeThread()
                }
            }
        }
    }

    private func updateLoadedEnvelope(_ full: InboxEnvelope) {
        if var list = pages[full.accountID],
           let idx = list.firstIndex(where: { $0.id == full.id }) {
            list[idx] = full
            pages[full.accountID] = list
        }
        if let idx = cachedEnvelopes.firstIndex(where: { $0.id == full.id }) {
            cachedEnvelopes[idx] = full
        }
    }

    private func listingPanel(totalLoaded: Int, visibleEnvelopes: [InboxEnvelope]) -> some View {
        let unreadCount = visibleEnvelopes.reduce(0) { $0 + (linked.isUnread($1) ? 1 : 0) }
        let accountByID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let multiAccount = accounts.count > 1
        let envelopeByID = Dictionary(uniqueKeysWithValues: visibleEnvelopes.map { ($0.id, $0) })
        let messageRows: [EmailListRowItem] = visibleEnvelopes.map { message in
            let sourceAccount = accountByID[message.accountID] ?? accounts.first
            let presentation = presentationCache[message.id] ?? InboxRowPresentation.quick(from: message)
            return EmailListRowItem(
                id: message.id,
                accountID: message.accountID,
                accountLabel: multiAccount ? sourceAccount?.name : nil,
                accountTint: RowTint(provider: sourceAccount?.provider, setupColorRGB: sourceAccount?.setup?.color),
                subject: message.subject,
                tags: linked.localStore.threadTagsByThreadID[message.id] ?? [],
                currentCategory: linked.localStore.threadCategoryByThreadID[message.id] ?? "primary",
                isUnread: linked.isUnread(message),
                isFlagged: linked.isFlagged(message),
                isToReply: linked.replyQueue.contains(message.id),
                presentation: presentation
            )
        }
        // Group by date (INB-09): inserts compact section headers between
        // Today/Yesterday/This week/… buckets when the preference is on.
        let rowItems: [EmailListRowItem]
        if appSettings.general.groupByDate {
            let grouped = DateGrouper.group(
                visibleEnvelopes.compactMap { message -> (date: Date, id: String)? in
                    guard let received = message.received else { return nil }
                    return (received, message.id)
                }
            )
            let bucketTitle: (DateGrouper.Bucket) -> String = {
                switch $0 {
                case .today: "Today"
                case .yesterday: "Yesterday"
                case .thisWeek: "This Week"
                case .thisMonth: "This Month"
                case .older: "Older"
                }
            }
            var withHeaders: [EmailListRowItem] = []
            var consumed = Set<String>()
            for (bucket, ids) in grouped {
                withHeaders.append(.groupHeader(bucketTitle(bucket), index: withHeaders.count))
                for id in ids {
                    consumed.insert(id)
                    if let row = messageRows.first(where: { $0.id == id }) {
                        withHeaders.append(row)
                    }
                }
            }
            // Messages without a parseable date keep their place at the end.
            withHeaders.append(contentsOf: messageRows.filter { !consumed.contains($0.id) })
            rowItems = withHeaders
        } else {
            rowItems = messageRows
        }

        return VStack(alignment: .leading, spacing: 10) {
            // Listing Header
            HStack(spacing: 8) {
                Button(action: toggleSidebar) {
                    Image(systemName: "sidebar.left")
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .help("Toggle sidebar")

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(folder).font(.title3.bold()).lineLimit(1)
                        if unreadCount > 0 {
                            Text("\(unreadCount)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    Text(accounts.count == 1 ? accounts[0].address : "\(accounts.count) linked accounts")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        Button { compose() } label: {
                            Image(systemName: "square.and.pencil")
                                .frame(width: 26, height: 26)
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.circle)
                        .help("New message")

                        InboxSyncControlButton(
                            accounts: accounts,
                            showPopover: $showSyncPopover,
                            onSync: { startSync() },
                            onStop: { stopSync() }
                        )
                    }
                }
            }

            InboxSyncProgressBar(accountIDs: accounts.map(\.id))

            // Glass Search Bar
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                TextField("Search messages, senders, domains", text: $query)
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.quaternary.opacity(0.5), in: Capsule())

            // Filter Chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(InboxQuickFilter.allCases) { filter in
                        Button {
                            quickFilter = filter
                        } label: {
                            Text(filter.rawValue)
                                .font(.caption.weight(quickFilter == filter ? .semibold : .regular))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(quickFilter == filter ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1), in: Capsule())
                                .foregroundStyle(quickFilter == filter ? Color.accentColor : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let inboxError {
                Text(inboxError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(8)
                    .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
            }

            // Virtualized Email Rows
            // Search results (SRC-01–04, 07) take over while a query is active.
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                SearchResultsView(searchText: $query)
            } else if rowItems.isEmpty && !loading {
                // UX-06: unified empty state.
                FeatureStateView(.empty(
                    icon: "tray",
                    title: accounts.isEmpty ? "No active accounts" : "No messages",
                    message: query.isEmpty ? "Nothing matches this view." : "Try clearing your search or filter."
                ))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VirtualizedEmailList(
                    items: rowItems,
                    selectedID: selection,
                    availableTags: linked.localStore.tags,
                    allowHeaderAvatars: prefs.configuration.loadHeaderAvatars,
                    actions: EmailListActions(
                        onSelect: { id in
                            selection = id
                            if let message = envelopeByID[id], linked.isUnread(message) {
                                linked.setUnread(id, unread: false)
                            }
                        },
                        onToggleFlag: { id in
                            if let message = envelopeByID[id] {
                                linked.setFlagged(id, flagged: !linked.isFlagged(message))
                            }
                        },
                        onToggleUnread: { id in
                            if let message = envelopeByID[id] {
                                linked.setUnread(id, unread: !linked.isUnread(message))
                            }
                        },
                        onToggleToReply: { id in
                            linked.markForReply(id, marked: !linked.replyQueue.contains(id))
                        },
                        onToggleTag: { tag, id in
                            Task {
                                await linked.localStore.toggleTag(tag, onThread: id)
                                await loadCached()
                            }
                        },
                        onSetCategory: { cat, id in
                            Task {
                                await linked.localStore.setCategory(cat, forThread: id)
                                await loadCached()
                            }
                        },
                        onArchive: { id in
                            if let message = envelopeByID[id] { archiveMessage(message) }
                        },
                        onTrash: { id in
                            if let message = envelopeByID[id] { trashMessage(message) }
                        },
                        onTogglePin: { id in
                            linked.setPinned(id, pinned: !pinnedThreads.contains(id))
                            pinnedThreads = pinnedThreads.toggledMembership(id)
                        },
                        onToggleWaiting: { id in
                            linked.setWaitingOnThem(id, waiting: !waitingOnThem.contains(id))
                            waitingOnThem = waitingOnThem.toggledMembership(id)
                        },
                        isPinned: { pinnedThreads.contains($0) },
                        isWaiting: { waitingOnThem.contains($0) },
                        onBulkApply: { ids, action in
                            applyBulk(ids, action)
                        },
                        onToggleBulkSelect: { id in
                            if bulkSelection.contains(id) {
                                bulkSelection.remove(id)
                            } else {
                                bulkSelection.insert(id)
                            }
                        },
                        isBulkSelected: { bulkSelection.contains($0) }
                    ),
                    multiSelectedIDs: bulkSelection.isEmpty ? nil : bulkSelection
                )
            }

            if let outcome = lastBulkOutcome, !bulkSelection.isEmpty || outcome.failures.isEmpty == false {
                bulkOutcomeBar(outcome)
            } else if bulkSelection.count > 1 {
                bulkSelectionBar(count: bulkSelection.count,
                                  onArchive: { applyBulk(Array(bulkSelection), .archive) },
                                  onTrash: { applyBulk(Array(bulkSelection), .trash) },
                                  onClear: { bulkSelection = [] })
            }

            if let undoToast {
                HStack {
                    Text(undoToast.message)
                        .font(.caption.weight(.medium))
                    Spacer()
                    Button("Undo") {
                        undoToast.revert()
                        self.undoToast = nil
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .glassEffect(.regular, in: Capsule())
            } else if !loading && inboxError == nil {
                Text("\(visibleEnvelopes.count) of \(totalLoaded) loaded")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
        .padding(14)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.42))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.14))
        }
        .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
    }

    private func archiveMessage(_ message: InboxEnvelope) {
        let nextID = nextVisibleID(after: message.id)
        linked.setArchived(message.id, archived: true)
        if selection == message.id { selection = nextID }
        undoToast = UndoToast(message: "Archived") {
            linked.setArchived(message.id, archived: false)
            selection = message.id
        }
    }

    // MARK: - Bulk actions (INB-10)

    /// Applies one action to every selected message via the account layer's
    /// `BulkApply` wrappers, then reports per-item failures inline.
    private func applyBulk(_ ids: [String], _ action: BulkAction) {
        let outcome: BulkApply.Outcome
        switch action {
        case .markRead: outcome = linked.setUnread(ids, unread: false)
        case .flag: outcome = linked.setFlagged(ids, flagged: true)
        case .archive:
            outcome = linked.setArchived(ids, archived: true)
            for id in ids { bulkSelection.remove(id) }
        case .trash:
            outcome = linked.setTrashed(ids, trashed: true)
            for id in ids { bulkSelection.remove(id) }
        case .mute: outcome = linked.setMuted(ids, muted: true)
        }
        lastBulkOutcome = outcome
        if outcome.failures.isEmpty { bulkSelection.subtract(ids) }
        Task { await loadCached() }
    }

    private func bulkSelectionBar(count: Int, onArchive: @escaping () -> Void,
                                  onTrash: @escaping () -> Void, onClear: @escaping () -> Void) -> some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                Text("\(count) selected")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Button("Archive", action: onArchive).buttonStyle(.glass).controlSize(.small)
                Button("Trash", action: onTrash).buttonStyle(.glass).controlSize(.small)
                Button("Clear", action: onClear).buttonStyle(.plain).font(.caption)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
    }

    private func bulkOutcomeBar(_ outcome: BulkApply.Outcome) -> some View {
        HStack {
            Text(outcome.summary).font(.caption.weight(.medium))
            if !outcome.failures.isEmpty {
                Text(outcome.failures.map(\.reason).prefix(2).joined(separator: ", "))
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }
            Spacer()
            Button("Dismiss") { lastBulkOutcome = nil }
                .buttonStyle(.bordered)
                .controlSize(.mini)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: Capsule())
    }

    private func trashMessage(_ message: InboxEnvelope) {
        let nextID = nextVisibleID(after: message.id)
        linked.setTrashed(message.id, trashed: true)
        if selection == message.id { selection = nextID }
        undoToast = UndoToast(message: "Moved to Trash") {
            linked.setTrashed(message.id, trashed: false)
            selection = message.id
        }
    }

    private func snoozeMessage(_ message: InboxEnvelope, until date: Date?) {
        let previous = linked.snoozedUntil[message.id]
        let nextID = nextVisibleID(after: message.id)
        linked.setSnoozed(message.id, until: date)
        if date != nil && selection == message.id { selection = nextID }
        if let date {
            undoToast = UndoToast(message: "Snoozed until \(date.formatted(date: .abbreviated, time: .shortened))") {
                linked.setSnoozed(message.id, until: previous)
                selection = message.id
            }
        }
    }

    private func nextVisibleID(after id: String) -> String? {
        guard let idx = visible.firstIndex(where: { $0.id == id }) else { return visible.first?.id }
        if idx + 1 < visible.count { return visible[idx + 1].id }
        if idx > 0 { return visible[idx - 1].id }
        return nil
    }

    private func loadCached() async {
        cachedEnvelopes = await linked.localStore.loadCachedEnvelopes(
            accountIDs: accounts.map(\.id),
            folderName: folder,
            category: category,
            tagID: tagID,
            searchText: query
        )
        // Sync pin and Waiting-on-Them state from the thread records so the
        // context-menu checkmarks survive relaunch (INB-05/09).
        let ids = accounts.map(\.id)
        pinnedThreads = await linked.localStore.threadIDs(where: { $0.isPinned }, accountIDs: ids)
        waitingOnThem = await linked.localStore.threadIDs(where: { $0.waitingOnThem }, accountIDs: ids)
    }

    private func scheduleLoadCached() {
        cacheLoadTask?.cancel()
        cacheLoadTask = Task {
            await loadCached()
        }
    }

    private func analyzePresentations(for envelopes: [InboxEnvelope]) async {
        var missing: [InboxEnvelope] = []
        var immediateUpdates: [String: InboxRowPresentation] = [:]
        let now = Date()

        for envelope in envelopes {
            let fp = InboxRowPresentation.fingerprint(for: envelope)
            if let existing = presentationCache[envelope.id],
               existing.isFullAnalysis,
               existing.contentFingerprint == fp {
                continue
            }
            if (envelope.htmlBody == nil || envelope.htmlBody?.isEmpty == true) && envelope.rawHeaders.isEmpty {
                let quick = InboxRowPresentation.quick(from: envelope, now: now)
                immediateUpdates[envelope.id] = InboxRowPresentation(
                    contentFingerprint: quick.contentFingerprint,
                    senderDisplayName: quick.senderDisplayName,
                    senderAddress: quick.senderAddress,
                    senderInitials: quick.senderInitials,
                    avatarSource: quick.avatarSource,
                    isVerifiedSender: quick.isVerifiedSender,
                    hasAuthenticationFailure: quick.hasAuthenticationFailure,
                    hasUnsubscribeOption: quick.hasUnsubscribeOption,
                    trackerCount: quick.trackerCount,
                    hasPrivacyFindings: quick.hasPrivacyFindings,
                    cleanSnippet: quick.cleanSnippet,
                    formattedDate: quick.formattedDate,
                    attachmentCount: quick.attachmentCount,
                    firstAttachmentName: quick.firstAttachmentName,
                    isFullAnalysis: true
                )
            } else {
                missing.append(envelope)
            }
        }
        if !immediateUpdates.isEmpty {
            presentationCache.merge(immediateUpdates) { _, new in new }
        }
        guard !missing.isEmpty else { return }

        let chunkSize = 50
        var idx = 0
        while idx < missing.count {
            guard !Task.isCancelled else { return }
            let end = min(missing.count, idx + chunkSize)
            let chunk = Array(missing[idx..<end])
            let computed = await Task.detached(priority: .utility) {
                chunk.map { ($0.id, InboxRowPresentation.full(from: $0, now: now)) }
            }.value
            guard !Task.isCancelled else { return }
            var batchMap: [String: InboxRowPresentation] = [:]
            batchMap.reserveCapacity(computed.count)
            for (id, presentation) in computed {
                batchMap[id] = presentation
            }
            presentationCache.merge(batchMap) { _, new in new }
            idx = end
            await Task.yield()
        }
    }

    private func startSync() {
        syncTask?.cancel()
        syncTask = Task {
            await refresh()
        }
    }

    private func stopSync() {
        syncTask?.cancel()
        syncTask = nil
        loading = false
    }

    private func refresh() async {
        await loadCached()
        loading = true
        defer { loading = false }
        var errors: [String] = []
        inboxError = nil
        let ids = Set(accounts.map(\.id))
        pages = pages.filter { ids.contains($0.key) }
        for account in accounts {
            guard !Task.isCancelled else { return }
            do {
                try await linked.syncInboxProgressively(account, batchSize: 25) { batch in
                    var existing = pages[account.id] ?? []
                    let incomingIDs = Set(batch.map(\.id))
                    existing.removeAll { incomingIDs.contains($0.id) }
                    existing.append(contentsOf: batch)
                    existing.sort { ($0.received ?? .distantPast) > ($1.received ?? .distantPast) }
                    pages[account.id] = existing
                    // NCH-01: the first pass seeds silently; later passes
                    // announce genuinely new unread mail on the notch surface.
                    let fresh = batch.filter { linked.isUnread($0) && !seenMessageIDs.contains($0.id) }
                    if doneInitialSync {
                        for envelope in fresh {
                            notch.announce(envelope: envelope, account: account, notchEnabled: appSettings.notifications.notchSurfaceEnabled)
                        }
                    }
                    seenMessageIDs.formUnion(batch.map(\.id))
                    scheduleLoadCached()
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errors.append(account.address + " — " + error.localizedDescription)
            }
        }
        await loadCached()
        inboxError = errors.isEmpty ? nil : errors.joined(separator: "\n")
        // NCH-01: the first completed pass seeds the seen-set silently.
        doneInitialSync = true
    }
}

// MARK: - Isolated Email Viewer Pane

private struct SelectedEmailViewerPane: View {
    let baseMessage: InboxEnvelope?
    let accounts: [MailIdentity]
    @Binding var selection: String?
    @Binding var texts: [String: String]
    @Binding var senders: [String: String]
    @Binding var sending: Set<String>
    let onArchive: (InboxEnvelope) -> Void
    let onTrash: (InboxEnvelope) -> Void
    let onSnooze: (InboxEnvelope, Date?) -> Void
    let onEnvelopeLoaded: (InboxEnvelope) -> Void

    @Environment(ComposeStore.self) private var store
    @Environment(LinkedAccounts.self) private var linked
    @Environment(IdentityStore.self) private var identities
    @Environment(\.openWindow) private var openWindow

    @State private var selectedFullEnvelope: InboxEnvelope?
    @State private var loadingFullMessageID: String?
    @State private var fullMessageError: String?
    @State private var fullMessageRetryID = UUID()
    @State private var replyStatus: [String: String] = [:]
    @State private var threadCacheBox = ThreadCacheBox()
    @State private var threadSiblings: [InboxEnvelope] = []
    @State private var threadSiblingsAnchorID: String?

    @MainActor
    private final class ThreadCacheBox {
        var entry: (id: String, signature: Int, thread: EmailThread)?
    }

    var body: some View {
        Group {
            if let baseMessage {
                let message = (selectedFullEnvelope?.id == baseMessage.id ? selectedFullEnvelope : nil) ?? baseMessage
                let sourceAccount = accounts.first { $0.id == message.accountID } ?? accounts.first
                let accountTint = sourceAccount?.setup.map { Color(accountRGB: $0.color) } ?? sourceAccount?.provider.tint ?? .accentColor
                let thread = resolvedThread(for: message, account: sourceAccount, siblings: threadSiblingsAnchorID == message.id ? threadSiblings : [])
                // ACC-04: alias identities become their own From entries, and
                // the default selection is the identity matching the reply
                // recipients (falling back to the account default).
                let aliasOptions = sourceAccount.map { account in
                    identities.identitiesByAccount[account.id]?.map { identity in
                        SenderOption(identity: identity, account: account)
                    } ?? []
                } ?? []
                let resolvedOptions = linked.accounts.map(SenderOption.init(account:)) + aliasOptions
                let defaultSenderID = senders[message.id]
                    ?? identities.resolvedReplyIdentity(accountID: message.accountID, to: MIMEParser.parseParticipantList(message.replyAddress).map(\.address)).map(\.id)
                    ?? message.accountID

                EmailViewer(
                    thread: thread,
                    accountColor: accountTint,
                    senderOptions: resolvedOptions,
                    replyRecipient: message.replyAddress,
                    replyBusy: sending.contains(message.id),
                    replyStatus: replyStatus[message.id],
                    draft: Binding(get: { texts[message.id] ?? "" }, set: {
                        texts[message.id] = $0
                        replyStatus[message.id] = nil
                    }),
                    sender: Binding(get: { defaultSenderID },
                                    set: { senders[message.id] = $0 }),
                    onSendReply: { sendReply(message) },
                    onExpandReply: { expand(message) },
                    onForward: { expand(message, forward: true) },
                    isUnread: linked.isUnread(message),
                    flagged: linked.isFlagged(message),
                    isToReply: linked.replyQueue.contains(message.id),
                    snoozedUntil: linked.snoozedUntil[message.id],
                    onToggleFlag: {
                        linked.setFlagged(message.id, flagged: !linked.isFlagged(message))
                    },
                    onToggleUnread: {
                        linked.setUnread(message.id, unread: !linked.isUnread(message))
                    },
                    onToggleToReply: {
                        linked.markForReply(message.id, marked: !linked.replyQueue.contains(message.id))
                    },
                    onArchive: { onArchive(message) },
                    onTrash: { onTrash(message) },
                    onSnooze: { date in onSnooze(message, date) },
                    onOneClickUnsubscribe: { url in
                        try await linked.performOneClickUnsubscribe(url)
                        let senderAddr = MIMEParser.parseParticipantList(message.sender).first?.address ?? message.replyAddress
                        await linked.localStore.markSenderUnsubscribed(email: senderAddr, accountID: message.accountID)
                    },
                    onMailtoUnsubscribe: { url in
                        openUnsubscribeCompose(url: url, fromAccountID: message.accountID)
                        let senderAddr = MIMEParser.parseParticipantList(message.sender).first?.address ?? message.replyAddress
                        Task {
                            await linked.localStore.markSenderUnsubscribed(email: senderAddr, accountID: message.accountID)
                        }
                    },
                    // RCP-03: the action appears only when the sender asked
                    // for a read receipt (Disposition-Notification-To header).
                    onSendReadReceipt: makeReadReceiptAction(for: message),
                    onClose: { selection = nil }
                )
                .id(message.id)
                .task(id: message.id) {
                    // Real threading (RD-01): fetch the message's thread siblings
                    // so the viewer renders the full conversation. Empty result
                    // means the DB lookup failed or found nothing — keep the
                    // single-message thread.
                    let siblings = await linked.localStore.loadThreadEnvelopes(containingMessageID: message.id)
                    guard !siblings.isEmpty else { return }
                    threadSiblings = siblings
                    threadSiblingsAnchorID = message.id
                }
                .overlay(alignment: .top) {
                    if loadingFullMessageID == message.id {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Downloading full email…")
                                .font(.caption.weight(.medium))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.top, 12)
                    } else if let fullMessageError, !message.hasFullBody {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(fullMessageError)
                                .font(.caption)
                                .lineLimit(1)
                            Button("Retry") {
                                fullMessageRetryID = UUID()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .glassEffect(.regular, in: Capsule())
                        .padding(.top, 12)
                    }
                }
            } else {
                // UX-06: unified empty state for the reading pane.
                FeatureStateView(.empty(icon: "envelope.open", title: "Select a message", message: nil))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor).opacity(0.45))
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white.opacity(0.14))
                    }
            }
        }
        .task(id: "\(baseMessage?.id ?? "")|\(fullMessageRetryID.uuidString)") {
            await loadSelectedFullMessage()
        }
    }

    private func loadSelectedFullMessage() async {
        guard let base = baseMessage else {
            selectedFullEnvelope = nil
            loadingFullMessageID = nil
            fullMessageError = nil
            return
        }
        let id = base.id
        fullMessageError = nil

        // Pre-warm HTML sanitization & header analysis off the main thread for immediate display.
        if let html = base.htmlBody, !html.isEmpty {
            await Task.detached(priority: .userInitiated) {
                _ = HTMLSanitizer.sanitize(html)
            }.value
            guard !Task.isCancelled, baseMessage?.id == id else { return }
        }

        let hydrated = await linked.localStore.hydratePayloads(for: base)
        guard !Task.isCancelled, baseMessage?.id == id else { return }

        if hydrated.hasFullBody != base.hasFullBody
            || hydrated.inlineImages.count != base.inlineImages.count
            || hydrated.attachments.contains(where: { $0.data != nil }) != base.attachments.contains(where: { $0.data != nil }) {
            if let html = hydrated.htmlBody, !html.isEmpty {
                await Task.detached(priority: .userInitiated) {
                    _ = HTMLSanitizer.sanitize(html)
                }.value
                guard !Task.isCancelled, baseMessage?.id == id else { return }
            }
            selectedFullEnvelope = hydrated
        }

        guard !hydrated.hasFullBody,
              let sourceAccount = accounts.first(where: { $0.id == hydrated.accountID }) ?? accounts.first else {
            loadingFullMessageID = nil
            return
        }

        loadingFullMessageID = id
        do {
            let full = try await linked.fetchFullMessage(for: hydrated, account: sourceAccount)
            guard !Task.isCancelled else { return }
            if let html = full.htmlBody, !html.isEmpty {
                await Task.detached(priority: .userInitiated) {
                    _ = HTMLSanitizer.sanitize(html)
                }.value
            }
            onEnvelopeLoaded(full)
            if baseMessage?.id == id {
                selectedFullEnvelope = full
                loadingFullMessageID = nil
            }
        } catch is CancellationError {
            if baseMessage?.id == id { loadingFullMessageID = nil }
        } catch {
            if baseMessage?.id == id {
                loadingFullMessageID = nil
                fullMessageError = error.localizedDescription
            }
        }
    }

    private func resolvedThread(for envelope: InboxEnvelope, account: MailIdentity?, siblings: [InboxEnvelope]) -> EmailThread {
        var hasher = Hasher()
        hasher.combine(envelope.id)
        hasher.combine(envelope.hasFullBody)
        hasher.combine(envelope.htmlBody?.count ?? 0)
        hasher.combine(envelope.body?.count ?? 0)
        hasher.combine(envelope.inlineImages.count)
        hasher.combine(envelope.attachments.count)
        hasher.combine(envelope.unread)
        hasher.combine(account?.id)
        // Sibling identity + freshness: any body/download change in the
        // conversation invalidates the cached thread.
        hasher.combine(siblings.map { "\($0.id):\($0.hasFullBody):\($0.body?.count ?? 0):\($0.htmlBody?.count ?? 0)" })
        let signature = hasher.finalize()
        if let cached = threadCacheBox.entry, cached.id == envelope.id && cached.signature == signature {
            return cached.thread
        }
        let thread = emailThread(from: envelope, account: account, siblings: siblings)
        threadCacheBox.entry = (envelope.id, signature, thread)
        return thread
    }

    private func emailThread(from envelope: InboxEnvelope, account: MailIdentity?, siblings: [InboxEnvelope] = []) -> EmailThread {
        let senderParticipant = MIMEParser.parseParticipantList(envelope.sender).first
            ?? EmailParticipant(name: envelope.sender, address: envelope.replyAddress)
        let fallbackTo = account.map { [EmailParticipant(name: $0.name, address: $0.address)] } ?? []
        let toParticipants = envelope.toAddresses.isEmpty
            ? fallbackTo
            : MIMEParser.parseParticipantList(envelope.toAddresses)
        let ccParticipants = MIMEParser.parseParticipantList(envelope.ccAddresses)
        let timeString = envelope.received?.formatted(date: .abbreviated, time: .shortened) ?? ""
        let defaultHeaders = [
            HeaderField(name: "From", value: envelope.sender),
            HeaderField(name: "To", value: toParticipants.map(\.formatted).joined(separator: ", ")),
            HeaderField(name: "Subject", value: envelope.subject)
        ]
        let message = EmailMessage(
            id: envelope.id,
            sender: senderParticipant,
            to: toParticipants,
            cc: ccParticipants,
            replyTo: MIMEParser.parseParticipantList(envelope.replyAddress),
            subject: envelope.subject,
            sentAt: envelope.received,
            formattedTime: timeString,
            isUnread: envelope.unread,
            textBody: envelope.body ?? envelope.snippet,
            htmlBody: envelope.htmlBody,
            inlineImages: envelope.inlineImages,
            attachments: envelope.attachments,
            rawHeaders: envelope.rawHeaders.isEmpty ? defaultHeaders : envelope.rawHeaders
        )
        // Siblings arrive oldest-first from the DB; the selected (often
        // hydrated) message takes its chronological place among them.
        let siblingMessages = siblings.compactMap { sibling -> EmailMessage? in
            guard sibling.id != envelope.id else { return nil }
            let siblingSender = MIMEParser.parseParticipantList(sibling.sender).first
                ?? EmailParticipant(name: sibling.sender, address: sibling.replyAddress)
            let siblingTo = sibling.toAddresses.isEmpty
                ? fallbackTo
                : MIMEParser.parseParticipantList(sibling.toAddresses)
            return EmailMessage(
                id: sibling.id,
                sender: siblingSender,
                to: siblingTo,
                cc: MIMEParser.parseParticipantList(sibling.ccAddresses),
                replyTo: MIMEParser.parseParticipantList(sibling.replyAddress),
                subject: sibling.subject,
                sentAt: sibling.received,
                formattedTime: sibling.received?.formatted(date: .abbreviated, time: .shortened) ?? "",
                isUnread: sibling.unread,
                textBody: sibling.body ?? sibling.snippet,
                htmlBody: sibling.htmlBody,
                inlineImages: sibling.inlineImages,
                attachments: sibling.attachments,
                rawHeaders: sibling.rawHeaders
            )
        }
        let allMessages = (siblingMessages + [message]).sorted { ($0.sentAt ?? .distantPast) < ($1.sentAt ?? .distantPast) }
        return EmailThread(
            id: siblings.isEmpty ? envelope.id : siblings.first?.id ?? envelope.id,
            accountName: account?.name ?? "Mailbox",
            accountColorRGB: account?.setup?.color,
            subject: envelope.subject,
            primarySender: senderParticipant,
            messages: allMessages,
            isNewsletterLike: envelope.subscription
        )
    }

    /// RCP-03: the reader's "Send Read Receipt" action — present only when
    /// the message's headers asked for one; nil otherwise. Sends the MDN and
    /// reports the outcome in the viewer's status line.
    private func makeReadReceiptAction(for message: InboxEnvelope) -> (() async -> Void)? {
        guard ReadReceiptHeaders.requestedReplyAddress(in: message.rawHeaders) != nil else { return nil }
        return {
            Task {
                do {
                    try await linked.sendReadReceipt(for: message, from: message.accountID)
                    await MainActor.run { replyStatus[message.id] = "Read receipt sent" }
                } catch {
                    await MainActor.run { replyStatus[message.id] = "Could not send read receipt: \(error.localizedDescription)" }
                }
            }
        }
    }

    private func openUnsubscribeCompose(url: URL, fromAccountID: String) {
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let to = comps?.path ?? ""
        let subject = comps?.queryItems?.first(where: { $0.name.lowercased() == "subject" })?.value ?? "Unsubscribe"
        let body = comps?.queryItems?.first(where: { $0.name.lowercased() == "body" })?.value ?? "Please unsubscribe me from this mailing list."
        if let id = store.newMessage(account: fromAccountID, subject: subject, to: to, body: body) {
            openWindow(id: "compose", value: id)
        }
    }

    private func draft(for message: InboxEnvelope, forward: Bool) -> MailDraft {
        var draft = MailDraft()
        // Resolve the picked sender to its owning account and address: the
        // send path looks up an account by draft.account and treats a
        // differing draft.from as the alias override (ACC-04).
        let picked = replySenderOptions(for: message).first { $0.id == (senders[message.id] ?? message.accountID) }
        draft.account = picked?.accountID ?? message.accountID
        draft.from = picked?.address ?? ""
        draft.kind = forward ? .forward : .reply
        draft.to = forward ? "" : message.replyAddress
        let prefix = forward ? "Fwd:" : "Re:"
        draft.subject = message.subject.lowercased().hasPrefix(prefix.lowercased()) ? message.subject : prefix + " " + message.subject
        let attribution = forward ? "Forwarded message\nFrom: " + message.sender + "\nSubject: " + message.subject : message.sender + " wrote:"
        let text = forward ? "" : texts[message.id] ?? ""
        draft.body = AttributedString(text + "\n\n" + attribution + "\n\n" + (message.body ?? message.snippet))
        return draft
    }

    private func expand(_ message: InboxEnvelope, forward: Bool = false) {
        let draft = draft(for: message, forward: forward)
        do {
            try store.save(draft)
            if !forward { texts[message.id] = nil }
            openWindow(id: "compose", value: draft.id)
        } catch { replyStatus[message.id] = error.localizedDescription }
    }

    /// From options for a reply: all linked accounts plus the message
    /// account's alias identities (ACC-04).
    private func replySenderOptions(for message: InboxEnvelope) -> [SenderOption] {
        let aliasOptions = identities.identitiesByAccount[message.accountID]?.compactMap { identity -> SenderOption? in
            guard let account = linked.accounts.first(where: { $0.id == message.accountID }) else { return nil }
            return SenderOption(identity: identity, account: account)
        } ?? []
        return linked.accounts.map(SenderOption.init(account:)) + aliasOptions
    }

    private func sendReply(_ message: InboxEnvelope) {
        guard !sending.contains(message.id) else { return }
        let draft = draft(for: message, forward: false)
        if let error = draft.recipientError { replyStatus[message.id] = error; return }
        sending.insert(message.id)
        replyStatus[message.id] = nil
        Task {
            defer { sending.remove(message.id) }
            // R1: route through the durable outbox like every other send —
            // the undo window applies and a failure stays retryable.
            await linked.enqueueSend(draft)
            texts[message.id] = nil
            linked.markForReply(message.id, marked: false)
            replyStatus[message.id] = "Reply queued from " + (linked.accounts.first { $0.id == draft.account }?.address ?? draft.account)
        }
    }
}

// MARK: - Progressive Sync Button & Popover

private struct InboxSyncControlButton: View {
    let accounts: [MailIdentity]
    @Binding var showPopover: Bool
    let onSync: () -> Void
    let onStop: () -> Void
    @Environment(LinkedAccounts.self) private var linked

    var body: some View {
        SyncProgressButton(
            accounts: accounts,
            syncStates: linked.syncStates,
            summary: linked.syncSummary(for: accounts.map(\.id)),
            showPopover: $showPopover,
            onSync: onSync,
            onStop: onStop
        )
    }
}

private struct InboxSyncProgressBar: View {
    let accountIDs: [String]
    @Environment(LinkedAccounts.self) private var linked

    var body: some View {
        let summary = linked.syncSummary(for: accountIDs)
        if summary.isSyncing && summary.total > 0 {
            ProgressView(value: Double(summary.downloaded), total: Double(summary.total))
                .progressViewStyle(.linear)
                .tint(.accentColor)
        }
    }
}

private struct SyncProgressButton: View {
    let accounts: [MailIdentity]
    let syncStates: [String: AccountSyncState]
    let summary: (downloaded: Int, remaining: Int, total: Int, isSyncing: Bool, isCounting: Bool)
    @Binding var showPopover: Bool
    let onSync: () -> Void
    let onStop: () -> Void

    private var fraction: Double {
        guard summary.total > 0 else { return 0 }
        return min(1.0, Double(summary.downloaded) / Double(summary.total))
    }

    var body: some View {
        Button {
            if summary.isSyncing {
                showPopover.toggle()
            } else {
                onSync()
            }
        } label: {
            if summary.isCounting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text("Counting…")
                        .font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
            } else if summary.isSyncing {
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .stroke(Color.primary.opacity(0.18), lineWidth: 2)
                        Circle()
                            .trim(from: 0, to: fraction)
                            .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .frame(width: 14, height: 14)

                    Text("\(summary.downloaded)/\(summary.total) · \(summary.remaining) left")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
            } else if summary.total > 0 && summary.remaining > 0 {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2.weight(.semibold))
                    Text("\(summary.downloaded)/\(summary.total) · \(summary.remaining) left")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
            } else {
                Image(systemName: "arrow.clockwise")
                    .frame(width: 26, height: 26)
            }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(summary.isSyncing || (summary.total > 0 && summary.remaining > 0) ? .capsule : .circle)
        .help(helpDescription)
        .popover(isPresented: $showPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("Inbox Sync Progress", systemImage: "arrow.triangle.2.circlepath")
                        .font(.headline)
                    Spacer()
                    if summary.isSyncing {
                        Button("Stop") {
                            onStop()
                            showPopover = false
                        }
                        .controlSize(.small)
                    } else {
                        Button("Sync") {
                            showPopover = false
                            onSync()
                        }
                        .controlSize(.small)
                    }
                }

                Divider()

                ForEach(accounts) { account in
                    let state = syncStates[account.id] ?? AccountSyncState()
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(account.address)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Spacer()
                            switch state.phase {
                            case .counting:
                                Text("Counting…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            case .downloading:
                                Text("\(state.downloadedCount) downloaded · \(state.remainingCount) left")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            case .completed:
                                Text("\(state.downloadedCount) / \(state.totalCount) synced")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.green)
                            case .failed(let reason):
                                Text(reason)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .lineLimit(1)
                            case .idle:
                                Text(state.totalCount > 0 ? "\(state.downloadedCount)/\(state.totalCount) · \(state.remainingCount) left" : "Idle")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if state.totalCount > 0 {
                            ProgressView(value: Double(state.downloadedCount), total: Double(state.totalCount))
                                .progressViewStyle(.linear)
                        }
                    }
                }
            }
            .padding(16)
            .frame(width: 340)
        }
    }

    private var helpDescription: String {
        if summary.isSyncing {
            return "Downloaded \(summary.downloaded) of \(summary.total) (\(summary.remaining) left). Click for details."
        }
        if summary.total > 0 {
            return "Synced \(summary.downloaded) of \(summary.total) messages. Click to refresh."
        }
        return "Refresh inbox"
    }
}
