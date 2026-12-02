import FoundationModels
import MailCore
import SwiftUI

/// Liquid Glass Email Viewer featuring a screenshot-aligned header toolbar
/// (`Unsubscribe`, `Verified`, `Privacy/Trackers`, `AI Summary`, `Archive`, `Trash`, `Flag`, `Snooze`, `More`, `Close`),
/// rich header/tracker telemetry strip, configurable Thread/Email view switcher, and inline `ReplyBar`.
struct EmailViewer: View {
    let thread: EmailThread
    let accountColor: Color
    let senderOptions: [SenderOption]
    let replyRecipient: String
    let replyBusy: Bool
    let replyStatus: String?
    @Binding var draft: String
    @Binding var sender: String
    let onSendReply: () -> Void
    let onExpandReply: () -> Void
    let onForward: () -> Void

    let isUnread: Bool
    let flagged: Bool
    let isToReply: Bool
    let snoozedUntil: Date?

    let onToggleFlag: () -> Void
    let onToggleUnread: () -> Void
    let onToggleToReply: () -> Void
    let onArchive: () -> Void
    let onTrash: () -> Void
    let onSnooze: (Date?) -> Void
    let onOneClickUnsubscribe: (URL) async throws -> Void
    let onMailtoUnsubscribe: (URL) -> Void
    let onClose: () -> Void

    @Environment(EmailViewerPreferencesStore.self) private var prefs

    @State private var summaryVisible = true
    @State private var generatedSummary: String?
    @State private var summarizing = false
    @State private var summaryError: String?

    @State private var showSenderDetails = false
    @State private var showVerification = false
    @State private var showTrackers = false
    @State private var showUnsubscribe = false
    @State private var showSnooze = false
    @State private var showMorePopover = false
    @State private var showRawHeadersSheet = false

    @State private var loadRemoteForThread = false

    private var resolution: (mode: ResolvedEmailViewMode, source: ViewerModeSource) {
        prefs.resolvedMode(for: thread)
    }

    private var latestIncoming: EmailMessage? {
        thread.messages.last(where: { !$0.isFromMe }) ?? thread.messages.last
    }

    private var verification: EmailVerificationReport {
        let base = thread.primaryVerification
        if base.hasUnsubscribeOption {
            return base
        }
        guard let sender = LocalMailStore.shared.senderRecord(for: thread.primarySender.address) else {
            return base
        }
        let storedHTTP = sender.unsubscribeURL.flatMap(URL.init(string:))
        let storedMailto = sender.unsubscribeMailto.flatMap(URL.init(string:))
        guard storedHTTP != nil || storedMailto != nil else {
            return base
        }
        return EmailVerificationReport(
            spf: base.spf,
            spfDetail: base.spfDetail,
            dkim: base.dkim,
            dkimDomain: base.dkimDomain,
            dmarc: base.dmarc,
            dmarcPolicy: base.dmarcPolicy,
            arc: base.arc,
            authClauses: base.authClauses,
            fromDomain: base.fromDomain,
            returnPath: base.returnPath,
            replyToMismatch: base.replyToMismatch,
            returnPathMismatch: base.returnPathMismatch,
            receivedHops: base.receivedHops,
            mailerClient: base.mailerClient,
            listID: base.listID ?? sender.listID,
            unsubscribeHTTP: storedHTTP,
            unsubscribeMailto: storedMailto,
            supportsOneClickUnsubscribe: base.supportsOneClickUnsubscribe || sender.supportsOneClickUnsubscribe,
            messageID: base.messageID,
            inReplyTo: base.inReplyTo,
            references: base.references,
            avatarSource: base.avatarSource
        )
    }

    private var latestHTMLAnalysis: SanitizedHTMLResult? {
        latestIncoming?.sanitizedHTML
    }

    private var effectiveAllowRemoteImages: Bool {
        loadRemoteForThread || prefs.isRemoteImagesAllowed(forSender: thread.primarySender.address)
    }

    private var activeSummary: String? {
        generatedSummary ?? thread.summary
    }

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 0) {
                headerBar
                Divider().opacity(0.45)
                intelligenceSubBar
                Divider().opacity(0.35)
                Group {
                    switch resolution.mode {
                    case .thread:
                        ThreadViewerContent(
                            thread: thread,
                            accountColor: accountColor,
                            showSummary: summaryVisible,
                            generatedSummary: activeSummary,
                            summaryError: summaryError,
                            summarizing: summarizing,
                            onHideSummary: { summaryVisible = false },
                            allowRemoteThreadOverride: loadRemoteForThread,
                            onAllowRemoteOnce: { loadRemoteForThread = true }
                        )
                    case .email:
                        EmailClassicContent(
                            thread: thread,
                            accountColor: accountColor,
                            showSummary: summaryVisible,
                            generatedSummary: activeSummary,
                            summaryError: summaryError,
                            summarizing: summarizing,
                            onHideSummary: { summaryVisible = false },
                            allowRemoteThreadOverride: loadRemoteForThread,
                            onAllowRemoteOnce: { loadRemoteForThread = true }
                        )
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.55))
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(.white.opacity(0.14))
            }
            .shadow(color: .black.opacity(0.14), radius: 10, y: 3)

            if let replyStatus {
                Text(replyStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
            }

            ReplyBar(
                text: $draft,
                sender: $sender,
                options: senderOptions,
                recipient: replyRecipient,
                context: thread.messages.last?.readablePlainText ?? "",
                busy: replyBusy,
                expand: onExpandReply,
                forward: onForward,
                send: onSendReply
            )
            .id(thread.id)
        }
        .sheet(isPresented: $showRawHeadersSheet) {
            RawHeadersSheetView(thread: thread)
        }
    }

    // MARK: - Top Header Bar (Matches Attached Screenshot + Liquid Glass)

    private var headerBar: some View {
        HStack(spacing: 12) {
            ParticipantAvatar(
                name: thread.primarySender.displayName,
                tint: accountColor,
                senderAddress: thread.primarySender.address,
                avatarSource: verification.avatarSource,
                size: 38
            )

            Button {
                showSenderDetails.toggle()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(thread.primarySender.displayName)
                            .font(.headline)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        if thread.messages.count > 1 {
                            Text("\(thread.messages.count)")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    Text(thread.subject + (latestIncoming?.formattedTime.isEmpty == false ? " · \(latestIncoming?.formattedTime ?? "")" : ""))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showSenderDetails, arrowEdge: .bottom) {
                SenderDetailsPopoverView(thread: thread, message: latestIncoming, report: verification)
            }

            Spacer(minLength: 8)

            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    if verification.hasUnsubscribeOption || thread.isNewsletterLike {
                        Button("Unsubscribe") {
                            showUnsubscribe.toggle()
                        }
                        .font(.callout.weight(.semibold))
                        .buttonStyle(.glass)
                        .popover(isPresented: $showUnsubscribe, arrowEdge: .bottom) {
                            UnsubscribePopoverView(
                                senderName: thread.primarySender.displayName,
                                report: verification,
                                onOneClick: onOneClickUnsubscribe,
                                onMailto: onMailtoUnsubscribe
                            )
                        }
                    }

                    // Blue Verified / Auth Status Circle
                    glassCircleButton(
                        systemName: verification.hasAuthenticationFailure ? "exclamationmark.triangle.fill" : "checkmark.seal.fill",
                        tint: verification.isVerifiedSender ? .blue : (verification.hasAuthenticationFailure ? .orange : .secondary),
                        filledTint: verification.isVerifiedSender ? .blue.opacity(0.24) : (verification.hasAuthenticationFailure ? .orange.opacity(0.22) : nil),
                        helpText: verification.summaryBadgeText,
                        accessibilityLabel: "Sender verification details"
                    ) {
                        showVerification.toggle()
                    }
                    .popover(isPresented: $showVerification, arrowEdge: .bottom) {
                        if let latestIncoming {
                            VerificationPopoverView(message: latestIncoming, report: verification)
                        }
                    }

                    // Blue Shield / Privacy & Trackers Circle
                    glassCircleButton(
                        systemName: (latestHTMLAnalysis?.suspiciousLinks.isEmpty == false) ? "exclamationmark.shield.fill" : "checkmark.shield.fill",
                        tint: (latestHTMLAnalysis?.suspiciousLinks.isEmpty == false) ? .orange : .blue,
                        filledTint: (latestHTMLAnalysis?.suspiciousLinks.isEmpty == false) ? .orange.opacity(0.22) : .blue.opacity(0.24),
                        helpText: "Privacy & Tracker Protection",
                        accessibilityLabel: "Trackers and privacy protection"
                    ) {
                        showTrackers.toggle()
                    }
                    .popover(isPresented: $showTrackers, arrowEdge: .bottom) {
                        TrackersPrivacyPopoverView(
                            sender: thread.primarySender,
                            messages: thread.messages,
                            allowRemoteImages: effectiveAllowRemoteImages,
                            onLoadRemoteOnce: { loadRemoteForThread = true },
                            onAlwaysAllowSender: { prefs.allowRemoteImages(forSender: thread.primarySender.address) }
                        )
                    }

                    // AI Summary Circle
                    glassCircleButton(
                        systemName: "sparkles",
                        tint: activeSummary != nil && summaryVisible ? .blue : .primary,
                        filledTint: activeSummary != nil && summaryVisible ? .blue.opacity(0.16) : nil,
                        helpText: activeSummary == nil ? "Summarize with Apple Intelligence" : (summaryVisible ? "Hide summary" : "Show summary"),
                        accessibilityLabel: "AI Summary"
                    ) {
                        if activeSummary != nil {
                            summaryVisible.toggle()
                        } else {
                            summaryVisible = true
                            Task { await generateSummary() }
                        }
                    }

                    // Archive Circle
                    glassCircleButton(
                        systemName: "archivebox",
                        tint: .primary,
                        helpText: "Archive",
                        accessibilityLabel: "Archive conversation",
                        action: onArchive
                    )

                    // Trash Circle
                    glassCircleButton(
                        systemName: "trash",
                        tint: .primary,
                        helpText: "Move to Trash",
                        accessibilityLabel: "Delete conversation",
                        action: onTrash
                    )

                    // Flag Circle
                    glassCircleButton(
                        systemName: flagged ? "flag.fill" : "flag",
                        tint: flagged ? .orange : .primary,
                        filledTint: flagged ? .orange.opacity(0.18) : nil,
                        helpText: flagged ? "Remove flag" : "Flag",
                        accessibilityLabel: flagged ? "Remove flag" : "Flag conversation",
                        action: onToggleFlag
                    )

                    // Snooze Circle
                    glassCircleButton(
                        systemName: snoozedUntil != nil ? "clock.fill" : "clock",
                        tint: snoozedUntil != nil ? .purple : .primary,
                        filledTint: snoozedUntil != nil ? .purple.opacity(0.18) : nil,
                        helpText: "Snooze",
                        accessibilityLabel: "Snooze conversation"
                    ) {
                        showSnooze.toggle()
                    }
                    .popover(isPresented: $showSnooze, arrowEdge: .bottom) {
                        SnoozePopoverView(currentSnooze: snoozedUntil) { date in
                            showSnooze = false
                            onSnooze(date)
                        }
                    }

                    // More (...) Circle
                    glassCircleButton(
                        systemName: "ellipsis",
                        tint: .primary,
                        helpText: "Viewer settings & more actions",
                        accessibilityLabel: "More options"
                    ) {
                        showMorePopover.toggle()
                    }
                    .popover(isPresented: $showMorePopover, arrowEdge: .bottom) {
                        moreActionsPopover
                    }

                    // Close (×) Circle
                    glassCircleButton(
                        systemName: "xmark",
                        tint: .primary,
                        helpText: "Close message",
                        accessibilityLabel: "Close viewer",
                        action: onClose
                    )
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Sub-Bar: Security/Tracker Summary Pills + Thread/Email View Mode Switcher

    private var intelligenceSubBar: some View {
        HStack(spacing: 8) {
            // Verification quick pill
            Button { showVerification.toggle() } label: {
                Label(
                    verification.isVerifiedSender ? "Verified" : (verification.hasAuthenticationFailure ? "Auth warning" : "Unverified"),
                    systemImage: verification.isVerifiedSender ? "checkmark.seal.fill" : "shield"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(verification.isVerifiedSender ? .blue : (verification.hasAuthenticationFailure ? .orange : .secondary))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(.quaternary.opacity(0.55), in: Capsule())
            }
            .buttonStyle(.plain)

            // Tracker / Link-cleaning pill
            if let analysis = latestHTMLAnalysis, analysis.totalPrivacyFindingsCount > 0 {
                Button { showTrackers.toggle() } label: {
                    Label(
                        "\(analysis.detectedTrackers.count) trackers · \(analysis.cleanedTrackingLinksCount) clean links",
                        systemImage: "shield.checkered"
                    )
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.teal)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.teal.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            // Remote image quick control pill
            if let analysis = latestHTMLAnalysis, analysis.hasRemoteImages && !effectiveAllowRemoteImages {
                Button {
                    loadRemoteForThread = true
                } label: {
                    Label("Images blocked · Load", systemImage: "photo")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.orange.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            if isToReply {
                Label("To Reply", systemImage: "arrowshape.turn.up.left.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
            }

            Spacer(minLength: 8)

            // Configurable Thread vs Email vs Auto switcher
            ViewerModeToolbarControl(thread: thread)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial.opacity(0.5))
    }

    // MARK: - More Popover & Glass Helper

    private var moreActionsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Message Actions")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Button {
                showMorePopover = false
                onToggleUnread()
            } label: {
                Label(isUnread ? "Mark as Read" : "Mark as Unread", systemImage: isUnread ? "envelope.open" : "envelope.badge")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button {
                showMorePopover = false
                onToggleToReply()
            } label: {
                Label(isToReply ? "Remove from To Reply" : "Mark To Reply", systemImage: "arrowshape.turn.up.left")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Button {
                showMorePopover = false
                showRawHeadersSheet = true
            } label: {
                Label("Inspect Headers & Source", systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            Divider()

            ViewerConfigPopover(thread: thread)
                .padding(-16)
        }
        .padding(16)
        .frame(width: 340)
    }

    private func glassCircleButton(
        systemName: String,
        tint: Color,
        filledTint: Color? = nil,
        helpText: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 30, height: 30)
                .background {
                    if let filledTint {
                        Circle().fill(filledTint)
                    }
                }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .help(helpText)
        .accessibilityLabel(accessibilityLabel)
    }

    private func generateSummary() async {
        guard SystemLanguageModel.default.availability == .available else {
            summaryError = "On-device Apple Intelligence is unavailable on this Mac."
            return
        }
        summarizing = true
        summaryError = nil
        defer { summarizing = false }
        let bodyText = thread.messages.map { "\($0.sender.displayName): \($0.readablePlainText)" }.joined(separator: "\n\n")
        do {
            let session = LanguageModelSession(instructions: "Summarize this email conversation in 2 concise sentences highlighting key requests, dates, or decisions.")
            let result = try await session.respond(to: String(bodyText.prefix(4000)))
            generatedSummary = result.content
        } catch {
            summaryError = error.localizedDescription
        }
    }
}

private struct RawHeadersSheetView: View {
    let thread: EmailThread
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Email Headers & Source", systemImage: "doc.text.magnifyingglass")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(thread.messages) { msg in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("\(msg.sender.formatted) · \(msg.formattedTime)")
                                .font(.callout.weight(.semibold))
                            ForEach(msg.rawHeaders) { header in
                                HStack(alignment: .top, spacing: 6) {
                                    Text(header.name + ":")
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.secondary)
                                    Text(header.value)
                                        .textSelection(.enabled)
                                }
                                .font(.system(.caption, design: .monospaced))
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 640, height: 460)
    }
}
