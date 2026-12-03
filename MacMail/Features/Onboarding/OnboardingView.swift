import AppKit
import MailCore
import MailStorage
import SwiftUI

/// First-run onboarding (R2): provider picker → sign-in → scope consent →
/// initial sync progress with cancel → failure/retry. Skippable at every
/// step; reachable again from Settings → Accounts ("Guided setup").
///
/// Builds directly on R1's structures: `linked.connect` for every provider
/// kind, `MicrosoftSignIn` device code, `GoogleMailSignIn` web auth, and the
/// manual `ICloudSetup` with per-endpoint transport security.
struct OnboardingView: View {
    private enum Step: Equatable {
        case provider, signIn, consent, sync, failure, done
    }

    @Environment(LinkedAccounts.self) private var linked
    @Environment(AppSettingsStore.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow

    @State private var step: Step = .provider
    @State private var provider: MailIdentity.Provider?
    @State private var address = ""
    @State private var password = ""
    @State private var smtpPassword = ""
    @State private var setup = ICloudSetup()
    @State private var deviceCode: MicrosoftSignIn.DeviceCodePending?
    @State private var googleAuth: GoogleMailSignIn?
    @State private var work: Task<Void, Never>?
    @State private var syncTask: Task<Void, Never>?
    @State private var connectError: String?
    @State private var syncError: String?
    @State private var connectedAccount: MailIdentity?

    private var email: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var validEmail: Bool {
        email.range(of: #"^[^\s@<>;,]+@[^\s@<>;,]+\.[^\s@<>;,]+$"#, options: .regularExpression) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(stepTitle).font(.title2.weight(.semibold))
                Spacer()
                Button("Skip for now") { complete() }
                    .controlSize(.small)
                    .keyboardShortcut(.cancelAction)
                    .help("Finish later from Settings → Accounts")
            }
            .padding(.horizontal, 26).padding(.top, 22).padding(.bottom, 14)
            Divider()
            content
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: 560, height: 480)
        .onDisappear {
            work?.cancel()
            googleAuth?.cancel()
            syncTask?.cancel()
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .provider: providerPicker
        case .signIn: signInForm
        case .consent: consentScreen
        case .sync: syncProgress
        case .failure: failureState
        case .done: doneState
        }
    }

    private var stepTitle: String {
        switch step {
        case .provider: "Welcome to MacMail"
        case .signIn: "Add \(provider?.title ?? "an account")"
        case .consent: "What MacMail may do"
        case .sync: "Bringing in your mail"
        case .failure: "Something went wrong"
        case .done: "You're all set"
        }
    }

    // MARK: - Step 1: provider picker

    private var providerPicker: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose the provider that hosts your mail. You can add more accounts later in Settings → Accounts.")
                .foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(MailIdentity.Provider.allCases) { item in
                    Button {
                        provider = item
                        connectError = nil
                        // Manual accounts start with blank hosts; the others
                        // keep their provider defaults (iCloud's are real).
                        setup = item == .other
                            ? ICloudSetup(incomingHost: "", outgoingHost: "")
                            : ICloudSetup()
                        step = .signIn
                    } label: {
                        HStack {
                            Image(systemName: item.symbol).foregroundStyle(item.tint).frame(width: 25)
                            Text(item.title).fontWeight(.medium)
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                        }
                        .padding(10)
                        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            if linked.accounts.isEmpty == false {
                Text("\(linked.accounts.count) account\(linked.accounts.count == 1 ? "" : "s") already connected.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let connectError {
                Label(connectError, systemImage: "exclamationmark.circle").font(.callout)
                    .foregroundStyle(.red).textSelection(.enabled)
            }
        }
    }

    // MARK: - Step 2: sign-in

    private var signInForm: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let provider {
                switch provider {
                case .icloud, .other, .yahoo, .fastmail:
                    passwordForm(provider)
                case .outlook:
                    outlookForm
                case .gmail:
                    gmailForm
                }
            }
        }
    }

    /// Password-backed providers. iCloud keeps its curated copy; the rest get
    /// one compact form, with manual hosts/security only for `.other`.
    private func passwordForm(_ provider: MailIdentity.Provider) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            switch provider {
            case .icloud:
                Text("Use an app-specific password from your Apple Account to connect to iCloud Mail.")
                    .foregroundStyle(.secondary)
            case .other:
                Text("Enter the IMAP and SMTP settings your mail provider gives you. Any standards-compliant mailbox works.")
                    .foregroundStyle(.secondary)
            default:
                Text("Use your \(provider.title) address and an app password with Mail access.")
                    .foregroundStyle(.secondary)
            }
            field("Email address", text: $address, placeholder: "name@example.com")
            field("Password", text: $password, secure: true, placeholder: "App-specific password")
            if provider == .icloud || provider == .other {
                field("IMAP server", text: $setup.incomingHost, placeholder: "imap.example.com")
                endpointRow(port: $setup.incomingPort, security: Binding(
                    get: { setup.incomingSecurity ?? .implicitTLS },
                    set: { setup.incomingSecurity = $0 }))
                field("SMTP server", text: $setup.outgoingHost, placeholder: "smtp.example.com")
                endpointRow(port: $setup.outgoingPort, security: Binding(
                    get: { setup.outgoingSecurity ?? .implicitTLS },
                    set: { setup.outgoingSecurity = $0 }))
                field("SMTP password (if different)", text: $smtpPassword, secure: true, placeholder: "Same as IMAP")
            }
            if let connectError {
                Label(connectError, systemImage: "exclamationmark.circle").font(.callout)
                    .foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                Button("Back") { step = .provider }
                Spacer()
                Button(connectTitle) { connect() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!readyToConnect || work != nil)
            }
            if work != nil {
                HStack { ProgressView().controlSize(.small); Text("Connecting…").foregroundStyle(.secondary) }
            }
        }
    }

    private var outlookForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let deviceCode {
                Text("Enter this code on Microsoft’s sign-in page.").font(.headline)
                HStack {
                    Text(deviceCode.code).font(.system(.title, design: .monospaced)).textSelection(.enabled)
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(deviceCode.code, forType: .string)
                    }
                }
                Link("Open Microsoft sign-in", destination: deviceCode.verificationURL)
            } else {
                Text("Continue with your personal Outlook or Microsoft 365 account in your browser.")
                    .foregroundStyle(.secondary)
                if UUID(uuidString: linked.microsoftClientID) == nil {
                    Text("This build has no Microsoft client ID yet. Add one in Settings → Accounts, then come back here.")
                        .font(.callout).foregroundStyle(.orange)
                    Button("Open Settings") { openWindow(id: "settings") }
                }
            }
            if let connectError {
                Label(connectError, systemImage: "exclamationmark.circle").font(.callout)
                    .foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                Button("Back") {
                    work?.cancel()
                    deviceCode = nil
                    connectError = nil
                    step = .provider
                }
                Spacer()
                Button(deviceCode == nil ? "Continue with Microsoft" : "Waiting…") { connect() }
                    .buttonStyle(.borderedProminent)
                    .disabled(deviceCode == nil && UUID(uuidString: linked.microsoftClientID) == nil || work != nil)
            }
        }
    }

    private var gmailForm: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Continue with Google to choose your Gmail or Workspace mailbox in your browser.")
                .foregroundStyle(.secondary)
            field("Email address", text: $address, placeholder: "name@gmail.com")
            if GoogleMailSignIn.clientID.isEmpty {
                Text("This build has no Google client ID yet. Add one in Settings → Accounts, then come back here.")
                    .font(.callout).foregroundStyle(.orange)
            }
            if let connectError {
                Label(connectError, systemImage: "exclamationmark.circle").font(.callout)
                    .foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                Button("Back") { step = .provider }
                Spacer()
                Button("Continue with Google") { connect() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!validEmail || GoogleMailSignIn.clientID.isEmpty || work != nil)
            }
        }
    }

    // MARK: - Step 3: scope consent

    private var consentScreen: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let provider {
                Label(provider.title, systemImage: provider.symbol).font(.title3)
                Text("MacMail will use this account to:")
                VStack(alignment: .leading, spacing: 8) {
                    Label("Read your mailbox — list, download, and search messages", systemImage: "tray.and.arrow.down")
                    Label("Send mail on your behalf when you write or reply", systemImage: "paperplane")
                    Label("Organize messages — archive, delete, flag, and move", systemImage: "folder")
                }
                .padding(12)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                Text("Everything stays on this Mac except what mail servers need. You can disconnect the account at any time in Settings → Accounts.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let connectError {
                Label(connectError, systemImage: "exclamationmark.circle").font(.callout)
                    .foregroundStyle(.red).textSelection(.enabled)
            }
            HStack {
                Button("Back") { step = .signIn }
                Spacer()
                Button("Allow and continue") { step = .sync; startSync() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - Step 4: initial sync

    private var syncProgress: some View {
        let state = connectedAccount.flatMap { linked.syncStates[$0.id] }
        return VStack(alignment: .leading, spacing: 16) {
            if let account = connectedAccount {
                Label(account.address, systemImage: account.provider.symbol)
            }
            if let state, state.totalCount > 0 {
                ProgressView(value: state.fractionCompleted)
                Text("Downloaded \(state.downloadedCount) of \(state.totalCount) messages…")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                Text("Counting messages on the server…").foregroundStyle(.secondary)
            }
            Button("Cancel", role: .destructive) {
                syncTask?.cancel()
                syncError = "Sync cancelled."
                step = .failure
            }
        }
    }

    private var failureState: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("MacMail couldn’t finish syncing this account.", systemImage: "exclamationmark.triangle")
                .font(.headline)
            if let syncError {
                Text(syncError).font(.callout).foregroundStyle(.red).textSelection(.enabled)
            }
            Text("You can retry, or skip and try again later — the account is connected either way.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Skip for now") { complete() }
                Spacer()
                Button("Retry") { step = .sync; startSync() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var doneState: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Your mailbox is ready.", systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(.green)
            if let account = connectedAccount {
                Text("\(account.address) is connected and synced.")
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Start using MacMail") { complete() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    // MARK: - Actions

    private var connectTitle: String {
        provider == .other ? "Connect manually" : "Link account"
    }

    private var readyToConnect: Bool {
        guard let provider else { return false }
        if provider == .icloud || provider == .other {
            guard !setup.incomingHost.isEmpty, !setup.outgoingHost.isEmpty,
                  (1...65535).contains(setup.incomingPort), (1...65535).contains(setup.outgoingPort) else { return false }
        }
        return validEmail && !password.isEmpty
    }

    private func field(_ label: String, text: Binding<String>, secure: Bool = false, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
            if secure {
                SecureField(placeholder, text: text)
            } else {
                TextField(placeholder, text: text)
            }
        }
    }

    private func endpointRow(port: Binding<Int>, security: Binding<MailTransportSetting>) -> some View {
        HStack {
            TextField("Port", value: port, format: .number.grouping(.never))
                .multilineTextAlignment(.trailing).frame(width: 70)
            Picker("Security", selection: security) {
                ForEach(MailTransportSetting.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
        }
    }

    /// Runs the provider's sign-in and `linked.connect`. OAuth providers keep
    /// their interactive step (device code / browser) inside this method so
    /// the consent screen follows a successful sign-in.
    private func connect() {
        guard let provider, work == nil else { return }
        connectError = nil
        work = Task {
            do {
                let identity: MailIdentity
                switch provider {
                case .icloud, .other, .yahoo, .fastmail:
                    let id = UUID().uuidString
                    let candidate = MailIdentity(
                        id: id,
                        name: setup.label.isEmpty ? provider.title : setup.label,
                        address: email,
                        provider: provider,
                        credentialKey: id,
                        setup: provider == .yahoo || provider == .fastmail ? nil : setup)
                    identity = try await linked.connect(candidate, secret: password,
                                                        smtpPassword: smtpPassword.isEmpty ? nil : smtpPassword)
                case .outlook:
                    let clientID = linked.microsoftClientID
                    guard UUID(uuidString: clientID) != nil else {
                        throw LinkMailError.message("Add a Microsoft client ID in Settings → Accounts first.")
                    }
                    let device = try await MicrosoftSignIn.begin(clientID: clientID)
                    try Task.checkCancellation()
                    deviceCode = device
                    let (account, refresh, access) = try await MicrosoftSignIn.complete(device)
                    identity = try await linked.connect(account, secret: refresh, accessToken: access)
                case .gmail:
                    guard !GoogleMailSignIn.clientID.isEmpty else {
                        throw LinkMailError.message("Add a Google client ID in Settings → Accounts first.")
                    }
                    guard let window = NSApp.keyWindow else {
                        throw LinkMailError.message("Reopen the guided setup to sign in.")
                    }
                    let auth = GoogleMailSignIn(window: window)
                    googleAuth = auth
                    let (account, secret) = try await auth.authorize(address: email)
                    identity = try await linked.connect(account, secret: secret)
                }
                try Task.checkCancellation()
                connectedAccount = identity
                deviceCode = nil
                step = .consent
            } catch is CancellationError {
                // Back/navigation cancelled the flow; stay where the UI is.
            } catch {
                connectError = error.localizedDescription
            }
            work = nil
        }
    }

    private func startSync() {
        guard let account = connectedAccount else { return }
        syncError = nil
        syncTask?.cancel()
        syncTask = Task {
            do {
                try await linked.syncInboxProgressively(account, batchSize: 25) { _ in }
                guard !Task.isCancelled else { return }
                step = .done
            } catch is CancellationError {
                // Cancel already routed to the failure step.
            } catch {
                guard !Task.isCancelled else { return }
                syncError = error.localizedDescription
                step = .failure
            }
        }
    }

    /// Marks onboarding complete (also the skip path) and closes the window.
    private func complete() {
        syncTask?.cancel()
        settings.setOnboarding(AppPreferenceKey.OnboardingSettings(completedAt: .now))
        dismiss()
    }
}
