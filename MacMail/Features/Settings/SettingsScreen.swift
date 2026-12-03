import AppKit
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
        case accounts, ai, viewing, composing, signatures, templates, aliases, smartTabs, rules, agentGovernance, appearance, shortcuts, privacy
        var id: Self { self }

        var title: String {
            switch self {
            case .accounts: "Accounts"
            case .ai: "AI"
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
            case .ai: "sparkles"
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
        case .ai: return matches("AI") || matches("assistant") || matches("model") || matches("provider") || matches("consent")
        case .viewing: return matches("viewer") || matches("remote images") || matches("plain text")
        case .composing: return matches("undo send") || matches("delay") || matches("notch") || matches("new mail") || matches("quick actions")
        case .signatures: return identities.signatures.contains { matches($0.name) || matches($0.plainBody) }
        case .templates: return identities.templates.contains { matches($0.name) || matches($0.bodyTemplate) }
        case .aliases:
            return identities.identitiesByAccount.values.flatMap { $0 }.contains { matches($0.address) || matches($0.displayName) }
        case .smartTabs: return matches("smart tabs") || matches("tabs") || matches("filter")
        case .rules: return matches("rules") || matches("automation") || matches("flag") || matches("organize")
        case .agentGovernance: return matches("agent") || matches("grant") || matches("approval") || matches("mcp") || matches("activity")
        case .appearance: return matches("appearance") || matches("density")
        case .shortcuts: return matches("shortcut") || matches("keyboard") || matches("preset")
        case .privacy: return matches("privacy") || matches("outbound") || matches("dashboard") || matches("remote content") || matches("suspicious") || matches("read receipt") || matches("disposition")
        }
    }

    private func matches(_ text: String) -> Bool {
        text.localizedCaseInsensitiveContains(query.trimmingCharacters(in: .whitespaces))
    }

    @ViewBuilder
    private var detail: some View {
        switch selectedPane {
        case .accounts: AccountsDiagnosticsPane(query: query)
        case .ai: AIPane()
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

// MARK: - Accounts & diagnostics (ACC-09, R1)

private struct AccountsDiagnosticsPane: View {
    @Environment(LinkedAccounts.self) private var linked
    @Environment(LocalMailStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let query: String

    @State private var diagnostics: [String: LinkedAccounts.AccountDiagnostic] = [:]
    @State private var testing: Set<String> = []
    @State private var reconnectingAccount: MailIdentity?
    @State private var reconnectPassword = ""
    @State private var reconnectSMTPPassword = ""
    @State private var reconnectError: String?
    @State private var reconnectWork: Task<Void, Never>?
    // Bumped after a client-ID edit so the rows re-read the Keychain.
    @State private var clientIDVersion = 0

    var body: some View {
        List {
            Section("OAuth client IDs") {
                OAuthClientIDRow(
                    title: "Google",
                    help: "Create an OAuth client ID of type “Desktop app” in Google Cloud Console, then add https://accounts.google.com as an authorized redirect via the reversed-client-ID loopback scheme.",
                    keychainKey: OAuthClientIDStore.googleKeychainKey,
                    effective: OAuthClientIDStore.google,
                    placeholder: "1234567890-abc123.apps.googleusercontent.com"
                ) { clientIDVersion += 1 }
                OAuthClientIDRow(
                    title: "Microsoft",
                    help: "Create an app registration in the Microsoft Entra admin center, enable the device-code flow, and paste its public application (client) ID.",
                    keychainKey: OAuthClientIDStore.microsoftKeychainKey,
                    effective: OAuthClientIDStore.microsoft,
                    placeholder: "00000000-0000-0000-0000-000000000000"
                ) { clientIDVersion += 1 }
            }
            Section("Accounts") {
                ForEach(linked.accounts) { account in
                    AccountDiagnosticsRow(
                        account: account,
                        diagnostic: diagnostics[account.id],
                        isTesting: testing.contains(account.id),
                        onTest: { test(account) },
                        onReconnect: { startReconnect(account) }
                    )
                }
            }
            // R2: the onboarding flow is reachable again from here for
            // users who skipped it or want a guided setup for the next
            // account.
            Section("Guided setup") {
                Button("Set up an account with the guided flow…") {
                    openWindow(id: "onboarding")
                }
            }
        }
        .formStyle(.grouped)
        .id(clientIDVersion)
        .sheet(item: $reconnectingAccount) { account in
            PasswordReconnectSheet(
                account: account,
                password: $reconnectPassword,
                smtpPassword: $reconnectSMTPPassword,
                error: reconnectError,
                work: reconnectWork
            ) {
                reconnectWork = Task {
                    do {
                        try await linked.reconnect(account, password: reconnectPassword,
                                                   smtpPassword: reconnectSMTPPassword.isEmpty ? nil : reconnectSMTPPassword)
                        reconnectingAccount = nil
                        reconnectPassword = ""
                        reconnectSMTPPassword = ""
                    } catch {
                        reconnectError = error.localizedDescription
                    }
                    reconnectWork = nil
                }
            } onCancel: {
                reconnectWork?.cancel()
                reconnectingAccount = nil
            }
        }
    }

    private func test(_ account: MailIdentity) {
        guard !testing.contains(account.id) else { return }
        testing.insert(account.id)
        Task {
            let result = await linked.runConnectionTest(account)
            diagnostics[account.id] = result
            testing.remove(account.id)
        }
    }

    /// OAuth accounts relaunch their provider flow directly; password
    /// accounts get the in-place password sheet.
    private func startReconnect(_ account: MailIdentity) {
        reconnectError = nil
        guard account.provider != .outlook && account.provider != .gmail else {
            guard let window = NSApp.keyWindow else {
                reconnectError = "Reopen the settings window to reconnect."
                return
            }
            reconnectWork = Task {
                do {
                    _ = try await linked.reconnect(account, from: window)
                } catch {
                    reconnectError = error.localizedDescription
                }
                reconnectWork = nil
            }
            return
        }
        reconnectPassword = ""
        reconnectSMTPPassword = ""
        reconnectingAccount = account
    }
}

/// One OAuth client ID row: shows whether it is configured, edits the
/// Keychain-stored value in place, clears it back to the build-setting
/// fallback.
private struct OAuthClientIDRow: View {
    let title: String
    let help: String
    let keychainKey: String
    let effective: String
    let placeholder: String
    var onChange: () -> Void = {}

    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if effective.isEmpty {
                    Label("Not configured", systemImage: "exclamationmark.triangle").foregroundStyle(.yellow).font(.caption)
                } else {
                    Label("Configured", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.caption)
                }
            }
            Text(help).font(.caption).foregroundStyle(.secondary)
            if editing {
                SecureField(placeholder, text: $draft)
                HStack {
                    Button("Save") {
                        OAuthClientIDStore.save(draft, keychainKey: keychainKey)
                        editing = false
                        draft = ""
                        onChange()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Cancel") { editing = false; draft = "" }
                    if !OAuthClientIDStore.saved(keychainKey).isEmpty {
                        Spacer()
                        Button("Clear saved value", role: .destructive) {
                            OAuthClientIDStore.clear(keychainKey)
                            editing = false
                            onChange()
                        }
                    }
                }
            } else {
                HStack {
                    Text(effective.isEmpty ? "Uses the build setting (empty in this build)." : "Set in this app or its build settings.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(editing ? "Close" : "Edit") { editing.toggle(); draft = "" }
                }
            }
        }
        .padding(.vertical, 2)
    }
}

private struct AccountDiagnosticsRow: View {
    @Environment(LinkedAccounts.self) private var linked
    let account: MailIdentity
    let diagnostic: LinkedAccounts.AccountDiagnostic?
    let isTesting: Bool
    let onTest: () -> Void
    let onReconnect: () -> Void

    var body: some View {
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
            LabeledContent("Sync status", value: syncStatusDescription(state.phase))
            LabeledContent("Pending server changes", value: "\(state.pendingServerMutations)")
            if let error = state.lastMutationError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.yellow)
            }
            if let diagnostic {
                endpointLine("IMAP", diagnostic.incoming)
                endpointLine("SMTP", diagnostic.outgoing)
            } else {
                LabeledContent("Connection test", value: "Not tested")
            }
            HStack {
                Button(isTesting ? "Testing…" : "Test connection") { onTest() }
                    .disabled(isTesting)
                Button("Reconnect…") { onReconnect() }
                Spacer()
                Button("Remove Account", role: .destructive) { linked.unlink(account) }
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
    }

    private func syncStatusDescription(_ phase: AccountSyncState.Phase) -> String {
        switch phase {
        case .idle: "Idle"
        case .counting: "Counting messages…"
        case .downloading: "Downloading…"
        case .completed: "Up to date"
        case .failed(let reason): "Failed — \(reason)"
        }
    }

    @ViewBuilder private func endpointLine(_ label: String, _ result: MailEndpointTestResult) -> some View {
        HStack {
            LabeledContent(label, value: result.summary)
            if result.isSuccess {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            } else if result.errorMessage != nil {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
            }
        }
    }
}

/// In-place password reconnect for password-backed accounts (R1): the
/// account keeps its folders, rules, and history.
private struct PasswordReconnectSheet: View {
    let account: MailIdentity
    @Binding var password: String
    @Binding var smtpPassword: String
    let error: String?
    let work: Task<Void, Never>?
    let onConnect: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Reconnect \(account.address)").font(.title2.weight(.semibold))
            Text("Enter the new password to refresh this account in place. Folders, rules, and downloaded mail are kept.")
                .foregroundStyle(.secondary)
            SecureField("Password", text: $password)
            SecureField("SMTP password (if different)", text: $smtpPassword)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                Button("Cancel") { onCancel() }.keyboardShortcut(.cancelAction)
                Spacer()
                if work != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Reconnect") { onConnect() }
                        .buttonStyle(.borderedProminent)
                        .disabled(password.trimmingCharacters(in: .whitespaces).isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22).frame(width: 420)
    }
}

// MARK: - Simple panes

// MARK: - Signatures, Templates & Aliases panes (2.4)

// MARK: - AI provider choice (AI-06, AI-10, R2)

/// Provider, model, base URL, and API-key configuration for the assistant,
/// with the explicit cloud consent gate. Saves go through the settings store
/// and immediately rebuild the active `AssistantProvider`.
private struct AIPane: View {
    @Environment(AppSettingsStore.self) private var settings
    @Environment(AssistantProvider.self) private var assistantProvider

    @State private var apiKeyDraft = ""
    // Bumped after a Keychain write so the status row re-reads the store.
    @State private var keyVersion = 0

    private var configured: AIAssistantSettings { settings.assistant }

    var body: some View {
        Form {
            Picker("Provider", selection: Binding(
                get: { configured.provider },
                set: { select($0) }
            )) {
                ForEach(AIProviderKind.allCases) { kind in
                    Text(kind.title).tag(kind)
                }
            }
            Text(configured.provider.summary)
                .font(.callout).foregroundStyle(.secondary)

            if configured.provider != .appleOnDevice {
                Section("Model") {
                    TextField("Model name (e.g. gpt-4o, claude-sonnet-4-5, llama3)", text: Binding(
                        get: { configured.modelID },
                        set: { save(configured.withModelID($0)) }
                    ))
                    TextField(baseURLPrompt, text: Binding(
                        get: { configured.baseURL },
                        set: { save(configured.withBaseURL($0)) }
                    ))
                }

                Section("API key") {
                    if configured.provider == .openAICompatible, !configured.isCloud {
                        Text("A local server needs no API key.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        SecureField("API key", text: $apiKeyDraft)
                            .onSubmit(saveKey)
                        HStack {
                            Button("Save to Keychain") { saveKey() }
                                .disabled(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            if keySaved {
                                Label("Saved in Keychain", systemImage: "checkmark.seal.fill")
                                    .font(.callout).foregroundStyle(.green)
                            } else {
                                Text("No API key saved").font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        if keySaved {
                            Button("Remove API key", role: .destructive) {
                                AIAssistantConfig.storeAPIKey("", for: configured.provider, in: AIKeychainSecretStore())
                                apiKeyDraft = ""
                                keyVersion += 1
                                rebuildAssistant()
                            }
                        }
                    }
                }
            }

            Section("Privacy") {
                if configured.isCloud {
                    Text("Summaries, drafts, and suggestions are generated by “\(configured.provider.title)”. Message content — body text, subjects, and sender names — will be sent from this Mac to that provider.")
                        .font(.callout)
                    Toggle("Allow message content to be sent to \(configured.provider.title)", isOn: Binding(
                        get: { configured.isConsented },
                        set: { allowed in
                            var updated = configured
                            if allowed { updated.acceptConsent() } else { updated.revokeConsent() }
                            save(updated)
                        }
                    ))
                } else {
                    Label("Message content never leaves this Mac.", systemImage: "checkmark.shield.fill")
                        .font(.callout).foregroundStyle(.green)
                }
            }

            Section("Active") {
                LabeledContent("Assistant", value: assistantProvider.settings.disclosure)
            }
        }
        .formStyle(.grouped)
        .id(keyVersion)
    }

    private var baseURLPrompt: String {
        "Base URL (\(configured.provider.defaultBaseURL ?? "required for local servers"))"
    }

    private var keySaved: Bool {
        guard let key = AIAssistantConfig.keychainKey(for: configured.provider) else { return false }
        return !(AIKeychainSecretStore().secret(forKey: key) ?? "").isEmpty
    }

    private func select(_ kind: AIProviderKind) {
        apiKeyDraft = ""
        save(configured.withProvider(kind))
    }

    private func saveKey() {
        AIAssistantConfig.storeAPIKey(apiKeyDraft, for: configured.provider, in: AIKeychainSecretStore())
        apiKeyDraft = ""
        keyVersion += 1
        rebuildAssistant()
    }

    private func save(_ value: AIAssistantSettings) {
        settings.setAssistant(value)
        rebuildAssistant()
    }

    private func rebuildAssistant() {
        assistantProvider.apply(settings.assistant)
    }
}

extension AIAssistantSettings {
    func withProvider(_ kind: AIProviderKind) -> AIAssistantSettings {
        var copy = self
        copy.provider = kind
        if copy.consentProvider != kind { copy.revokeConsent() }
        return copy
    }

    func withModelID(_ model: String) -> AIAssistantSettings {
        var copy = self
        copy.modelID = model
        return copy
    }

    func withBaseURL(_ url: String) -> AIAssistantSettings {
        var copy = self
        copy.baseURL = url
        return copy
    }
}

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
            // NCH-08: notch surface on/off. Off (or Focus suppression) falls
            // back to the standard notification path.
            Toggle("Show new-mail notch with quick actions", isOn: Binding(
                get: { settings.notifications.notchSurfaceEnabled },
                set: { settings.setNotifications(AppPreferenceKey.NotificationSettings(notchSurfaceEnabled: $0)) }
            ))
            Text("When disabled, new mail arrives as a standard notification instead.")
                .font(.caption)
                .foregroundStyle(.secondary)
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
            // RCP-05: read-receipt disclosure — headers only, no tracking.
            Section("Read receipts") {
                Text("When you ask for a read receipt, MacMail adds a Disposition-Notification-To header to that message. The recipient's mail app may send back a notice that the message was displayed. No tracking pixels or open-detection links are ever added, and incoming receipts are stored only in your local database.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
