import AppKit
import MailCore
import MailStorage
import Observation
import SwiftUI
import Intents

// MARK: - Notch-style new-mail surface (NCH-01, NCH-02, NCH-07, NCH-08)

/// A non-activating, top-center floating panel that appears when new mail
/// arrives: sender, subject, excerpt, and quick actions (mark read, archive,
/// quick reply, copy one-time code). Public AppKit APIs only — the panel is
/// an `NSPanel` with `.nonactivatingPanel` and a `.statusBar`-adjacent window
/// level; no private calls.
///
/// Presentation is decided by `NotchPolicy.shouldPresent` (MailCore): the
/// Settings toggle (NCH-08) and the system Focus status gate it. When Focus
/// suppresses notifications for this app, the notch stays down and the
/// standard notification (already Focus-filtered by the system) is the
/// fallback.
@Observable
@MainActor
final class NotchSurfaceController {
    /// One notch at a time; a newer arrival replaces the older content.
    private var panel: NSPanel?
    private var hostingView: NSHostingView<NotchContentView>?
    private var autoDismissTask: Task<Void, Never>?
    private let linked: LinkedAccounts
    private let composeStore: ComposeStore
    /// Set by the app entry; posts the standard-notification fallback (NCH-07).
    weak var notificationCoordinator: NotificationCoordinator?

    init(linked: LinkedAccounts, composeStore: ComposeStore) {
        self.linked = linked
        self.composeStore = composeStore
    }

    /// Applies the notch policy (NCH-07/08) and presents via the chosen
    /// surface: the notch when enabled and Focus permits, otherwise the
    /// standard notification (which the system Focus-filters itself).
    func announce(envelope: InboxEnvelope, account: MailIdentity?, notchEnabled: Bool) {
        guard NotchPolicy.shouldPresent(notchEnabled: notchEnabled, focusSuppresses: Self.readFocusSuppression()) else {
            notificationCoordinator?.postNewMail(subject: envelope.subject, sender: envelope.sender, threadID: envelope.id)
            return
        }
        present(envelope: envelope, account: account)
    }

    /// Public Intents API (macOS 12+). Without the communication entitlement
    /// the status is typically nil — treated as "not suppressed" by NotchPolicy.
    nonisolated static func readFocusSuppression() -> Bool? {
        INFocusStatusCenter.default.focusStatus.isFocused
    }

    /// Presents the notch for one new message. Call only after
    /// `NotchPolicy.shouldPresent` returned true.
    func present(envelope: InboxEnvelope, account: MailIdentity?) {
        dismiss()
        let content = NotchContentView(
            envelope: envelope,
            onMarkRead: { [weak self] in
                self?.linked.setUnread(envelope.id, unread: false)
                self?.dismiss()
            },
            onArchive: { [weak self] in
                self?.linked.setArchived(envelope.id, archived: true)
                self?.dismiss()
            },
            onQuickReply: { [weak self] in
                guard let self, let account,
                      let draftID = self.composeStore.newMessage(
                        account: account.id,
                        subject: envelope.subject.hasPrefix("Re:") ? envelope.subject : "Re: \(envelope.subject)",
                        to: envelope.replyAddress
                      ) else { return }
                self.dismiss()
                NSApp.activate(ignoringOtherApps: true)
                NotificationCenter.default.post(
                    name: .openComposeWindow,
                    object: nil,
                    userInfo: ["draftID": draftID]
                )
            },
            onCopyCode: { code in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(code, forType: .string)
            },
            onClose: { [weak self] in self?.dismiss() }
        )
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 96),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovable = false
        panel.hidesOnDeactivate = false

        let hosting = NSHostingView(rootView: content)
        panel.contentView = hosting
        self.hostingView = hosting
        self.panel = panel
        positionAndShow(panel)

        autoDismissTask?.cancel()
        autoDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        guard let panel else { return }
        panel.orderOut(nil)
        self.panel = nil
        self.hostingView = nil
    }

    /// Top-center of the main screen, tucked against the menu-bar/notch area.
    private func positionAndShow(_ panel: NSPanel) {
        guard let screen = NSScreen.main else { return }
        let frame = panel.frame
        let x = screen.visibleFrame.midX - frame.width / 2
        let y = screen.visibleFrame.maxY - frame.height - 4
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        panel.orderFrontRegardless()
    }
}

extension Notification.Name {
    /// Posted by the notch's quick reply; the app entry opens the compose
    /// window for the posted draft id.
    static let openComposeWindow = Notification.Name("macmail.openComposeWindow")
}

// MARK: - Notch content view

/// SwiftUI content of the notch panel. Liquid Glass styling follows the
/// system chrome idiom used elsewhere in the app (`glassEffect` capsules).
struct NotchContentView: View {
    let envelope: InboxEnvelope
    let onMarkRead: () -> Void
    let onArchive: () -> Void
    let onQuickReply: () -> Void
    let onCopyCode: (String) -> Void
    let onClose: () -> Void

    @State private var copied = false

    private var code: String? { OneTimeCodeDetector.extractCode(in: envelope.body ?? envelope.snippet) }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "envelope.badge.fill")
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(envelope.sender)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                    Text(envelope.subject)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let code {
                    Button {
                        onCopyCode(code)
                        copied = true
                    } label: {
                        Label(copied ? "Copied" : code, systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.medium).monospacedDigit())
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)
                    .help("Copy verification code")
                }
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                }
                .buttonStyle(.glass)
                .controlSize(.mini)
                .help("Dismiss")
            }
            if let excerpt = excerpt {
                Text(excerpt)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 8) {
                Button("Mark read", action: onMarkRead).buttonStyle(.glass).controlSize(.mini)
                Button("Archive", action: onArchive).buttonStyle(.glass).controlSize(.mini)
                Button("Reply…", action: onQuickReply).buttonStyle(.glass).controlSize(.mini)
            }
        }
        .padding(14)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.88))
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.white.opacity(0.14))
        }
    }

    private var excerpt: String? {
        let raw = envelope.body ?? envelope.snippet
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(140))
    }
}
