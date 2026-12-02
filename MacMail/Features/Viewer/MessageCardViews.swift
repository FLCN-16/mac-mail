import AppKit
import MailCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 1. Message Thread View (Conversational Timeline)

struct ThreadViewerContent: View {
    let thread: EmailThread
    let accountColor: Color
    let showSummary: Bool
    var generatedSummary: String? = nil
    var summaryError: String? = nil
    var summarizing: Bool = false
    let onHideSummary: () -> Void
    var allowRemoteThreadOverride: Bool = false
    var onAllowRemoteOnce: () -> Void = {}

    @Environment(EmailViewerPreferencesStore.self) private var prefs
    @State private var expandedQuotes: Set<String> = []
    @State private var loadRemoteForMessage: Set<String> = []

    var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if showSummary && (summarizing || summaryError != nil || !(generatedSummary ?? thread.summary ?? "").isEmpty) {
                            SummaryBannerCard(
                                summary: generatedSummary ?? thread.summary ?? "",
                                summarizing: summarizing,
                                error: summaryError,
                                onHide: onHideSummary
                            )
                        }

                        ForEach(thread.messages) { message in
                            ThreadBubbleCard(
                                message: message,
                                accountColor: accountColor,
                                collapseQuotes: prefs.configuration.collapseQuotedHistory,
                                isQuoteExpanded: expandedQuotes.contains(message.id),
                                toggleQuote: { toggleQuote(message.id) },
                                preferPlainText: prefs.configuration.preferPlainText,
                                allowRemoteImages: isRemoteAllowed(for: message),
                                onAllowRemoteOnce: {
                                    loadRemoteForMessage.insert(message.id)
                                    onAllowRemoteOnce()
                                },
                                onAlwaysAllowSender: { prefs.allowRemoteImages(forSender: message.sender.address) },
                                showRawHeaders: prefs.configuration.showRawHeaders
                            )
                            .id(message.id)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(16)
                    .frame(minHeight: viewport.size.height, alignment: .top)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: thread.messages.last?.id) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
    }

    private func toggleQuote(_ id: String) {
        if expandedQuotes.contains(id) { expandedQuotes.remove(id) }
        else { expandedQuotes.insert(id) }
    }

    private func isRemoteAllowed(for message: EmailMessage) -> Bool {
        allowRemoteThreadOverride || loadRemoteForMessage.contains(message.id) || prefs.isRemoteImagesAllowed(forSender: message.sender.address)
    }
}

private struct ThreadBubbleCard: View {
    let message: EmailMessage
    let accountColor: Color
    let collapseQuotes: Bool
    let isQuoteExpanded: Bool
    let toggleQuote: () -> Void
    let preferPlainText: Bool
    let allowRemoteImages: Bool
    let onAllowRemoteOnce: () -> Void
    let onAlwaysAllowSender: () -> Void
    let showRawHeaders: Bool

    var body: some View {
        if message.isFromMe {
            VStack(alignment: .trailing, spacing: 5) {
                Text(message.readablePlainText)
                    .foregroundStyle(.white)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(red: 0.13, green: 0.36, blue: 0.84), in: RoundedRectangle(cornerRadius: 16))
                if !message.attachments.isEmpty {
                    AttachmentStrip(attachments: message.attachments)
                }
                Text("You · \(message.sender.address) · \(message.formattedTime)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 40)
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    ParticipantAvatar(
                        name: message.sender.displayName,
                        tint: accountColor,
                        senderAddress: message.sender.address,
                        avatarSource: message.verificationReport.avatarSource,
                        size: 24
                    )
                    Text(message.sender.displayName)
                        .font(.callout.weight(.semibold))
                    if let auth = message.authStatus {
                        AuthBadgeView(auth: auth)
                    }
                    Spacer()
                    Text(message.formattedTime)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 12) {
                    MessageBodyContent(
                        message: message,
                        collapseQuotes: collapseQuotes,
                        isQuoteExpanded: isQuoteExpanded,
                        toggleQuote: toggleQuote,
                        preferPlainText: preferPlainText,
                        allowRemoteImages: allowRemoteImages,
                        onAllowRemoteOnce: onAllowRemoteOnce,
                        onAlwaysAllowSender: onAlwaysAllowSender
                    )

                    if !message.attachments.isEmpty {
                        AttachmentStrip(attachments: message.attachments)
                    }

                    if showRawHeaders && (!message.rawHeaders.isEmpty || message.rawSource != nil) {
                        RawHeadersInspector(headers: message.rawHeaders, rawSource: message.rawSource)
                    }
                }
                .padding(14)
                .background(
                    Color(nsColor: .textBackgroundColor).opacity(0.68),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08))
                }
            }
            .padding(.trailing, 32)
        }
    }
}

// MARK: - 2. Email View (Classic Document Layout)

struct EmailClassicContent: View {
    let thread: EmailThread
    let accountColor: Color
    let showSummary: Bool
    var generatedSummary: String? = nil
    var summaryError: String? = nil
    var summarizing: Bool = false
    let onHideSummary: () -> Void
    var allowRemoteThreadOverride: Bool = false
    var onAllowRemoteOnce: () -> Void = {}

    @Environment(EmailViewerPreferencesStore.self) private var prefs
    @State private var collapsedMessages: Set<String> = []
    @State private var expandedQuotes: Set<String> = []
    @State private var loadRemoteForMessage: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if showSummary && (summarizing || summaryError != nil || !(generatedSummary ?? thread.summary ?? "").isEmpty) {
                    SummaryBannerCard(
                        summary: generatedSummary ?? thread.summary ?? "",
                        summarizing: summarizing,
                        error: summaryError,
                        onHide: onHideSummary
                    )
                }

                ForEach(Array(thread.messages.enumerated()), id: \.element.id) { index, message in
                    let isLatest = index == thread.messages.count - 1
                    let isCollapsed = !isLatest && !collapsedMessages.contains("expanded:\(message.id)")

                    EmailDocumentCard(
                        message: message,
                        accountColor: accountColor,
                        isCollapsed: isCollapsed,
                        toggleCollapsed: {
                            let key = "expanded:\(message.id)"
                            if collapsedMessages.contains(key) { collapsedMessages.remove(key) }
                            else { collapsedMessages.insert(key) }
                        },
                        collapseQuotes: prefs.configuration.collapseQuotedHistory,
                        isQuoteExpanded: expandedQuotes.contains(message.id),
                        toggleQuote: {
                            if expandedQuotes.contains(message.id) { expandedQuotes.remove(message.id) }
                            else { expandedQuotes.insert(message.id) }
                        },
                        preferPlainText: prefs.configuration.preferPlainText,
                        allowRemoteImages: allowRemoteThreadOverride
                            || loadRemoteForMessage.contains(message.id)
                            || prefs.isRemoteImagesAllowed(forSender: message.sender.address),
                        onAllowRemoteOnce: {
                            loadRemoteForMessage.insert(message.id)
                            onAllowRemoteOnce()
                        },
                        onAlwaysAllowSender: { prefs.allowRemoteImages(forSender: message.sender.address) },
                        showRawHeaders: prefs.configuration.showRawHeaders
                    )
                }
            }
            .padding(16)
            .frame(maxWidth: 820)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct EmailDocumentCard: View {
    let message: EmailMessage
    let accountColor: Color
    let isCollapsed: Bool
    let toggleCollapsed: () -> Void
    let collapseQuotes: Bool
    let isQuoteExpanded: Bool
    let toggleQuote: () -> Void
    let preferPlainText: Bool
    let allowRemoteImages: Bool
    let onAllowRemoteOnce: () -> Void
    let onAlwaysAllowSender: () -> Void
    let showRawHeaders: Bool

    @State private var showFullRecipients = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Structured Email Header
            Button(action: toggleCollapsed) {
                HStack(alignment: .top, spacing: 10) {
                    ParticipantAvatar(
                        name: message.sender.displayName,
                        tint: message.isFromMe ? .blue : accountColor,
                        senderAddress: message.sender.address,
                        avatarSource: message.verificationReport.avatarSource,
                        size: 36
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(message.sender.displayName)
                                .font(.headline)
                            Text("<\(message.sender.address)>")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if let auth = message.authStatus {
                                AuthBadgeView(auth: auth)
                            }
                            Spacer()
                            Text(message.formattedTime)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }

                        if isCollapsed {
                            Text(message.readablePlainText)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            HStack(spacing: 6) {
                                Text("To: " + recipientSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                if !message.cc.isEmpty || message.to.count > 1 {
                                    Button(showFullRecipients ? "Less" : "Details") {
                                        showFullRecipients.toggle()
                                    }
                                    .buttonStyle(.link)
                                    .font(.caption)
                                }
                                if let unsub = message.listUnsubscribeURL {
                                    Spacer()
                                    Button("Unsubscribe") {
                                        NSWorkspace.shared.open(unsub)
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)
                                }
                            }
                        }
                    }
                }
                .padding(14)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !isCollapsed {
                if showFullRecipients {
                    VStack(alignment: .leading, spacing: 4) {
                        if !message.to.isEmpty {
                            Text("To: " + message.to.map(\.formatted).joined(separator: ", "))
                        }
                        if !message.cc.isEmpty {
                            Text("Cc: " + message.cc.map(\.formatted).joined(separator: ", "))
                        }
                        if !message.replyTo.isEmpty {
                            Text("Reply-To: " + message.replyTo.map(\.formatted).joined(separator: ", "))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
                }

                Divider()

                VStack(alignment: .leading, spacing: 14) {
                    MessageBodyContent(
                        message: message,
                        collapseQuotes: collapseQuotes,
                        isQuoteExpanded: isQuoteExpanded,
                        toggleQuote: toggleQuote,
                        preferPlainText: preferPlainText,
                        allowRemoteImages: allowRemoteImages,
                        onAllowRemoteOnce: onAllowRemoteOnce,
                        onAlwaysAllowSender: onAlwaysAllowSender
                    )

                    if !message.attachments.isEmpty {
                        AttachmentStrip(attachments: message.attachments)
                    }

                    if showRawHeaders && (!message.rawHeaders.isEmpty || message.rawSource != nil) {
                        RawHeadersInspector(headers: message.rawHeaders, rawSource: message.rawSource)
                    }
                }
                .padding(16)
            }
        }
        .background(
            Color(nsColor: .textBackgroundColor).opacity(0.68),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08))
        }
    }

    private var recipientSummary: String {
        if message.to.isEmpty { return "me" }
        return message.to.map(\.displayName).joined(separator: ", ")
    }
}

// MARK: - 3. Shared Body, Privacy Banners, Attachments, and Header Inspector

private struct MessageBodyContent: View {
    let message: EmailMessage
    let collapseQuotes: Bool
    let isQuoteExpanded: Bool
    let toggleQuote: () -> Void
    let preferPlainText: Bool
    let allowRemoteImages: Bool
    let onAllowRemoteOnce: () -> Void
    let onAlwaysAllowSender: () -> Void
    @Environment(AppSettingsStore.self) private var settings

    var body: some View {
        if message.hasHTML && !preferPlainText, let html = message.htmlBody, let sanitized = message.sanitizedHTML {
            VStack(alignment: .leading, spacing: 10) {
                // SEC-04: surface phishing signals in-line, not just in the trackers popover.
                if settings.privacy.warnOnSuspiciousLinks, !sanitized.suspiciousLinks.isEmpty {
                    SuspiciousLinksBanner(findings: sanitized.suspiciousLinks)
                }
                if sanitized.hasRemoteImages && !allowRemoteImages {
                    RemoteImagesPrivacyBanner(
                        senderDisplay: message.sender.displayName,
                        strippedTrackerCount: sanitized.strippedTrackerCount,
                        onLoadOnce: onAllowRemoteOnce,
                        onAlwaysAllow: onAlwaysAllowSender
                    )
                } else if sanitized.strippedTrackerCount > 0 {
                    Label("\(sanitized.strippedTrackerCount) tracking pixel(s) removed", systemImage: "shield.checkered")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HTMLMessageView(
                    rawHTML: html,
                    preSanitized: sanitized,
                    inlineImages: message.inlineImages,
                    allowRemoteImages: allowRemoteImages
                )
            }
        } else {
            let plain = message.readablePlainText
            if collapseQuotes {
                let split = QuotedHistoryParser.split(plain)
                VStack(alignment: .leading, spacing: 10) {
                    Text(split.primaryText)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if let quoted = split.quotedText {
                        Button(action: toggleQuote) {
                            Label(
                                isQuoteExpanded ? "Hide quoted text" : "Show quoted text",
                                systemImage: isQuoteExpanded ? "chevron.up" : "ellipsis"
                            )
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(.quaternary, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        if isQuoteExpanded {
                            Text(quoted)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .overlay(alignment: .leading) {
                                    Rectangle().fill(Color.secondary.opacity(0.45)).frame(width: 2)
                                }
                                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            } else {
                Text(plain)
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// SEC-04: in-line warning for links the sanitizer flagged (look-alike or
/// punycode domains). Lists the findings; nothing executes on tap.
private struct SuspiciousLinksBanner: View {
    let findings: [SuspiciousLinkFinding]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                expanded.toggle()
            } label: {
                Label(
                    "\(findings.count) link(s) look suspicious — review before clicking",
                    systemImage: "exclamationmark.triangle.fill"
                )
                .font(.caption.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.orange)
            .accessibilityLabel("Suspicious links detected. \(findings.count) links look suspicious. Review before clicking.")
            .accessibilityHint("Double-tap to show the flagged links.")

            if expanded {
                ForEach(findings) { finding in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(finding.url)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Text(finding.reason)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

private struct RemoteImagesPrivacyBanner: View {
    let senderDisplay: String
    let strippedTrackerCount: Int
    let onLoadOnce: () -> Void
    let onAlwaysAllow: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "photo.badge.exclamationmark")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("Remote images blocked to protect your privacy")
                    .font(.caption.weight(.semibold))
                if strippedTrackerCount > 0 {
                    Text("\(strippedTrackerCount) hidden tracker(s) stripped")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Load images", action: onLoadOnce)
                .controlSize(.small)
            Button("Always for \(senderDisplay)", action: onAlwaysAllow)
                .controlSize(.small)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).strokeBorder(.orange.opacity(0.25))
        }
    }
}

private struct AttachmentStrip: View {
    let attachments: [EmailAttachment]
    @State private var saveError: String?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { attachment in
                    HStack(spacing: 10) {
                        Image(systemName: iconName(for: attachment.mimeType))
                            .font(.title3)
                            .foregroundStyle(.blue)
                            .frame(width: 28, height: 34)
                            .background(.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))

                        VStack(alignment: .leading, spacing: 2) {
                            Text(attachment.filename)
                                .font(.callout.weight(.semibold))
                                .lineLimit(1)
                            Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.byteSize), countStyle: .file))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if attachment.data != nil {
                            Button {
                                saveAttachment(attachment)
                            } label: {
                                Image(systemName: "arrow.down.circle")
                            }
                            .buttonStyle(.borderless)
                            .help("Save attachment")
                        }
                    }
                    .padding(8)
                    .background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
        .alert("Couldn't save attachment", isPresented: Binding(
            get: { saveError != nil },
            set: { if !$0 { saveError = nil } }
        )) {
            Button("OK") { saveError = nil }
        } message: {
            Text(saveError ?? "")
        }
    }

    private func iconName(for mimeType: String) -> String {
        if mimeType.contains("pdf") { return "doc.richtext.fill" }
        if mimeType.hasPrefix("image/") { return "photo.fill" }
        return "doc.fill"
    }

    private func saveAttachment(_ attachment: EmailAttachment) {
        guard let data = attachment.data else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = attachment.filename
        if panel.runModal() == .OK, let url = panel.url {
            do { try data.write(to: url, options: .atomic) }
            catch { saveError = error.localizedDescription }
        }
    }
}

private struct RawHeadersInspector: View {
    let headers: [HeaderField]
    let rawSource: String?
    @State private var showSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Message Headers", systemImage: "text.alignleft")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if rawSource != nil {
                    Button(showSource ? "Show Parsed Headers" : "Show Raw Source") {
                        showSource.toggle()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
            ScrollView {
                if showSource, let rawSource {
                    Text(rawSource)
                        .font(.system(.caption2, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(headers) { header in
                            HStack(alignment: .top, spacing: 6) {
                                Text(header.name + ":")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(.secondary)
                                Text(header.value)
                                    .textSelection(.enabled)
                            }
                            .font(.system(.caption2, design: .monospaced))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxHeight: 150)
            .padding(8)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

private struct SummaryBannerCard: View {
    let summary: String
    var summarizing: Bool = false
    var error: String? = nil
    let onHide: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Summary", systemImage: "sparkles")
                    .font(.caption.bold())
                    .foregroundStyle(.blue)
                if summarizing {
                    ProgressView().controlSize(.mini)
                }
                Spacer()
                Button(action: onHide) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Hide summary")
            }
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            } else if !summary.isEmpty {
                Text(summary)
                    .lineSpacing(3)
            }
        }
        .padding(14)
        .background(
            Color(nsColor: .textBackgroundColor).opacity(0.68),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.primary.opacity(0.08))
        }
    }
}

private struct AuthBadgeView: View {
    let auth: MessageAuthStatus

    private var allPassed: Bool {
        auth.spf == "pass" && auth.dkim == "pass" && auth.dmarc == "pass"
    }

    var body: some View {
        Image(systemName: allPassed ? "checkmark.seal.fill" : "exclamationmark.shield")
            .font(.caption2)
            .foregroundStyle(allPassed ? .green : .orange)
            .help("SPF: \(auth.spf ?? "unknown") · DKIM: \(auth.dkim ?? "unknown") · DMARC: \(auth.dmarc ?? "unknown")")
    }
}
