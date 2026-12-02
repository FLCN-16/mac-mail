import Foundation
import Testing
@testable import MailCore

@Suite("MailCore Viewer, MIME, and Sanitizer Tests")
struct MailCoreTests {
    @Test("Auto mode picks thread for multi-message conversations and email for HTML newsletters")
    @MainActor
    func autoModeResolutionAndOverrides() {
        let suiteName = "MailCoreTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = EmailViewerPreferencesStore(defaults: defaults)

        let multiMessageThread = EmailThread(
            id: "t1",
            accountName: "Work",
            subject: "Design review",
            primarySender: EmailParticipant(name: "Mira", address: "mira@example.com"),
            messages: [
                EmailMessage(id: "m1", sender: EmailParticipant(address: "mira@example.com"), subject: "Design review", textBody: "Thoughts?"),
                EmailMessage(id: "m2", sender: EmailParticipant(address: "you@example.com"), subject: "Re: Design review", isFromMe: true, textBody: "Looks great!")
            ]
        )
        let newsletterThread = EmailThread(
            id: "t2",
            accountName: "Personal",
            subject: "Weekly Dispatch",
            primarySender: EmailParticipant(name: "Dispatch", address: "news@example.com"),
            messages: [
                EmailMessage(
                    id: "m3",
                    sender: EmailParticipant(address: "news@example.com"),
                    subject: "Weekly Dispatch",
                    htmlBody: "<table><tr><td><img src=\"https://example.com/hero.jpg\">Hello</td></tr></table>"
                )
            ],
            category: "Promos",
            isNewsletterLike: true
        )

        // Default is .auto
        #expect(store.resolvedMode(for: multiMessageThread).mode == .thread)
        #expect(store.resolvedMode(for: newsletterThread).mode == .email)

        // Global switch to .email forces email view even on multi-message threads
        store.configuration.defaultMode = .email
        #expect(store.resolvedMode(for: multiMessageThread).mode == .email)

        // Sender override beats global default
        store.setSenderOverride(.thread, forSender: "mira@example.com")
        let senderResolved = store.resolvedMode(for: multiMessageThread)
        #expect(senderResolved.mode == .thread)
        #expect(senderResolved.source == .senderOverride("mira@example.com"))

        // Thread override beats sender override
        store.setThreadOverride(.email, forThread: "t1")
        let threadResolved = store.resolvedMode(for: multiMessageThread)
        #expect(threadResolved.mode == .email)
        #expect(threadResolved.source == .threadOverride)

        // Persistence check
        let reloaded = EmailViewerPreferencesStore(defaults: defaults)
        #expect(reloaded.configuration.defaultMode == .email)
        #expect(reloaded.overrideMode(forThread: "t1") == .email)
        #expect(reloaded.overrideMode(forSender: "mira@example.com") == .thread)
    }

    @Test("MIMEParser parses multipart message with RFC 2047 subject, QP text, HTML, cid inline image, and sanitized attachment")
    func mimeParserMultipart() {
        let raw = """
        From: =?UTF-8?B?TWlyYSBQYXRlbA==?= <mira@example.com>
        To: You <you@example.com>
        Subject: =?UTF-8?Q?Q4_Proofs_=E2=80=94_Ready?=
        Date: Thu, 26 Nov 2026 09:41:00 +0000
        Authentication-Results: mx.example.com; spf=pass; dkim=pass; dmarc=pass
        List-Unsubscribe: <https://example.com/unsub?id=1>
        Content-Type: multipart/mixed; boundary="outer"

        --outer
        Content-Type: multipart/related; boundary="rel"

        --rel
        Content-Type: multipart/alternative; boundary="alt"

        --alt
        Content-Type: text/plain; charset="utf-8"
        Content-Transfer-Encoding: quoted-printable

        Hello=20world=21=0ACheck=20page=204.
        --alt
        Content-Type: text/html; charset="utf-8"
        Content-Transfer-Encoding: quoted-printable

        <p>Hello world!</p><img src=3D"cid:logo@example.com">
        --alt--

        --rel
        Content-Type: image/png
        Content-Transfer-Encoding: base64
        Content-ID: <logo@example.com>

        iVBORw0KGgo=
        --rel--

        --outer
        Content-Type: application/pdf; name="../../secret/proof.pdf"
        Content-Transfer-Encoding: attachment
        Content-Disposition: attachment; filename="../../secret/proof.pdf"

        JVBERi0xLjQ=
        --outer--
        """

        let parsed = MIMEParser.parse(rawString: raw)
        #expect(parsed.from?.name == "Mira Patel")
        #expect(parsed.from?.address == "mira@example.com")
        #expect(parsed.subject == "Q4 Proofs — Ready")
        #expect(parsed.textBody?.contains("Hello world!") == true)
        #expect(parsed.htmlBody?.contains("cid:logo@example.com") == true)
        #expect(parsed.inlineImages["logo@example.com"]?.mimeType == "image/png")
        #expect(parsed.attachments.count == 1)
        #expect(parsed.attachments.first?.filename == "proof.pdf") // traversal stripped
        #expect(parsed.authStatus == MessageAuthStatus(spf: "pass", dkim: "pass", dmarc: "pass"))
        #expect(parsed.listUnsubscribeURL == URL(string: "https://example.com/unsub?id=1"))
    }

    @Test("HTMLSanitizer strips scripts/trackers, rewrites cid:, cleans outbound URLs, and derives plain text")
    func htmlSanitizerAndTrackerDefense() {
        let malicious = """
        <div>
          <script>alert('xss')</script>
          <iframe src="https://evil.test"></iframe>
          <p onclick="steal()">Hello &amp; welcome&#39;s!</p>
          <a href="javascript:alert(1)">Bad link</a>
          <a href="https://example.com/article?utm_source=mail&id=42&fbclid=xyz">Good link</a>
          <img src="cid:hero-1@mail">
          <img src="https://tracker.test/open.gif" width="1" height="1">
          <img src="https://cdn.example.com/photo.jpg" width="600">
        </div>
        """

        let sanitized = HTMLSanitizer.sanitize(malicious)
        #expect(!sanitized.htmlDocument.contains("<script"))
        #expect(!sanitized.htmlDocument.contains("<iframe"))
        #expect(!sanitized.htmlDocument.contains("onclick"))
        #expect(!sanitized.htmlDocument.contains("javascript:alert"))
        #expect(sanitized.strippedTrackerCount == 1)
        #expect(sanitized.referencedContentIDs.contains("hero-1@mail"))
        #expect(sanitized.htmlDocument.contains("macmail-cid://inline/hero-1@mail"))
        #expect(sanitized.hasRemoteImages == true)

        let plain = HTMLSanitizer.plainText(from: "<p>Hello &amp; welcome&#39;s!</p><br><p>Line 2</p>")
        #expect(plain.contains("Hello & welcome's!"))
        #expect(plain.contains("Line 2"))

        let dirtyURL = URL(string: "https://xn--exmple-cua.com/path?utm_source=nl&keep=1&gclid=abc")!
        let (cleanURL, suspicious) = HTMLSanitizer.cleanOutboundURL(dirtyURL)
        #expect(cleanURL.absoluteString == "https://xn--exmple-cua.com/path?keep=1")
        #expect(suspicious == true)

        // Detailed tracker & link cleaning telemetry
        let vendorHTML = """
        <a href="https://shop.example.com/item?utm_medium=email&fbclid=999">https://bank.example.com</a>
        <img src="https://u123.ct.sendgrid.net/wf/open?upn=abc" width="1" height="1">
        <img src="https://cdn.example.com/banner.png">
        """
        let detailed = HTMLSanitizer.sanitize(vendorHTML)
        #expect(detailed.detectedTrackers.count == 1)
        #expect(detailed.detectedTrackers.first?.vendor == "SendGrid")
        #expect(detailed.cleanedTrackingLinksCount == 1)
        #expect(detailed.cleanedTrackingParams.contains("utm_medium"))
        #expect(detailed.cleanedTrackingParams.contains("fbclid"))
        #expect(detailed.remoteImageDomains == ["cdn.example.com"])
        #expect(detailed.suspiciousLinks.count == 1)
    }

    @Test("EmailHeaderAnalyzer parses SPF/DKIM/DMARC, Reply-To mismatch, Received hops, and One-Click Unsubscribe")
    func headerAnalyzerVerification() {
        let headers = [
            HeaderField(name: "Authentication-Results", value: "mx.google.com; dkim=pass header.d=mint.com; spf=pass smtp.mailfrom=bounce@mint.com; dmarc=pass (p=REJECT); arc=pass"),
            HeaderField(name: "Return-Path", value: "<bounce@mailer.mint.com>"),
            HeaderField(name: "List-Id", value: "Mint Weekly <weekly.mint.com>"),
            HeaderField(name: "List-Unsubscribe", value: "<mailto:unsub@mint.com>, <https://mint.com/unsub?t=1>"),
            HeaderField(name: "List-Unsubscribe-Post", value: "List-Unsubscribe=One-Click"),
            HeaderField(name: "X-Mailer", value: "MintMailEngine 2.1"),
            HeaderField(name: "Received", value: "from relay1.mint.com by mx.google.com with ESMTPS")
        ]
        let report = EmailHeaderAnalyzer.analyze(
            headers: headers,
            fromAddress: "newsletter@mint.com",
            replyToAddresses: ["reply@mint.com"]
        )
        #expect(report.isVerifiedSender == true)
        #expect(report.spf == .pass)
        #expect(report.dkim == .pass)
        #expect(report.dkimDomain == "mint.com")
        #expect(report.dmarc == .pass)
        #expect(report.supportsOneClickUnsubscribe == true)
        #expect(report.unsubscribeHTTP == URL(string: "https://mint.com/unsub?t=1"))
        #expect(report.unsubscribeMailto == URL(string: "mailto:unsub@mint.com"))
        #expect(report.receivedHops.count == 1)
        #expect(report.replyToMismatch == false)

        let spoofReport = EmailHeaderAnalyzer.analyze(
            headers: headers,
            fromAddress: "security@mint.com",
            replyToAddresses: ["attacker@evil.test"]
        )
        #expect(spoofReport.replyToMismatch == true)
        #expect(spoofReport.isVerifiedSender == false)
    }

    @Test("EmailHeaderAnalyzer extracts avatar from Face, BIMI-Indicator, BIMI-Location, and X-Image-Url headers")
    func headerAvatarExtraction() {
        let svgB64 = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"64\" height=\"64\"></svg>".utf8).base64EncodedString()
        let bimiIndicatorReport = EmailHeaderAnalyzer.analyze(
            headers: [HeaderField(name: "BIMI-Indicator", value: svgB64)],
            fromAddress: "mint@example.com"
        )
        if case .embedded(let data, let mime) = bimiIndicatorReport.avatarSource {
            #expect(mime == "image/svg+xml")
            #expect(String(data: data, encoding: .utf8)?.contains("<svg") == true)
        } else {
            Issue.record("Expected embedded BIMI-Indicator avatar")
        }

        let bimiLocationReport = EmailHeaderAnalyzer.analyze(
            headers: [HeaderField(name: "BIMI-Location", value: "v=BIMI1; l=https://mint.com/logo.svg; a=https://mint.com/cert.pem")],
            fromAddress: "mint@mint.com"
        )
        #expect(bimiLocationReport.avatarSource == .url(URL(string: "https://mint.com/logo.svg")!))

        let xImageReport = EmailHeaderAnalyzer.analyze(
            headers: [HeaderField(name: "X-Image-Url", value: "https://cdn.example.com/avatar.png")],
            fromAddress: "user@example.com"
        )
        #expect(xImageReport.avatarSource == .url(URL(string: "https://cdn.example.com/avatar.png")!))
    }

    @Test("Multi-DKIM clauses and grouped open/click tracker detection match expected telemetry")
    func multiDKIMAndGroupedTrackers() {
        let authHeader = "mx.google.com; dkim=pass header.d=update.global.goniyomx.com; dkim=pass header.d=sendgrid.info; spf=pass smtp.mailfrom=bounces@em131.update.global.goniyomx.com; dmarc=pass (p=REJECT) header.from=goniyomx.com"
        let report = EmailHeaderAnalyzer.analyze(
            headers: [HeaderField(name: "Authentication-Results", value: authHeader)],
            fromAddress: "hello@goniyomx.com"
        )
        #expect(report.isVerifiedSender == true)
        #expect(report.confirmedOriginDomain == "goniyomx.com")
        #expect(report.formattedAuthSummaryLine == "DKIM pass · update.global.goniyomx.com · DKIM pass · sendgrid.info · SPF pass · em131.update.global.goniyomx.com · DMARC pass · goniyomx.com")

        let html = """
        <img src="https://fwybfgv.stripocdn.email/p1.png" width="1" height="1">
        <img src="https://fwybfgv.stripocdn.email/p2.png" width="1" height="1">
        <img src="https://u32581365.ct.sendgrid.net/wf/open?upn=abc" width="1" height="1">
        <a href="https://u32581365.ct.sendgrid.net/ls/click?upn=1">Link 1</a>
        <a href="https://u32581365.ct.sendgrid.net/ls/click?upn=2">Link 2</a>
        """
        let res = HTMLSanitizer.sanitize(html)
        #expect(res.openTrackerGroups.count == 2)
        #expect(res.openTrackerGroups.first?.displayName == "stripocdn.email")
        #expect(res.openTrackerGroups.first?.count == 2)
        #expect(res.clickTrackerGroups.count == 1)
        #expect(res.clickTrackerGroups.first?.displayName == "SendGrid")
        #expect(res.clickTrackerGroups.first?.host == "u32581365.ct.sendgrid.net")
        #expect(res.clickTrackerGroups.first?.count == 2)
    }

    @Test("QuotedHistoryParser splits reply attribution and quoted lines")
    func quotedHistorySplitting() {
        let body = """
        Approved — let's lock Thursday.

        On Wed, Nov 25, 2026 at 5:10 PM, Mira Patel <mira@example.com> wrote:
        > Can you confirm by Thursday?
        """
        let split = QuotedHistoryParser.split(body)
        #expect(split.primaryText == "Approved — let's lock Thursday.")
        #expect(split.quotedText?.contains("Can you confirm by Thursday?") == true)
    }
}
