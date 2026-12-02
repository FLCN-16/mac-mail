import MailCore
import SwiftUI

/// Compact mode switcher + popover allowing users to configure Message Thread vs Email View
/// globally, per-conversation, or per-sender, along with quoting, plain-text, and image policies.
struct ViewerModeToolbarControl: View {
    let thread: EmailThread
    @Environment(EmailViewerPreferencesStore.self) private var prefs
    @State private var showingConfig = false

    private var resolution: (mode: ResolvedEmailViewMode, source: ViewerModeSource) {
        prefs.resolvedMode(for: thread)
    }

    private var activeSelection: EmailViewMode {
        if let threadOverride = prefs.overrideMode(forThread: thread.id) {
            return threadOverride
        }
        if let senderOverride = prefs.overrideMode(forSender: thread.primarySender.address) {
            return senderOverride
        }
        return prefs.configuration.defaultMode
    }

    var body: some View {
        HStack(spacing: 6) {
            Picker("View mode", selection: Binding(
                get: { activeSelection },
                set: { newMode in
                    // Switching directly from the header sets a conversation override unless matching global default.
                    if newMode == prefs.configuration.defaultMode {
                        prefs.setThreadOverride(nil, forThread: thread.id)
                    } else {
                        prefs.setThreadOverride(newMode, forThread: thread.id)
                    }
                }
            )) {
                ForEach(EmailViewMode.allCases) { mode in
                    Label(mode.shortTitle, systemImage: mode.symbolName)
                        .tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Switch between Message Thread, Email View, and Auto")

            Button {
                showingConfig.toggle()
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(hasCustomOverride ? Color.accentColor : .secondary)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("Viewer settings")
            .help("Configure Email Viewer options")
            .popover(isPresented: $showingConfig, arrowEdge: .bottom) {
                ViewerConfigPopover(thread: thread)
            }
        }
    }

    private var hasCustomOverride: Bool {
        switch resolution.source {
        case .threadOverride, .senderOverride: true
        case .globalDefault: false
        }
    }
}

struct ViewerConfigPopover: View {
    let thread: EmailThread
    @Environment(EmailViewerPreferencesStore.self) private var prefs

    var body: some View {
        @Bindable var bindablePrefs = prefs
        let resolved = prefs.resolvedMode(for: thread)

        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Viewer Settings", systemImage: "rectangle.3.group")
                    .font(.headline)
                Spacer()
                Text(resolved.mode == .thread ? "Showing Thread" : "Showing Email")
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Default layout for all mail")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Default layout", selection: $bindablePrefs.configuration.defaultMode) {
                    ForEach(EmailViewMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text("Auto chooses Message Thread for conversations and Email View for newsletters or formatted HTML.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Overrides")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                HStack {
                    Text("This conversation")
                        .font(.callout)
                    Spacer()
                    Picker("Conversation override", selection: Binding(
                        get: { prefs.overrideMode(forThread: thread.id) ?? .auto },
                        set: { mode in
                            prefs.setThreadOverride(mode == .auto ? nil : mode, forThread: thread.id)
                        }
                    )) {
                        Text("Use Default").tag(EmailViewMode.auto)
                        Text("Message Thread").tag(EmailViewMode.thread)
                        Text("Email View").tag(EmailViewMode.email)
                    }
                    .labelsHidden()
                    .frame(width: 148)
                }

                HStack {
                    Text("From \(thread.primarySender.displayName)")
                        .font(.callout)
                        .lineLimit(1)
                    Spacer()
                    Picker("Sender override", selection: Binding(
                        get: { prefs.overrideMode(forSender: thread.primarySender.address) ?? .auto },
                        set: { mode in
                            prefs.setSenderOverride(mode == .auto ? nil : mode, forSender: thread.primarySender.address)
                        }
                    )) {
                        Text("Use Default").tag(EmailViewMode.auto)
                        Text("Message Thread").tag(EmailViewMode.thread)
                        Text("Email View").tag(EmailViewMode.email)
                    }
                    .labelsHidden()
                    .frame(width: 148)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Reading & Privacy")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                Toggle("Collapse quoted reply history", isOn: $bindablePrefs.configuration.collapseQuotedHistory)
                Toggle("Prefer plain text over HTML", isOn: $bindablePrefs.configuration.preferPlainText)
                Toggle("Show message headers & source", isOn: $bindablePrefs.configuration.showRawHeaders)
                Toggle("Load sender header avatars (BIMI / Face)", isOn: $bindablePrefs.configuration.loadHeaderAvatars)

                HStack {
                    Text("Remote images")
                        .font(.callout)
                    Spacer()
                    Picker("Remote images", selection: $bindablePrefs.configuration.remoteImagePolicy) {
                        Text("Block by default").tag(RemoteImagePolicy.blockByDefault)
                        Text("Always load").tag(RemoteImagePolicy.alwaysLoad)
                    }
                    .labelsHidden()
                    .frame(width: 148)
                }
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}
