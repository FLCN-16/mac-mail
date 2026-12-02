import MailCore
import MailStorage
import SwiftUI

/// Central settings screen (Phase 2.1, ACC-09 + UX-03).
///
/// Native `TabView` panes inside the system Settings scene — the system
/// supplies the glass chrome; no bespoke backgrounds. A search field filters
/// rows across every pane (UX-03).
struct SettingsScreen: View {
    @Environment(LinkedAccounts.self) private var linked
    @Environment(LocalMailStore.self) private var store
    @Environment(AppSettingsStore.self) private var settings
    @Environment(IdentityStore.self) private var identities

    @State private var query = ""
    @State private var selectedPane: Pane = .accounts

    enum Pane: String, CaseIterable, Identifiable {
        case accounts, viewing, composing, signatures, templates, aliases, smartTabs, rules, agentGovernance, appearance, shortcuts, privacy
        var id: Self { self }

        var title: String {
            switch self {
            case .accounts: "Accounts"
            case .viewing: "Viewing"
            case .composing: "Composing"
            case .signatures: "Signatures"
            case .templates: "Templates"
            case .aliases: "Aliases"
            case .smartTabs: "Smart Tabs"
            case .rules: "Rules"
            case .agentGovernance: "Agents"
            case .appearance: "Appearance"
            case .shortcuts: "Shortcuts"
            case .privacy: "Privacy"
            }
        }

        var systemImage: String {
            switch self {
            case .accounts: "envelopes"
            case .viewing: "eye"
            case .composing: "pencil.and.list.clipboard"
            case .signatures: "signature"
            case .templates: "doc.text"
            case .aliases: "person.crop.square.badge.at"
            case .smartTabs: "rectangle.inset.filled.badge.record"
            case .rules: "wand.and.stars"
            case .agentGovernance: "app.badge.checkmark"
            case .appearance: "paintbrush"
            case .shortcuts: "keyboard"
            case .privacy: "hand.raised"
            }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { selectedPane }, set: { selectedPane = $0 })) {
                ForEach(visiblePanes) { pane in
                    Label(pane.title, systemImage: pane.systemImage).tag(pane)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            detail
        }
        .searchable(text: $query, prompt: "Search settings")
        .task { await settings.load() }
    }

    private var visiblePanes: [Pane] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return Pane.allCases }
        return Pane.allCases.filter { pane in
            pane.title.localizedCaseInsensitiveContains(query) || paneMatchesContent(pane)
        }
    }

    private func paneMatchesContent(_ pane: Pane) -> Bool {
        switch pane {
        case .accounts: return linked.accounts.contains { matches($0.address) || matches($0.name) }
        case .viewing: return matches("viewer") || matches("remote images") || matches("plain text")
        case .composing: return matches("undo send") || matches("delay")
        case .signatures: return identities.signatures.contains { matches($0.name) || matches($0.plainBody) }
        case .templates: return identities.templates.contains { matches($0.name) || matches($0.bodyTemplate) }
        case .aliases:
            return identities.identitiesByAccount.values.flatMap { $0 }.contains { matches($0.address) || matches($0.displayName) }
        case .smartTabs: return matches("smart tabs") || matches("tabs") || matches("filter")
        case .rules: return matches("rules") || matches("automation") || matches("flag") || matches("organize")
        case .agentGovernance: return matches("agent") || matches("grant") || matches("approval") || matches("mcp") || matches("activity")
        case .appearance: return matches("appearance") || matches("density")
        case .shortcuts: return matches("shortcut") || matches("keyboard") || matches("preset")
        case .privacy: return matches("privacy") || matches("outbound") || matches("dashboard") || matches("remote content") || matches("suspicious")
        }
    }

    private func matches(_ text: String) -> Bool {
        text.localizedCaseInsensitiveContains(query.trimmingCharacters(in: .whitespaces))
    }

    @ViewBuilder
    private var detail: some View {
        switch selectedPane {
        case .accounts: AccountsDiagnosticsPane(query: query)
        case .viewing: ViewingPane()
        case .composing: ComposingPane()
        case .signatures: SignaturesPane()
        case .templates: TemplatesPane()
        case .aliases: AliasesPane()
        case .smartTabs: SmartTabsPane()
        case .rules: RulesSettingsView()
        case .agentGovernance: AgentGovernanceView()
        case .appearance: AppearancePane()
        case .shortcuts: ShortcutsPane()
        case .privacy: PrivacyPane()
        }
    }
}

// MARK: - Accounts & diagnostics (ACC-09)

private struct AccountsDiagnosticsPane: View {
    @Environment(LinkedAccounts.self) private var linked
    @Environment(LocalMailStore.self) private var store
    let query: String

    var body: some View {
        List {
            ForEach(linked.accounts) { account in
                let state = linked.syncStates[account.id] ?? AccountSyncState()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Circle().fill(Color(rgbaHex: account.setup?.color))
                            .frame(width: 10, height: 10)
                        Text(account.address).font(.headline)
                        Spacer()
                        Text(account.provider.title).font(.caption).foregroundStyle(.secondary)
                    }
                    LabeledContent("Provider", value: account.provider.title)
                    LabeledContent("Sync status", value: String(describing: state.phase).capitalized)
                    LabeledContent("Pending server changes", value: "\(state.pendingServerMutations)")
                    if let error = state.lastMutationError {
                        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.yellow)
                    }
                    if let error = linked.syncStates[account.id]?.lastMutationError {
                        Text(error).font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Re-sync & Reauthorize") {
                            Task { await linked.propagatePendingMutations(for: account.id) }
                        }
                        .buttonStyle(.glass)
                        Spacer()
                        Button("Remove Account", role: .destructive) {
                            linked.unlink(account)
                        }
                        .buttonStyle(.glass)
                    }
                    .padding(.top, 2)
                }
                .padding(.vertical, 4)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Simple panes

// MARK: - Signatures, Templates & Aliases panes (2.4)

private struct SignaturesPane: View {
    @Environment(IdentityStore.self) private var identities
    @State private var draftName = ""
    @State private var draftBody = ""

    var body: some View {
        Form {
            Section("Your signatures") {
                ForEach(identities.signatures) { signature in
                    VStack(alignment: .leading) {
                        Text(signature.name).font(.headline)
                        Text(signature.plainBody).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { identities.deleteSignature(signature) }
                    }
                }
            }
            Section("New signature") {
                TextField("Name", text: $draftName)
                TextField("Text ({{date}}, {{recipient}} variables supported)", text: $draftBody)
                Button("Add Signature") {
                    identities.upsertSignature(SignatureRecord(name: draftName, htmlBody: "", plainBody: draftBody))
                    draftName = ""
                    draftBody = ""
                }
                .buttonStyle(.glassProminent)
                .disabled(draftName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .formStyle(.grouped)
    }
}

private struct TemplatesPane: View {
    @Environment(IdentityStore.self) private var identities
    @State private var draftName = ""
    @State private var draftSubject = ""
    @State private var draftBody = ""

    var body: some View {
        Form {
            Section("Your templates") {
                ForEach(identities.templates) { template in
                    VStack(alignment: .leading) {
                        Text(template.name).font(.headline)
                        Text(template.subjectTemplate).font(.caption).foregroundStyle(.secondary)
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { identities.deleteTemplate(template) }
                    }
                }
            }
            Section("New template ({{date}}, {{time}}, {{recipient}}, {{sender}}, {{subject}})") {
                TextField("Name", text: $draftName)
                TextField("Subject", text: $draftSubject)
                TextField("Body", text: $draftBody, axis: .vertical)
                Button("Add Template") {
                    identities.upsertTemplate(TemplateRecord(name: draftName, subjectTemplate: draftSubject, bodyTemplate: draftBody))
                    draftName = ""
                    draftSubject = ""
                    draftBody = ""
                }
                .buttonStyle(.glassProminent)
                .disabled(draftName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .formStyle(.grouped)
    }
}

private struct AliasesPane: View {
    @Environment(LinkedAccounts.self) private var linked
    @Environment(IdentityStore.self) private var identities
    @State private var selectedAccount = ""
    @State private var address = ""
    @State private var displayName = ""

    var body: some View {
        Form {
            ForEach(linked.accounts) { account in
                Section(account.address) {
                    ForEach(identities.identitiesByAccount[account.id] ?? []) { identity in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(identity.address)
                                if !identity.displayName.isEmpty {
                                    Text(identity.displayName).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if identity.isDefault {
                                Text("Default").font(.caption).foregroundStyle(.teal)
                            } else {
                                Button("Make Default") { identities.setDefault(identity) }
                                    .buttonStyle(.glass)
                            }
                            Button("Remove", role: .destructive) { identities.deleteAlias(identity) }
                        }
                    }
                }
            }
            Section("New alias") {
                Picker("Account", selection: $selectedAccount) {
                    ForEach(linked.accounts) { account in
                        Text(account.address).tag(account.id)
                    }
                }
                TextField("Address", text: $address)
                TextField("Display name", text: $displayName)
                Button("Add Alias") {
                    identities.addAlias(accountID: selectedAccount, address: address, displayName: displayName)
                    address = ""
                    displayName = ""
                }
                .buttonStyle(.glassProminent)
                .disabled(selectedAccount.isEmpty || !address.contains("@"))
            }
        }
        .formStyle(.grouped)
        .onAppear {
            if selectedAccount.isEmpty { selectedAccount = linked.accounts.first?.id ?? "" }
        }
    }
}

private struct ViewingPane: View {
    @Environment(EmailViewerPreferencesStore.self) private var viewerPreferences

    var body: some View {
        @Bindable var prefs = viewerPreferences
        Form {
            Picker("Default message view", selection: $prefs.configuration.defaultMode) {
                ForEach(EmailViewMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Picker("Remote images", selection: $prefs.configuration.remoteImagePolicy) {
                ForEach(RemoteImagePolicy.allCases) { policy in
                    Text(policy.title).tag(policy)
                }
            }
            Toggle("Prefer plain text", isOn: $prefs.configuration.preferPlainText)
            Toggle("Collapse quoted history", isOn: $prefs.configuration.collapseQuotedHistory)
            Toggle("Load avatars from message headers", isOn: $prefs.configuration.loadHeaderAvatars)
        }
        .formStyle(.grouped)
    }
}

private struct ComposingPane: View {
    @Environment(AppSettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Picker("Undo-send delay", selection: Binding(
                get: { settings.general.undoSendDelaySeconds },
                set: { settings.setGeneral(settings.general.withUndoSendDelay($0)) }
            )) {
                Text("Off").tag(0.0)
                Text("5 seconds").tag(5.0)
                Text("10 seconds").tag(10.0)
                Text("30 seconds").tag(30.0)
            }
            Toggle("Check for new mail automatically", isOn: Binding(
                get: { settings.general.autoCheckForNewMail },
                set: { settings.setGeneral(settings.general.withAutoCheck($0)) }
            ))
        }
        .formStyle(.grouped)
    }
}

private struct AppearancePane: View {
    @Environment(AppSettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Picker("Mode", selection: Binding(
                get: { settings.appearance.mode },
                set: { settings.setAppearance(settings.appearance.withMode($0)) }
            )) {
                ForEach(AppPreferenceKey.AppearanceSettings.Mode.allCases, id: \.self) { mode in
                    Text(mode.rawValue.capitalized).tag(mode)
                }
            }
            Toggle("Compact list density", isOn: Binding(
                get: { settings.appearance.densityCompact },
                set: { settings.setAppearance(settings.appearance.withDensity(compact: $0)) }
            ))
        }
        .formStyle(.grouped)
    }
}

private struct PrivacyPane: View {
    @Environment(AppSettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Toggle("Block remote content by default", isOn: Binding(
                get: { settings.privacy.blockRemoteContentByDefault },
                set: { settings.setPrivacy(settings.privacy.withBlockRemote($0)) }
            ))
            Toggle("Warn about suspicious links", isOn: Binding(
                get: { settings.privacy.warnOnSuspiciousLinks },
                set: { settings.setPrivacy(settings.privacy.withSuspiciousWarnings($0)) }
            ))
            Toggle("Show outbound-data paths in the viewer", isOn: Binding(
                get: { settings.privacy.showOutboundPathsDashboard },
                set: { settings.setPrivacy(settings.privacy.withOutboundDashboard($0)) }
            ))
            // SEC-09: every category of outbound request in one place.
            Section("Outbound data paths") {
                PrivacyDashboardView()
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Keyboard shortcut presets (UX-02)

private struct ShortcutsPane: View {
    @Environment(AppSettingsStore.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Form {
            Picker("Preset", selection: Binding(
                get: { settings.general.shortcutPreset ?? KeyboardShortcutPreset.default().rawValue },
                set: { settings.setGeneral(settings.general.withShortcutPreset($0)) }
            )) {
                ForEach(KeyboardShortcutPreset.allCases, id: \.self) { preset in
                    Text(preset.displayName).tag(preset.rawValue)
                }
            }
            Section("Bindings") {
                ForEach(currentPreset.bindings) { binding in
                    LabeledContent(binding.action.label, value: binding.displayKeys)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var currentPreset: KeyboardShortcutPreset {
        KeyboardShortcutPreset(rawValue: settings.general.shortcutPreset ?? "") ?? .default()
    }
}

// MARK: - Smart tabs (INB-03)

/// User-defined inbox tabs backed by `InboxTabRecord`. A tab's predicate is a
/// search-operator string the existing `MailSearchQuery.parse` understands
/// (e.g. `from:acme.co has:attachment`), so tabs reuse the FTS pipeline.
private struct SmartTabsPane: View {
    @Environment(LinkedAccounts.self) private var linked

    @State private var tabs: [InboxTabRecord] = []
    @State private var newName = ""
    @State private var newPredicate = ""
    @State private var lastError: String?

    var body: some View {
        Form {
            Section("Your tabs") {
                if tabs.isEmpty {
                    Text("No custom tabs yet. Add one to filter your inbox with a saved search.")
                        .foregroundStyle(.secondary)
                }
                ForEach(tabs) { tab in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tab.name)
                            Text(tab.queryPredicate ?? "")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("Enabled", isOn: Binding(
                            get: { tab.enabled },
                            set: { enabled in save(tab.withEnabled(enabled)) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        if !tab.isSystem {
                            Button(role: .destructive) {
                                delete(tab)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("Delete tab")
                        }
                    }
                }
            }

            Section("Add a tab") {
                TextField("Name", text: $newName)
                TextField("Filter (e.g. from:acme.co has:attachment)", text: $newPredicate)
                Button("Add Tab") {
                    save(InboxTabRecord(name: newName.trimmingCharacters(in: .whitespaces), slug: slugify(newName), queryPredicate: newPredicate.trimmingCharacters(in: .whitespaces)))
                    newName = ""
                    newPredicate = ""
                }
                .buttonStyle(.glassProminent)
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            if let lastError {
                Text(lastError).foregroundStyle(.red).font(.caption)
            }
        }
        .formStyle(.grouped)
        .task { await load() }
    }

    private func load() async {
        guard let db = linked.localStore.database else { return }
        do {
            tabs = try await db.fetchInboxTabs(enabledOnly: false)
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func save(_ tab: InboxTabRecord) {
        guard let db = linked.localStore.database else { return }
        Task {
            do {
                try await db.upsertInboxTab(tab)
                lastError = nil
                await load()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func delete(_ tab: InboxTabRecord) {
        guard let db = linked.localStore.database else { return }
        Task {
            do {
                try await db.deleteInboxTab(id: tab.id)
                lastError = nil
                await load()
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    private func slugify(_ name: String) -> String {
        let lowered = name.lowercased()
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
        return String(lowered.unicodeScalars.filter { allowed.contains($0) }.prefix(32)).isEmpty
            ? "tab-\(Int(Date().timeIntervalSince1970))"
            : String(lowered.unicodeScalars.filter { allowed.contains($0) }.prefix(32))
    }
}

// MARK: - Editing helpers on preference structs (keeps bindings typed)

extension AppPreferenceKey.GeneralSettings {
    func withUndoSendDelay(_ seconds: Double) -> Self { var copy = self; copy.undoSendDelaySeconds = seconds; return copy }
    func withAutoCheck(_ value: Bool) -> Self { var copy = self; copy.autoCheckForNewMail = value; return copy }
    func withShortcutPreset(_ rawValue: String?) -> Self { var copy = self; copy.shortcutPreset = rawValue; return copy }
}

extension AppPreferenceKey.AppearanceSettings {
    func withMode(_ mode: AppPreferenceKey.AppearanceSettings.Mode) -> Self { var copy = self; copy.mode = mode; return copy }
    func withDensity(compact: Bool) -> Self { var copy = self; copy.densityCompact = compact; return copy }
}

extension AppPreferenceKey.PrivacySettings {
    func withBlockRemote(_ value: Bool) -> Self { var copy = self; copy.blockRemoteContentByDefault = value; return copy }
    func withSuspiciousWarnings(_ value: Bool) -> Self { var copy = self; copy.warnOnSuspiciousLinks = value; return copy }
    func withOutboundDashboard(_ value: Bool) -> Self { var copy = self; copy.showOutboundPathsDashboard = value; return copy }
}

private extension Color {
    init(rgbaHex: Int?) {
        self.init(.sRGB, red: Double((rgbaHex ?? 0x4285F4) >> 16 & 0xFF) / 255,
                  green: Double((rgbaHex ?? 0x4285F4) >> 8 & 0xFF) / 255,
                  blue: Double((rgbaHex ?? 0x4285F4) & 0xFF) / 255)
    }
}
