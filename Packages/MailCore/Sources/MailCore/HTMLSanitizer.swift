import Foundation
#if canImport(os)
import os
#endif

public enum TrackerCategory: String, Codable, Equatable, Sendable {
    case oneByOnePixel
    case hiddenElement
    case knownTrackerBeacon

    public var label: String {
        switch self {
        case .oneByOnePixel: "1×1 Tracking Pixel"
        case .hiddenElement: "Hidden Tracking Element"
        case .knownTrackerBeacon: "Known Analytics Beacon"
        }
    }
}

public struct DetectedTracker: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: String
    public let domain: String
    public let vendor: String?
    public let category: TrackerCategory
    public let wasStripped: Bool

    public init(id: String = UUID().uuidString, url: String, domain: String, vendor: String? = nil, category: TrackerCategory, wasStripped: Bool) {
        self.id = id
        self.url = url
        self.domain = domain
        self.vendor = vendor
        self.category = category
        self.wasStripped = wasStripped
    }
}

public struct OpenTrackerGroup: Identifiable, Equatable, Sendable {
    public var id: String { "\(displayName)|\(host)" }
    public let displayName: String
    public let host: String
    public let count: Int

    public init(displayName: String, host: String, count: Int) {
        self.displayName = displayName
        self.host = host
        self.count = count
    }
}

public struct ClickTrackerGroup: Identifiable, Equatable, Sendable {
    public var id: String { "\(displayName)|\(host)" }
    public let displayName: String
    public let host: String
    public let count: Int

    public init(displayName: String, host: String, count: Int) {
        self.displayName = displayName
        self.host = host
        self.count = count
    }
}

public struct SuspiciousLinkFinding: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: String
    public let reason: String

    public init(id: String = UUID().uuidString, url: String, reason: String) {
        self.id = id
        self.url = url
        self.reason = reason
    }
}

/// Output of `HTMLSanitizer.sanitize(_:)` ready for isolated `WKWebView` presentation
/// along with detailed tracker, link-cleaning, and phishing telemetry.
public struct SanitizedHTMLResult: Equatable, Sendable {
    public let htmlDocument: String
    public let sanitizedBodyFragment: String
    public let hasRemoteImages: Bool
    public let strippedTrackerCount: Int
    public let referencedContentIDs: Set<String>
    public let detectedTrackers: [DetectedTracker]
    public let remoteImageDomains: [String]
    public let cleanedTrackingLinksCount: Int
    public let cleanedTrackingParams: [String]
    public let suspiciousLinks: [SuspiciousLinkFinding]
    public let openTrackerGroups: [OpenTrackerGroup]
    public let clickTrackerGroups: [ClickTrackerGroup]

    public init(
        htmlDocument: String,
        sanitizedBodyFragment: String,
        hasRemoteImages: Bool,
        strippedTrackerCount: Int,
        referencedContentIDs: Set<String>,
        detectedTrackers: [DetectedTracker] = [],
        remoteImageDomains: [String] = [],
        cleanedTrackingLinksCount: Int = 0,
        cleanedTrackingParams: [String] = [],
        suspiciousLinks: [SuspiciousLinkFinding] = [],
        openTrackerGroups: [OpenTrackerGroup] = [],
        clickTrackerGroups: [ClickTrackerGroup] = []
    ) {
        self.htmlDocument = htmlDocument
        self.sanitizedBodyFragment = sanitizedBodyFragment
        self.hasRemoteImages = hasRemoteImages
        self.strippedTrackerCount = strippedTrackerCount
        self.referencedContentIDs = referencedContentIDs
        self.detectedTrackers = detectedTrackers
        self.remoteImageDomains = remoteImageDomains
        self.cleanedTrackingLinksCount = cleanedTrackingLinksCount
        self.cleanedTrackingParams = cleanedTrackingParams
        self.suspiciousLinks = suspiciousLinks
        self.openTrackerGroups = openTrackerGroups
        self.clickTrackerGroups = clickTrackerGroups
    }

    public var totalPrivacyFindingsCount: Int {
        detectedTrackers.count + cleanedTrackingLinksCount + clickTrackerGroups.reduce(0) { $0 + $1.count } + suspiciousLinks.count
    }
}

/// Decodes HTML entities and converts untrusted email HTML into sanitized `WKWebView` HTML or readable plain text.
public enum HTMLSanitizer {
    public static let inlineScheme = "macmail-cid"

    private static let trackingParameters: Set<String> = [
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content",
        "utm_id", "fbclid", "gclid", "dclid", "mc_cid", "mc_eid", "igshid",
        "vero_id", "mkt_tok", "_hsenc", "_hsmi", "oly_anon_id", "oly_enc_id"
    ]

    private static let knownTrackerVendors: [(needle: String, vendor: String)] = [
        ("sendgrid.net", "SendGrid"),
        ("sendgrid.info", "SendGrid"),
        ("list-manage.com", "Mailchimp"),
        ("mailchimp.com", "Mailchimp"),
        ("t.sidekickopen", "HubSpot"),
        ("hubspot", "HubSpot"),
        ("hs-analytics", "HubSpot"),
        ("klaviyo", "Klaviyo"),
        ("customeriomail", "Customer.io"),
        ("customer.io", "Customer.io"),
        ("mailgun", "Mailgun"),
        ("pstmrk.it", "Postmark"),
        ("postmarkapp", "Postmark"),
        ("createsend", "Campaign Monitor"),
        ("cmail", "Campaign Monitor"),
        ("constantcontact", "Constant Contact"),
        ("pardot", "Salesforce Pardot"),
        ("marketo", "Marketo"),
        ("mixpanel", "Mixpanel"),
        ("intercom", "Intercom"),
        ("mailtrack", "Mailtrack"),
        ("yesware", "Yesware"),
        ("mandrillapp", "Mandrill"),
        ("awstrack.me", "Amazon SES"),
        ("iterable.com", "Iterable")
    ]

    private static let clickTrackerPathHints: [String] = [
        "/ls/click", "/wf/click", "/track/click", "/l0/", "/c/", "/click?", "ct.sendgrid.net",
        "awstrack.me", "pstmrk.it", "mandrillapp.com/track/click", "list-manage.com/track/click",
        "hubspotlinks", "trk.klaviyomail", "links.iterable.com", "wizrocketmail.net", "cmail"
    ]

    private final class CacheState: @unchecked Sendable {
        var entries: [String: SanitizedHTMLResult] = [:]
        var order: [String] = []
    }

    private static let cacheLock = MailLock(initialState: CacheState())
    private static let maxCacheEntries = 64

    private enum Regex {
        static let stripWithContents: [String: NSRegularExpression] = {
            let tags = ["script", "noscript", "iframe", "object", "embed", "form", "svg", "style", "head"]
            var dict: [String: NSRegularExpression] = [:]
            for tag in tags {
                if let regex = try? NSRegularExpression(pattern: #"(?is)<\s*\#(tag)\b[^>]*>.*?<\s*/\s*\#(tag)\s*>"#) {
                    dict[tag] = regex
                }
            }
            return dict
        }()

        static let stripVoid: [String: NSRegularExpression] = {
            let tags = ["base", "link", "meta"]
            var dict: [String: NSRegularExpression] = [:]
            for tag in tags {
                if let regex = try? NSRegularExpression(pattern: #"(?is)<\s*\#(tag)\b[^>]*>"#) {
                    dict[tag] = regex
                }
            }
            return dict
        }()

        static let eventDoubleQuote = try! NSRegularExpression(pattern: #"(?is)\s+on[a-z]+\s*=\s*"[^"]*""#)
        static let eventSingleQuote = try! NSRegularExpression(pattern: #"(?is)\s+on[a-z]+\s*=\s*'[^']*'"#)
        static let eventUnquoted = try! NSRegularExpression(pattern: #"(?is)\s+on[a-z]+\s*=\s*[^\s>]+"#)

        static let unsafeDoubleQuote = try! NSRegularExpression(pattern: #"(?is)(href|src|action)\s*=\s*"\s*(javascript|vbscript):[^"]*""#)
        static let unsafeSingleQuote = try! NSRegularExpression(pattern: #"(?is)(href|src|action)\s*=\s*'\s*(javascript|vbscript):[^']*'"#)
        static let unsafeDataHTML = try! NSRegularExpression(pattern: #"(?is)(href|src)\s*=\s*"\s*data:text/html[^"]*""#)

        static let imgTag = try! NSRegularExpression(pattern: #"(?is)<img\b[^>]*>"#)
        static let anchorTag = try! NSRegularExpression(pattern: #"(?is)<a\b([^>]*)>(.*?)</a>"#)
        static let srcAttr = try! NSRegularExpression(pattern: #"(?is)\bsrc\s*=\s*(?:"([^"]*)"|'([^']*)')"#)
        static let hrefAttr = try! NSRegularExpression(pattern: #"(?is)\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')"#)
        static let remoteImgDomains = try! NSRegularExpression(pattern: #"(?is)<img\b[^>]*\bsrc\s*=\s*["'](https?://[^"']+)["']"#)
        static let rewriteCID = try! NSRegularExpression(pattern: #"(?is)src\s*=\s*(["'])cid:([^"']+)\1"#)
        static let detectsRemote = try! NSRegularExpression(pattern: #"(?is)(<img\b[^>]*\bsrc\s*=\s*["']https?://|url\(\s*["']?https?://)"#)

        static let brTag = try! NSRegularExpression(pattern: #"(?is)<br\s*/?>"#)
        static let blockEndTag = try! NSRegularExpression(pattern: #"(?is)</(p|div|li|tr|h[1-6]|blockquote)>"#)
        static let liTag = try! NSRegularExpression(pattern: #"(?is)<li[^>]*>"#)
        static let anyTag = try! NSRegularExpression(pattern: #"<[^>]+>"#)
        static let trailingHorizontalSpace = try! NSRegularExpression(pattern: #"[ \t]+\n"#)
        static let multiNewline = try! NSRegularExpression(pattern: #"\n{3,}"#)
        static let decEntity = try! NSRegularExpression(pattern: #"&#([0-9]{1,7});"#)
        static let hexEntity = try! NSRegularExpression(pattern: #"&#x([0-9a-fA-F]{1,6});"#)
    }

    public static func sanitize(_ rawHTML: String) -> SanitizedHTMLResult {
        if rawHTML.utf8.count <= 2_000_000 {
            if let cached = cacheLock.withLock({ state -> SanitizedHTMLResult? in
                guard let hit = state.entries[rawHTML] else { return nil }
                if state.order.last != rawHTML, let idx = state.order.firstIndex(of: rawHTML) {
                    state.order.remove(at: idx)
                    state.order.append(rawHTML)
                }
                return hit
            }) {
                return cached
            }
        }

        var html = rawHTML
        for tag in ["script", "noscript", "iframe", "object", "embed", "form", "svg"] {
            html = stripTagWithContents(tag, in: html)
        }
        html = stripVoidTags(["base", "link", "meta"], in: html)
        html = stripEventHandlers(in: html)
        html = neutralizeUnsafeSchemes(in: html)

        // Strip 1x1 / hidden / known-tracker pixels and collect telemetry.
        let (pixelCleaned, detectedTrackers) = stripAndInspectTrackers(in: html)
        html = pixelCleaned
        let strippedCount = detectedTrackers.filter(\.wasStripped).count

        // Clean tracking params on embedded links + scan for click-tracking redirectors & phishing links.
        let (linkCleaned, cleanedLinksCount, cleanedParams, suspiciousLinks, clickGroups) = sanitizeLinks(in: html)
        html = linkCleaned

        let openGroups = groupOpenTrackers(detectedTrackers)

        // Rewrite cid: references to internal scheme handled by custom WKURLSchemeHandler.
        let (cidRewritten, cids) = rewriteContentIDs(in: html)
        html = cidRewritten

        let remoteDomains = extractRemoteImageDomains(in: html)
        let hasRemoteImages = !remoteDomains.isEmpty || detectsRemoteImageResources(in: html)

        let document = """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <meta name="color-scheme" content="light dark">
        <style>
          :root { color-scheme: light dark; }
          html, body {
            margin: 0;
            padding: 0;
            font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif;
            font-size: 13.5px;
            line-height: 1.55;
            color: -apple-system-label;
            background: transparent;
            overflow-wrap: break-word;
            word-break: break-word;
          }
          body { padding: 2px 0; }
          img { max-width: 100%; height: auto; }
          table { max-width: 100% !important; }
          pre, code { white-space: pre-wrap; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; }
          blockquote {
            margin: 10px 0;
            padding-left: 12px;
            border-left: 2.5px solid rgba(128, 128, 128, 0.45);
            opacity: 0.84;
          }
          a { color: -apple-system-blue; }
        </style>
        </head>
        <body dir="auto">
        \(html)
        </body>
        </html>
        """

        let result = SanitizedHTMLResult(
            htmlDocument: document,
            sanitizedBodyFragment: html,
            hasRemoteImages: hasRemoteImages,
            strippedTrackerCount: strippedCount,
            referencedContentIDs: cids,
            detectedTrackers: detectedTrackers,
            remoteImageDomains: remoteDomains,
            cleanedTrackingLinksCount: cleanedLinksCount,
            cleanedTrackingParams: cleanedParams,
            suspiciousLinks: suspiciousLinks,
            openTrackerGroups: openGroups,
            clickTrackerGroups: clickGroups
        )

        if rawHTML.utf8.count <= 2_000_000 {
            cacheLock.withLock { state in
                if state.entries[rawHTML] == nil {
                    state.order.append(rawHTML)
                    if state.order.count > maxCacheEntries {
                        let evicted = state.order.removeFirst()
                        state.entries.removeValue(forKey: evicted)
                    }
                }
                state.entries[rawHTML] = result
            }
        }

        return result
    }

    /// Derives readable plain text from an HTML message when `text/plain` is absent.
    public static func plainText(from rawHTML: String) -> String {
        var text = rawHTML
        for tag in ["script", "style", "head", "noscript"] {
            text = stripTagWithContents(tag, in: text)
        }
        text = replace(Regex.brTag, in: text, with: "\n")
        text = replace(Regex.blockEndTag, in: text, with: "\n")
        text = replace(Regex.liTag, in: text, with: "• ")
        text = replace(Regex.anyTag, in: text, with: "")
        text = decodeHTMLEntities(text)
        text = replace(Regex.trailingHorizontalSpace, in: text, with: "\n")
        text = replace(Regex.multiNewline, in: text, with: "\n\n")
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func decodeHTMLEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        let named: [String: String] = [
            "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"",
            "&apos;": "'", "&#39;": "'", "&nbsp;": " ", "&mdash;": "—",
            "&ndash;": "–", "&hellip;": "…", "&lsquo;": "‘", "&rsquo;": "’",
            "&ldquo;": "“", "&rdquo;": "”", "&bull;": "•", "&copy;": "©"
        ]
        var output = input
        for (entity, replacement) in named {
            output = output.replacingOccurrences(of: entity, with: replacement, options: .caseInsensitive)
        }
        if output.contains("&#") {
            let decMatches = Regex.decEntity.matches(in: output, range: NSRange(output.startIndex..., in: output)).reversed()
            for m in decMatches {
                guard let full = Range(m.range, in: output),
                      let digits = Range(m.range(at: 1), in: output),
                      let code = UInt32(output[digits]),
                      let scalar = UnicodeScalar(code) else { continue }
                output.replaceSubrange(full, with: String(scalar))
            }
            let hexMatches = Regex.hexEntity.matches(in: output, range: NSRange(output.startIndex..., in: output)).reversed()
            for m in hexMatches {
                guard let full = Range(m.range, in: output),
                      let hex = Range(m.range(at: 1), in: output),
                      let code = UInt32(output[hex], radix: 16),
                      let scalar = UnicodeScalar(code) else { continue }
                output.replaceSubrange(full, with: String(scalar))
            }
        }
        return output
    }

    /// Cleans tracking parameters from outbound URLs while inspecting for Punycode look-alike domains.
    public static func cleanOutboundURL(_ url: URL) -> (cleanedURL: URL, isSuspiciousPunycode: Bool) {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return (url, false)
        }
        let encodedHost = components.percentEncodedHost ?? url.host(percentEncoded: true) ?? ""
        let decodedHost = components.host ?? ""
        let isPunycode = encodedHost.lowercased().contains("xn--")
            || url.absoluteString.lowercased().contains("xn--")
            || !decodedHost.allSatisfy(\.isASCII)
        if let items = components.queryItems, !items.isEmpty {
            let filtered = items.filter { !trackingParameters.contains($0.name.lowercased()) }
            components.queryItems = filtered.isEmpty ? nil : filtered
        }
        return (components.url ?? url, isPunycode)
    }

    // MARK: - Helpers

    private static func stripTagWithContents(_ tag: String, in html: String) -> String {
        guard let regex = Regex.stripWithContents[tag] else {
            return replaceRegex(#"(?is)<\s*\#(tag)\b[^>]*>.*?<\s*/\s*\#(tag)\s*>"#, in: html, with: "")
        }
        return replace(regex, in: html, with: "")
    }

    private static func stripVoidTags(_ tags: [String], in html: String) -> String {
        var result = html
        for tag in tags {
            if let regex = Regex.stripVoid[tag] {
                result = replace(regex, in: result, with: "")
            } else {
                result = replaceRegex(#"(?is)<\s*\#(tag)\b[^>]*>"#, in: result, with: "")
            }
        }
        return result
    }

    private static func stripEventHandlers(in html: String) -> String {
        var result = replace(Regex.eventDoubleQuote, in: html, with: "")
        result = replace(Regex.eventSingleQuote, in: result, with: "")
        result = replace(Regex.eventUnquoted, in: result, with: "")
        return result
    }

    private static func neutralizeUnsafeSchemes(in html: String) -> String {
        var result = replace(Regex.unsafeDoubleQuote, in: html, with: "$1=\"#blocked\"")
        result = replace(Regex.unsafeSingleQuote, in: result, with: "$1='#blocked'")
        result = replace(Regex.unsafeDataHTML, in: result, with: "$1=\"#blocked\"")
        return result
    }

    private static func stripAndInspectTrackers(in html: String) -> (String, [DetectedTracker]) {
        let regex = Regex.imgTag
        var output = html
        var findings: [DetectedTracker] = []
        let matches = regex.matches(in: output, range: NSRange(output.startIndex..., in: output)).reversed()
        for m in matches {
            guard let range = Range(m.range, in: output) else { continue }
            let rawTag = String(output[range])
            let tag = rawTag.lowercased()
            let src = extractAttribute("src", from: rawTag) ?? ""
            let domain = URL(string: src)?.host ?? ""
            let lowerSrc = src.lowercased()

            let isOneByOne = (tag.contains("width=\"1\"") || tag.contains("width='1'") || tag.contains("width=1") || tag.contains("width=\"0\"") || tag.contains("width:1px") || tag.contains("width: 1px"))
                && (tag.contains("height=\"1\"") || tag.contains("height='1'") || tag.contains("height=1") || tag.contains("height=\"0\"") || tag.contains("height:1px") || tag.contains("height: 1px"))
            let isHiddenPixel = tag.contains("display:none") || tag.contains("display: none")
                || tag.contains("visibility:hidden") || tag.contains("visibility: hidden")
            let vendorMatch = knownTrackerVendors.first { lowerSrc.contains($0.needle) }?.vendor
            let looksLikeOpenPath = lowerSrc.contains("/wf/open") || lowerSrc.contains("/track/open") || lowerSrc.contains("open.gif") || lowerSrc.contains("pixel.gif")

            if isOneByOne || isHiddenPixel || (vendorMatch != nil && looksLikeOpenPath) {
                let category: TrackerCategory = isHiddenPixel ? .hiddenElement : (isOneByOne ? .oneByOnePixel : .knownTrackerBeacon)
                findings.append(DetectedTracker(
                    url: src,
                    domain: domain.isEmpty ? "inline" : domain,
                    vendor: vendorMatch,
                    category: category,
                    wasStripped: true
                ))
                output.replaceSubrange(range, with: "")
            } else if let vendorMatch, lowerSrc.hasPrefix("http") {
                findings.append(DetectedTracker(
                    url: src,
                    domain: domain,
                    vendor: vendorMatch,
                    category: .knownTrackerBeacon,
                    wasStripped: false
                ))
            }
        }
        return (output, findings.reversed())
    }

    private static func sanitizeLinks(in html: String) -> (String, Int, [String], [SuspiciousLinkFinding], [ClickTrackerGroup]) {
        let regex = Regex.anchorTag
        var output = html
        var cleanedLinksCount = 0
        var paramNames: Set<String> = []
        var suspicious: [SuspiciousLinkFinding] = []
        var clickCounts: [String: (displayName: String, host: String, count: Int)] = [:]

        let matches = regex.matches(in: output, range: NSRange(output.startIndex..., in: output)).reversed()
        for m in matches {
            guard let attrsRange = Range(m.range(at: 1), in: output),
                  let textRange = Range(m.range(at: 2), in: output) else { continue }
            let attrs = String(output[attrsRange])
            let anchorText = plainText(from: String(output[textRange])).trimmingCharacters(in: .whitespacesAndNewlines)

            guard let hrefRangeInAttrs = findAttributeValueRange("href", in: attrs) else { continue }
            let rawHref = decodeHTMLEntities(String(attrs[hrefRangeInAttrs]))
            guard let url = URL(string: rawHref), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { continue }

            // Click-tracker detection
            let lowerFull = rawHref.lowercased()
            let host = (url.host ?? "").lowercased()
            if !host.isEmpty && clickTrackerPathHints.contains(where: { lowerFull.contains($0) }) {
                let vendor = knownTrackerVendors.first { lowerFull.contains($0.needle) }?.vendor
                let display = vendor ?? rootDomain(of: host)
                let key = "\(display)|\(host)"
                var entry = clickCounts[key] ?? (display, host, 0)
                entry.count += 1
                clickCounts[key] = entry
            }

            // Clean tracking parameters
            if var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
               let items = comps.queryItems, !items.isEmpty {
                let removed = items.filter { trackingParameters.contains($0.name.lowercased()) }.map { $0.name.lowercased() }
                if !removed.isEmpty {
                    cleanedLinksCount += 1
                    paramNames.formUnion(removed)
                    let kept = items.filter { !trackingParameters.contains($0.name.lowercased()) }
                    comps.queryItems = kept.isEmpty ? nil : kept
                    if let cleanHref = comps.url?.absoluteString {
                        var updatedAttrs = attrs
                        updatedAttrs.replaceSubrange(hrefRangeInAttrs, with: cleanHref)
                        output.replaceSubrange(attrsRange, with: updatedAttrs)
                    }
                }
            }

            // Phishing / Punycode checks
            let (_, isPunycode) = cleanOutboundURL(url)
            if isPunycode {
                suspicious.append(SuspiciousLinkFinding(url: rawHref, reason: "Internationalized (Punycode) domain"))
            } else if let shownURL = URL(string: anchorText),
                      let shownHost = shownURL.host?.lowercased(),
                      let realHost = url.host?.lowercased(),
                      shownHost != realHost,
                      !realHost.hasSuffix("." + shownHost) {
                suspicious.append(SuspiciousLinkFinding(url: rawHref, reason: "Link text shows \(shownHost) but points to \(realHost)"))
            }
        }
        let clickGroups = clickCounts.values
            .map { ClickTrackerGroup(displayName: $0.displayName, host: $0.host, count: $0.count) }
            .sorted { $0.count > $1.count }
        return (output, cleanedLinksCount, paramNames.sorted(), suspicious.reversed(), clickGroups)
    }

    private static func groupOpenTrackers(_ trackers: [DetectedTracker]) -> [OpenTrackerGroup] {
        var counts: [String: (displayName: String, host: String, count: Int)] = [:]
        for tracker in trackers where tracker.wasStripped {
            let host = tracker.domain.lowercased()
            let display = tracker.vendor ?? rootDomain(of: host)
            let key = "\(display)|\(host)"
            var entry = counts[key] ?? (display, host, 0)
            entry.count += 1
            counts[key] = entry
        }
        return counts.values
            .map { OpenTrackerGroup(displayName: $0.displayName, host: $0.host, count: $0.count) }
            .sorted { $0.count > $1.count }
    }

    private static func rootDomain(of host: String) -> String {
        let parts = host.split(separator: ".")
        guard parts.count >= 2 else { return host }
        return parts.suffix(2).joined(separator: ".")
    }

    private static func extractAttribute(_ name: String, from tag: String) -> String? {
        guard let range = findAttributeValueRange(name, in: tag) else { return nil }
        return String(tag[range])
    }

    private static func findAttributeValueRange(_ name: String, in attrs: String) -> Range<String.Index>? {
        let regex: NSRegularExpression
        if name == "src" {
            regex = Regex.srcAttr
        } else if name == "href" {
            regex = Regex.hrefAttr
        } else if let compiled = try? NSRegularExpression(pattern: #"(?is)\b\#(name)\s*=\s*(?:"([^"]*)"|'([^']*)')"#) {
            regex = compiled
        } else {
            return nil
        }
        guard let match = regex.firstMatch(in: attrs, range: NSRange(attrs.startIndex..., in: attrs)) else {
            return nil
        }
        if match.range(at: 1).location != NSNotFound {
            return Range(match.range(at: 1), in: attrs)
        }
        if match.range(at: 2).location != NSNotFound {
            return Range(match.range(at: 2), in: attrs)
        }
        return nil
    }

    private static func extractRemoteImageDomains(in html: String) -> [String] {
        var domains: Set<String> = []
        for match in Regex.remoteImgDomains.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            if let r = Range(match.range(at: 1), in: html), let host = URL(string: String(html[r]))?.host?.lowercased() {
                domains.insert(host)
            }
        }
        return domains.sorted()
    }

    private static func rewriteContentIDs(in html: String) -> (String, Set<String>) {
        var output = html
        var ids: Set<String> = []
        let matches = Regex.rewriteCID.matches(in: output, range: NSRange(output.startIndex..., in: output)).reversed()
        for m in matches {
            guard let full = Range(m.range, in: output),
                  let quoteRange = Range(m.range(at: 1), in: output),
                  let cidRange = Range(m.range(at: 2), in: output) else { continue }
            let quote = String(output[quoteRange])
            let cid = String(output[cidRange]).trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            ids.insert(cid)
            let encoded = cid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? cid
            output.replaceSubrange(full, with: "src=\(quote)\(inlineScheme)://inline/\(encoded)\(quote)")
        }
        return (output, ids)
    }

    private static func detectsRemoteImageResources(in html: String) -> Bool {
        Regex.detectsRemote.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)) != nil
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with replacement: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
    }

    private static func replaceRegex(_ pattern: String, in text: String, with replacement: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
    }
}
