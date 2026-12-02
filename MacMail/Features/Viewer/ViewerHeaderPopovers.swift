import AppKit
import MailCore
import SwiftUI

// MARK: - Verification & Delivery Popover (SPF / DKIM / DMARC / ARC / Hops)

struct VerificationPopoverView: View {
    let message: EmailMessage
    let report: EmailVerificationReport

    @State private var showTechnicalDetails = false

    private var titleText: String {
        if report.hasAuthenticationFailure {
            return report.replyToMismatch ? "Sender warning" : "Authentication warning"
        }
        return report.isVerifiedSender ? "Verified sender" : "Unverified sender"
    }

    private var explanationText: String {
        let origin = report.confirmedOriginDomain ?? report.fromDomain ?? message.sender.address
        if report.replyToMismatch {
            return "Replies to this message go to a different domain than \(origin). Double-check before replying."
        }
        if report.hasAuthenticationFailure {
            return "The receiving mail server could not confirm this message legitimately came from \(origin)."
        }
        if report.isVerifiedSender {
            return "The receiving mail server confirmed this message really comes from \(origin)."
        }
        return "This message does not include enough cryptographic headers to confirm it came from \(origin)."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(titleText)
                .font(.title3.weight(.semibold))

            Text(explanationText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !report.formattedAuthSummaryLine.isEmpty {
                Text(report.formattedAuthSummaryLine)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Checked on this Mac from the message's headers, sender and links. Nothing was sent anywhere.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if report.returnPath != nil || report.mailerClient != nil || report.messageID != nil || !report.receivedHops.isEmpty {
                DisclosureGroup("Header & delivery details", isExpanded: $showTechnicalDetails) {
                    VStack(alignment: .leading, spacing: 8) {
                        if let returnPath = report.returnPath {
                            metadataRow("Return-Path", returnPath)
                        }
                        if let client = report.mailerClient {
                            metadataRow("Mailer", client)
                        }
                        if let messageID = report.messageID {
                            metadataRow("Message-ID", messageID)
                        }
                        if !report.receivedHops.isEmpty {
                            Text("Delivery Hops (\(report.receivedHops.count))")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ScrollView {
                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(Array(report.receivedHops.enumerated()), id: \.offset) { idx, hop in
                                        Text("\(idx + 1). \(hop)")
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                            .frame(maxHeight: 96)
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(width: 356)
    }

    private func metadataRow(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.caption2, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(2)
        }
    }
}

// MARK: - Privacy & Tracker Defense Popover

struct TrackersPrivacyPopoverView: View {
    let sender: EmailParticipant
    let messages: [EmailMessage]
    let allowRemoteImages: Bool
    let onLoadRemoteOnce: () -> Void
    let onAlwaysAllowSender: () -> Void

    private var aggregated: (
        openGroups: [OpenTrackerGroup],
        clickGroups: [ClickTrackerGroup],
        cleanedLinksCount: Int,
        cleanedParams: [String],
        suspiciousLinks: [SuspiciousLinkFinding],
        remoteDomains: [String],
        hasRemoteImages: Bool
    ) {
        var openCounts: [String: (displayName: String, host: String, count: Int)] = [:]
        var clickCounts: [String: (displayName: String, host: String, count: Int)] = [:]
        var cleanedLinks = 0
        var params = Set<String>()
        var suspicious: [SuspiciousLinkFinding] = []
        var remoteDomains = Set<String>()
        var hasRemote = false

        for msg in messages {
            guard let res = msg.sanitizedHTML else { continue }
            if res.hasRemoteImages { hasRemote = true }
            remoteDomains.formUnion(res.remoteImageDomains)
            cleanedLinks += res.cleanedTrackingLinksCount
            params.formUnion(res.cleanedTrackingParams)
            suspicious.append(contentsOf: res.suspiciousLinks)

            for group in res.openTrackerGroups {
                var entry = openCounts[group.id] ?? (group.displayName, group.host, 0)
                entry.count += group.count
                openCounts[group.id] = entry
            }
            for group in res.clickTrackerGroups {
                var entry = clickCounts[group.id] ?? (group.displayName, group.host, 0)
                entry.count += group.count
                clickCounts[group.id] = entry
            }
        }

        return (
            openCounts.values.map { OpenTrackerGroup(displayName: $0.displayName, host: $0.host, count: $0.count) }.sorted { $0.count > $1.count },
            clickCounts.values.map { ClickTrackerGroup(displayName: $0.displayName, host: $0.host, count: $0.count) }.sorted { $0.count > $1.count },
            cleanedLinks,
            params.sorted(),
            suspicious,
            remoteDomains.sorted(),
            hasRemote
        )
    }

    var body: some View {
        let summary = aggregated

        VStack(alignment: .leading, spacing: 14) {
            Text("Tracking in this conversation")
                .font(.title3.weight(.semibold))

            if summary.openGroups.isEmpty && summary.clickGroups.isEmpty && summary.cleanedLinksCount == 0 && summary.suspiciousLinks.isEmpty {
                Text("No open-tracking pixels or click trackers were found in this conversation.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(summary.openGroups) { group in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "eye.slash")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.blue)
                                    .frame(width: 20, alignment: .center)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.displayName)
                                        .font(.callout.weight(.semibold))
                                    Text("\(group.count) open-tracking \(group.count == 1 ? "pixel" : "pixels") blocked · \(group.host)")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }

                        ForEach(summary.clickGroups) { group in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "arrow.triangle.turn.up.right.diamond")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 20, alignment: .center)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.displayName)
                                        .font(.callout.weight(.semibold))
                                    Text("\(group.count) \(group.count == 1 ? "link" : "links") routed through its click tracker (\(group.host)) — opening one is seen")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }

                        if summary.cleanedLinksCount > 0 {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "link.badge.plus")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.teal)
                                    .frame(width: 20, alignment: .center)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Tracking parameters stripped")
                                        .font(.callout.weight(.semibold))
                                    Text("\(summary.cleanedLinksCount) \(summary.cleanedLinksCount == 1 ? "link" : "links") cleaned (\(summary.cleanedParams.joined(separator: ", ")))")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }

                        ForEach(summary.suspiciousLinks) { link in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.orange)
                                    .frame(width: 20, alignment: .center)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Suspicious link")
                                        .font(.callout.weight(.semibold))
                                    Text(link.reason)
                                        .font(.callout)
                                        .foregroundStyle(.orange)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 280)
            }

            Text("Blocked even when remote images load, so the sender can't tell you opened this.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if summary.hasRemoteImages {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(allowRemoteImages ? "Remote images allowed" : "Remote images blocked")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !allowRemoteImages {
                            Button("Load once", action: onLoadRemoteOnce)
                                .controlSize(.small)
                            Button("Always for \(sender.displayName)", action: onAlwaysAllowSender)
                                .controlSize(.small)
                        }
                    }
                    if !summary.remoteDomains.isEmpty {
                        Text(summary.remoteDomains.joined(separator: ", "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 356)
    }
}

// MARK: - Unsubscribe, Snooze, and Sender Popovers

struct UnsubscribePopoverView: View {
    let senderName: String
    let report: EmailVerificationReport
    let onOneClick: (URL) async throws -> Void
    let onMailto: (URL) -> Void

    @State private var working = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Unsubscribe from \(senderName)", systemImage: "envelope.badge.minus")
                .font(.headline)

            if let listID = report.listID {
                Text(listID)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if let statusMessage {
                Label(statusMessage, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
            } else if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.red)
            }

            HStack {
                if let httpURL = report.unsubscribeHTTP {
                    if report.supportsOneClickUnsubscribe {
                        Button {
                            working = true
                            errorMessage = nil
                            Task {
                                defer { working = false }
                                do {
                                    try await onOneClick(httpURL)
                                    statusMessage = "One-click unsubscribe sent."
                                } catch {
                                    errorMessage = error.localizedDescription
                                }
                            }
                        } label: {
                            if working { ProgressView().controlSize(.small) }
                            else { Text("One-Click Unsubscribe") }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(working)
                    }
                    Button("Open Unsubscribe Page") {
                        NSWorkspace.shared.open(httpURL)
                        statusMessage = "Opened unsubscribe page in browser."
                    }
                }
                if let mailtoURL = report.unsubscribeMailto {
                    Button("Unsubscribe via Email") {
                        onMailto(mailtoURL)
                    }
                }
                if report.unsubscribeHTTP == nil && report.unsubscribeMailto == nil {
                    Text("No List-Unsubscribe header found in this message. Check the footer inside the email body.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(width: 340)
    }
}

struct SnoozePopoverView: View {
    let currentSnooze: Date?
    let onSelect: (Date?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Snooze conversation", systemImage: "clock")
                .font(.headline)
            if let currentSnooze {
                Text("Currently snoozed until \(currentSnooze.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            snoozeButton("Later today (+3 hours)", systemImage: "sun.max", date: Date.now.addingTimeInterval(3 * 3600))
            snoozeButton("Tomorrow morning (9:00 AM)", systemImage: "sunrise", date: nextMorning(daysAhead: 1))
            snoozeButton("Next week (Monday 9:00 AM)", systemImage: "calendar", date: nextMondayMorning())
            if currentSnooze != nil {
                Divider()
                Button("Remove snooze") { onSelect(nil) }
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .frame(width: 260)
    }

    private func snoozeButton(_ title: String, systemImage: String, date: Date) -> some View {
        Button { onSelect(date) } label: {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .padding(.vertical, 4)
    }

    private func nextMorning(daysAhead: Int) -> Date {
        let cal = Calendar.current
        let target = cal.date(byAdding: .day, value: daysAhead, to: .now) ?? .now
        return cal.date(bySettingHour: 9, minute: 0, second: 0, of: target) ?? target
    }

    private func nextMondayMorning() -> Date {
        let cal = Calendar.current
        let comps = DateComponents(hour: 9, minute: 0, weekday: 2)
        return cal.nextDate(after: .now, matching: comps, matchingPolicy: .nextTime) ?? Date.now.addingTimeInterval(7 * 86400)
    }
}

struct SenderDetailsPopoverView: View {
    let thread: EmailThread
    let message: EmailMessage?
    let report: EmailVerificationReport
    @Environment(EmailViewerPreferencesStore.self) private var prefs

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ParticipantAvatar(
                    name: thread.primarySender.displayName,
                    tint: .accentColor,
                    senderAddress: thread.primarySender.address,
                    avatarSource: report.avatarSource,
                    size: 40
                )
                VStack(alignment: .leading, spacing: 2) {
                    Text(thread.primarySender.displayName)
                        .font(.headline)
                    Text(thread.primarySender.address)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(thread.primarySender.address, forType: .string)
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .help("Copy email address")
            }

            Divider()

            if let message {
                if !message.to.isEmpty {
                    Text("To: " + message.to.map(\.formatted).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if !message.cc.isEmpty {
                    Text("Cc: " + message.cc.map(\.formatted).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if !message.replyTo.isEmpty {
                    Text("Reply-To: " + message.replyTo.map(\.formatted).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }

            if let senderRecord = LocalMailStore.shared.senderRecord(for: thread.primarySender.address) {
                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("First message received: \(senderRecord.firstReceivedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Messages from sender: \(senderRecord.messageCount)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let unsubscribedAt = senderRecord.unsubscribedAt {
                        Text("Unsubscribed: \(unsubscribedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.teal)
                    } else if let unsubURL = senderRecord.preferredUnsubscribeURL {
                        HStack(spacing: 6) {
                            Text("Unsubscribe:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Link(unsubURL.host ?? unsubURL.absoluteString, destination: unsubURL)
                                .font(.caption)
                                .lineLimit(1)
                        }
                    }
                }
            }

            Divider()

            HStack {
                Text("Layout for this sender")
                    .font(.callout)
                Spacer()
                Picker("Sender layout", selection: Binding(
                    get: { prefs.overrideMode(forSender: thread.primarySender.address) ?? .auto },
                    set: { prefs.setSenderOverride($0 == .auto ? nil : $0, forSender: thread.primarySender.address) }
                )) {
                    Text("Default").tag(EmailViewMode.auto)
                    Text("Message Thread").tag(EmailViewMode.thread)
                    Text("Email View").tag(EmailViewMode.email)
                }
                .labelsHidden()
                .frame(width: 145)
            }

            Toggle("Always load remote images from sender", isOn: Binding(
                get: { prefs.isRemoteImagesAllowed(forSender: thread.primarySender.address) },
                set: { prefs.allowRemoteImages(forSender: thread.primarySender.address, allowed: $0) }
            ))
            .font(.callout)
        }
        .padding(16)
        .frame(width: 340)
    }
}
