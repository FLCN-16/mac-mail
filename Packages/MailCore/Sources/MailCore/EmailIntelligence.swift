import Foundation

public enum EmailAvatarSource: Codable, Equatable, Sendable {
    case embedded(data: Data, mimeType: String)
    case url(URL)

    public var isSVG: Bool {
        switch self {
        case .embedded(_, let mimeType):
            mimeType.lowercased().contains("svg")
        case .url(let url):
            url.pathExtension.lowercased() == "svg"
        }
    }
}

public enum VerificationVerdict: String, Codable, Equatable, Sendable {
    case pass
    case fail
    case softfail
    case neutral
    case none
    case unknown

    public var displayTitle: String {
        switch self {
        case .pass: "Pass"
        case .fail: "Fail"
        case .softfail: "Softfail"
        case .neutral: "Neutral"
        case .none: "None"
        case .unknown: "Unavailable"
        }
    }

    public var isPassing: Bool { self == .pass }
    public var isFailure: Bool { self == .fail || self == .softfail }
}

public struct AuthVerificationClause: Codable, Equatable, Identifiable, Sendable {
    public var id: String { "\(method)|\(verdict.rawValue)|\(domain ?? "")" }
    public let method: String
    public let verdict: VerificationVerdict
    public let domain: String?

    public init(method: String, verdict: VerificationVerdict, domain: String? = nil) {
        self.method = method
        self.verdict = verdict
        self.domain = domain
    }

    public var formattedPill: String {
        if let domain, !domain.isEmpty {
            return "\(method) \(verdict.displayTitle.lowercased()) · \(domain)"
        }
        return "\(method) \(verdict.displayTitle.lowercased())"
    }
}

/// Structured security, authentication, routing, and list-management report derived from email headers.
public struct EmailVerificationReport: Codable, Equatable, Sendable {
    public let spf: VerificationVerdict
    public let spfDetail: String?
    public let dkim: VerificationVerdict
    public let dkimDomain: String?
    public let dmarc: VerificationVerdict
    public let dmarcPolicy: String?
    public let arc: VerificationVerdict
    public let authClauses: [AuthVerificationClause]
    public let fromDomain: String?
    public let returnPath: String?
    public let replyToMismatch: Bool
    public let returnPathMismatch: Bool
    public let receivedHops: [String]
    public let mailerClient: String?
    public let listID: String?
    public let unsubscribeHTTP: URL?
    public let unsubscribeMailto: URL?
    public let supportsOneClickUnsubscribe: Bool
    public let messageID: String?
    public let inReplyTo: String?
    public let references: [String]
    public let avatarSource: EmailAvatarSource?

    public init(
        spf: VerificationVerdict = .unknown,
        spfDetail: String? = nil,
        dkim: VerificationVerdict = .unknown,
        dkimDomain: String? = nil,
        dmarc: VerificationVerdict = .unknown,
        dmarcPolicy: String? = nil,
        arc: VerificationVerdict = .unknown,
        authClauses: [AuthVerificationClause] = [],
        fromDomain: String? = nil,
        returnPath: String? = nil,
        replyToMismatch: Bool = false,
        returnPathMismatch: Bool = false,
        receivedHops: [String] = [],
        mailerClient: String? = nil,
        listID: String? = nil,
        unsubscribeHTTP: URL? = nil,
        unsubscribeMailto: URL? = nil,
        supportsOneClickUnsubscribe: Bool = false,
        messageID: String? = nil,
        inReplyTo: String? = nil,
        references: [String] = [],
        avatarSource: EmailAvatarSource? = nil
    ) {
        self.spf = spf
        self.spfDetail = spfDetail
        self.dkim = dkim
        self.dkimDomain = dkimDomain
        self.dmarc = dmarc
        self.dmarcPolicy = dmarcPolicy
        self.arc = arc
        self.authClauses = authClauses
        self.fromDomain = fromDomain
        self.returnPath = returnPath
        self.replyToMismatch = replyToMismatch
        self.returnPathMismatch = returnPathMismatch
        self.receivedHops = receivedHops
        self.mailerClient = mailerClient
        self.listID = listID
        self.unsubscribeHTTP = unsubscribeHTTP
        self.unsubscribeMailto = unsubscribeMailto
        self.supportsOneClickUnsubscribe = supportsOneClickUnsubscribe
        self.messageID = messageID
        self.inReplyTo = inReplyTo
        self.references = references
        self.avatarSource = avatarSource
    }

    /// True when the sender passed DKIM or DMARC without authentication failures or Reply-To spoofing mismatch.
    public var isVerifiedSender: Bool {
        (dkim == .pass || dmarc == .pass) && !spf.isFailure && !dmarc.isFailure && !replyToMismatch
    }

    public var hasAuthenticationFailure: Bool {
        spf.isFailure || dkim.isFailure || dmarc.isFailure || replyToMismatch
    }

    public var hasUnsubscribeOption: Bool {
        unsubscribeHTTP != nil || unsubscribeMailto != nil
    }

    public var confirmedOriginDomain: String? {
        if let dmarcDomain = authClauses.first(where: { $0.method == "DMARC" && $0.verdict.isPassing })?.domain {
            return dmarcDomain
        }
        return fromDomain ?? dkimDomain
    }

    public var formattedAuthSummaryLine: String {
        if !authClauses.isEmpty {
            return authClauses.map(\.formattedPill).joined(separator: " · ")
        }
        var fallback: [String] = []
        if dkim != .unknown { fallback.append("DKIM \(dkim.displayTitle.lowercased())" + (dkimDomain.map { " · \($0)" } ?? "")) }
        if spf != .unknown { fallback.append("SPF \(spf.displayTitle.lowercased())") }
        if dmarc != .unknown { fallback.append("DMARC \(dmarc.displayTitle.lowercased())") }
        return fallback.joined(separator: " · ")
    }

    public var summaryBadgeText: String {
        if hasAuthenticationFailure {
            if replyToMismatch { return "Reply-To domain differs from From" }
            return "Authentication warning"
        }
        if isVerifiedSender {
            let passed = [
                spf == .pass ? "SPF" : nil,
                dkim == .pass ? "DKIM" : nil,
                dmarc == .pass ? "DMARC" : nil
            ].compactMap { $0 }
            return passed.isEmpty ? "Verified sender" : "Verified (\(passed.joined(separator: " · ")))"
        }
        if spf == .pass { return "SPF pass (no DKIM/DMARC)" }
        return "Unverified headers"
    }
}

/// Parses RFC 5322 headers (`Authentication-Results`, `ARC-Authentication-Results`, `Received-SPF`,
/// `DKIM-Signature`, `List-Unsubscribe`, `Received`, `Return-Path`, etc.) into `EmailVerificationReport`.
public enum EmailHeaderAnalyzer {
    public static func analyze(
        headers: [HeaderField],
        fromAddress: String,
        replyToAddresses: [String] = [],
        fallbackAuthStatus: MessageAuthStatus? = nil,
        fallbackUnsubscribeURL: URL? = nil
    ) -> EmailVerificationReport {
        var headerMap: [String: [String]] = [:]
        headerMap.reserveCapacity(headers.count)
        for field in headers {
            headerMap[field.name.lowercased(), default: []].append(field.value)
        }
        func values(named name: String) -> [String] {
            headerMap[name.lowercased()] ?? []
        }
        func firstValue(named name: String) -> String? {
            headerMap[name.lowercased()]?.first
        }

        let authHeaders = values(named: "Authentication-Results") + values(named: "ARC-Authentication-Results")
        let combinedAuth = authHeaders.joined(separator: "; ")

        var spf = parseVerdict(key: "spf", in: combinedAuth)
        var spfDetail = firstValue(named: "Received-SPF")
        if spf == .unknown, let receivedSPF = spfDetail {
            spf = parseReceivedSPF(receivedSPF)
        }
        if spf == .unknown, let fallback = fallbackAuthStatus?.spf {
            spf = verdict(from: fallback)
        }
        if spfDetail == nil {
            spfDetail = extractClause(key: "smtp.mailfrom", in: combinedAuth)
        }

        var dkim = parseVerdict(key: "dkim", in: combinedAuth)
        if dkim == .unknown, let fallback = fallbackAuthStatus?.dkim {
            dkim = verdict(from: fallback)
        }
        let dkimSig = firstValue(named: "DKIM-Signature")
        let dkimDomain = extractClause(key: "header.d", in: combinedAuth)
            ?? dkimSig.flatMap { extractDKIMTag("d", in: $0) }

        var dmarc = parseVerdict(key: "dmarc", in: combinedAuth)
        if dmarc == .unknown, let fallback = fallbackAuthStatus?.dmarc {
            dmarc = verdict(from: fallback)
        }
        let dmarcPolicy = extractClause(key: "p", in: combinedAuth)
            ?? extractParenDetail(after: "dmarc=", in: combinedAuth)

        let arc = parseVerdict(key: "arc", in: combinedAuth)

        let fromDomain = domain(of: fromAddress)
        let returnPathRaw = firstValue(named: "Return-Path")?
            .trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\n"))
        let returnPathDomain = returnPathRaw.flatMap(domain(of:))

        let replyDomains = replyToAddresses.compactMap(domain(of:))
        let replyToMismatch: Bool = {
            guard let fromDomain, !replyDomains.isEmpty else { return false }
            return replyDomains.contains { !domainsShareOrg($0, fromDomain) }
        }()
        let returnPathMismatch: Bool = {
            guard let fromDomain, let returnPathDomain else { return false }
            return !domainsShareOrg(returnPathDomain, fromDomain)
        }()

        let receivedHops = values(named: "Received").map { cleanHop($0) }.filter { !$0.isEmpty }
        let mailerClient = firstValue(named: "User-Agent") ?? firstValue(named: "X-Mailer")
        let listID = firstValue(named: "List-Id")
        let listUnsubscribe = firstValue(named: "List-Unsubscribe") ?? ""
        let unsubHTTP = extractURL(prefix: "https?://", in: listUnsubscribe) ?? fallbackUnsubscribeURL
        let unsubMailto = extractURL(prefix: "mailto:", in: listUnsubscribe)
        let oneClick = (firstValue(named: "List-Unsubscribe-Post") ?? "")
            .localizedCaseInsensitiveContains("One-Click")

        let messageID = firstValue(named: "Message-ID")
        let inReplyTo = firstValue(named: "In-Reply-To")
        let references = (firstValue(named: "References") ?? "")
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        let avatarSource = extractAvatarSource(firstValue: firstValue)
        let authClauses = extractAllAuthClauses(
            from: authHeaders,
            fromDomain: fromDomain,
            spf: spf,
            spfDetail: spfDetail,
            dkim: dkim,
            dkimDomain: dkimDomain,
            dmarc: dmarc
        )

        return EmailVerificationReport(
            spf: spf,
            spfDetail: spfDetail,
            dkim: dkim,
            dkimDomain: dkimDomain,
            dmarc: dmarc,
            dmarcPolicy: dmarcPolicy,
            arc: arc,
            authClauses: authClauses,
            fromDomain: fromDomain,
            returnPath: returnPathRaw,
            replyToMismatch: replyToMismatch,
            returnPathMismatch: returnPathMismatch,
            receivedHops: receivedHops,
            mailerClient: mailerClient,
            listID: listID,
            unsubscribeHTTP: unsubHTTP,
            unsubscribeMailto: unsubMailto,
            supportsOneClickUnsubscribe: oneClick,
            messageID: messageID,
            inReplyTo: inReplyTo,
            references: references,
            avatarSource: avatarSource
        )
    }

    private static func extractAllAuthClauses(
        from authHeaders: [String],
        fromDomain: String?,
        spf: VerificationVerdict,
        spfDetail: String?,
        dkim: VerificationVerdict,
        dkimDomain: String?,
        dmarc: VerificationVerdict
    ) -> [AuthVerificationClause] {
        var clauses: [AuthVerificationClause] = []
        var seen = Set<String>()

        func appendUnique(_ clause: AuthVerificationClause) {
            if seen.insert(clause.id).inserted {
                clauses.append(clause)
            }
        }

        for header in authHeaders {
            for segment in header.split(separator: ";").map(String.init) {
                let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
                if let v = parseVerdictExact(key: "dkim", in: trimmed) {
                    let dom = extractClause(key: "header.d", in: trimmed)
                        ?? extractClause(key: "header.i", in: trimmed).flatMap(domain(of:))
                    appendUnique(AuthVerificationClause(method: "DKIM", verdict: v, domain: dom))
                }
                if let v = parseVerdictExact(key: "spf", in: trimmed) {
                    let rawMailFrom = extractClause(key: "smtp.mailfrom", in: trimmed)
                        ?? extractClause(key: "smtp.helo", in: trimmed)
                    let dom = rawMailFrom.flatMap { domain(of: $0) ?? ($0.contains(".") ? $0.lowercased() : nil) }
                    appendUnique(AuthVerificationClause(method: "SPF", verdict: v, domain: dom))
                }
                if let v = parseVerdictExact(key: "dmarc", in: trimmed) {
                    let dom = extractClause(key: "header.from", in: trimmed) ?? fromDomain
                    appendUnique(AuthVerificationClause(method: "DMARC", verdict: v, domain: dom))
                }
            }
        }

        if !clauses.contains(where: { $0.method == "DKIM" }), dkim != .unknown {
            appendUnique(AuthVerificationClause(method: "DKIM", verdict: dkim, domain: dkimDomain))
        }
        if !clauses.contains(where: { $0.method == "SPF" }), spf != .unknown {
            let spfDom = spfDetail.flatMap { domain(of: $0) }
            appendUnique(AuthVerificationClause(method: "SPF", verdict: spf, domain: spfDom))
        }
        if !clauses.contains(where: { $0.method == "DMARC" }), dmarc != .unknown {
            appendUnique(AuthVerificationClause(method: "DMARC", verdict: dmarc, domain: fromDomain))
        }
        return clauses
    }

    private enum Regex {
        static let verdictExact: [String: NSRegularExpression] = makeMap(["dkim", "spf", "dmarc"]) {
            #"(?:^|\s)\#($0)\s*=\s*([a-zA-Z_-]+)"#
        }
        static let verdict: [String: NSRegularExpression] = makeMap(["spf", "dkim", "dmarc", "arc"]) {
            #"\b\#($0)\s*=\s*([a-zA-Z_-]+)"#
        }
        static let clause: [String: NSRegularExpression] = makeMap(["smtp.mailfrom", "smtp.helo", "header.d", "header.i", "header.from", "p"]) {
            #"\b\#($0)\s*=\s*([^\s;()]+)"#
        }
        static let dkimTagD = try! NSRegularExpression(pattern: #"(?:^|;\s*)d\s*=\s*([^;\s]+)"#, options: .caseInsensitive)
        static let bimiLocation = try! NSRegularExpression(pattern: #"(?:^|;\s*)l\s*=\s*(https://[^\s;>]+)"#, options: .caseInsensitive)
        static let httpURL = try! NSRegularExpression(pattern: #"<(https?://[^>]+)>"#, options: .caseInsensitive)
        static let mailtoURL = try! NSRegularExpression(pattern: #"<(mailto:[^>]+)>"#, options: .caseInsensitive)
        static let whitespace = try! NSRegularExpression(pattern: #"\s+"#)

        private static func makeMap(_ keys: [String], pattern: (String) -> String) -> [String: NSRegularExpression] {
            var map: [String: NSRegularExpression] = [:]
            for key in keys {
                if let regex = try? NSRegularExpression(pattern: pattern(key), options: .caseInsensitive) {
                    map[key] = regex
                }
            }
            return map
        }
    }

    private static func parseVerdictExact(key: String, in text: String) -> VerificationVerdict? {
        guard let regex = Regex.verdictExact[key]
                ?? (try? NSRegularExpression(pattern: #"(?:^|\s)\#(key)\s*=\s*([a-zA-Z_-]+)"#, options: .caseInsensitive)),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return verdict(from: String(text[range]))
    }

    // MARK: - Header Avatar Extraction (`Face`, `BIMI-Indicator`, `BIMI-Location`, `X-Image-Url`, `X-Avatar-Url`)

    private static func extractAvatarSource(firstValue: (String) -> String?) -> EmailAvatarSource? {
        // 1. Embedded Face header (base64 PNG)
        if let faceRaw = firstValue("Face") {
            let b64 = faceRaw.filter { !$0.isWhitespace }
            if let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !data.isEmpty {
                return .embedded(data: data, mimeType: "image/png")
            }
        }

        // 2. Embedded BIMI-Indicator header (base64 SVG)
        if let indicatorRaw = firstValue("BIMI-Indicator") {
            let trimmed = indicatorRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().contains("<svg"), let data = trimmed.data(using: .utf8) {
                return .embedded(data: data, mimeType: "image/svg+xml")
            }
            let b64 = trimmed.filter { !$0.isWhitespace }
            if let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters), !data.isEmpty {
                return .embedded(data: data, mimeType: "image/svg+xml")
            }
        }

        // 3. BIMI-Location header (`v=BIMI1; l=https://...`)
        if let bimiLoc = firstValue("BIMI-Location") {
            if let url = extractBIMILocationURL(from: bimiLoc) {
                return .url(url)
            }
        }

        // 4. Explicit custom avatar URL headers
        for headerName in ["X-Image-Url", "X-Avatar-Url", "X-Sender-Avatar", "Avatar"] {
            if let raw = firstValue(headerName)?.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\n")),
               let url = URL(string: raw),
               url.scheme?.lowercased() == "https" {
                return .url(url)
            }
        }

        return nil
    }

    private static func extractBIMILocationURL(from value: String) -> URL? {
        guard let match = Regex.bimiLocation.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else {
            // Also accept bare HTTPS URL if sender omitted `l=`
            let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\n"))
            if let url = URL(string: trimmed), url.scheme?.lowercased() == "https" {
                return url
            }
            return nil
        }
        return URL(string: String(value[range]))
    }

    // MARK: - Helpers

    private static func parseVerdict(key: String, in text: String) -> VerificationVerdict {
        guard !text.isEmpty else { return .unknown }
        guard let regex = Regex.verdict[key]
                ?? (try? NSRegularExpression(pattern: #"\b\#(key)\s*=\s*([a-zA-Z_-]+)"#, options: .caseInsensitive)),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else {
            return .unknown
        }
        return verdict(from: String(text[range]))
    }

    private static func verdict(from raw: String) -> VerificationVerdict {
        switch raw.lowercased() {
        case "pass": .pass
        case "fail": .fail
        case "softfail": .softfail
        case "neutral": .neutral
        case "none": .none
        default: .unknown
        }
    }

    private static func parseReceivedSPF(_ value: String) -> VerificationVerdict {
        let firstToken = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        return verdict(from: firstToken)
    }

    private static func extractClause(key: String, in text: String) -> String? {
        guard !text.isEmpty else { return nil }
        guard let regex = Regex.clause[key]
                ?? (try? NSRegularExpression(pattern: #"\b\#(key)\s*=\s*([^\s;()]+)"#, options: .caseInsensitive)),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func extractDKIMTag(_ tag: String, in signature: String) -> String? {
        let regex = tag == "d" ? Regex.dkimTagD : (try? NSRegularExpression(pattern: #"(?:^|;\s*)\#(tag)\s*=\s*([^;\s]+)"#, options: .caseInsensitive))
        guard let regex,
              let match = regex.firstMatch(in: signature, range: NSRange(signature.startIndex..., in: signature)),
              let range = Range(match.range(at: 1), in: signature) else { return nil }
        return String(signature[range])
    }

    private static func extractParenDetail(after prefix: String, in text: String) -> String? {
        guard let range = text.range(of: prefix, options: .caseInsensitive) else { return nil }
        let suffix = text[range.upperBound...]
        guard let open = suffix.firstIndex(of: "("), let close = suffix.firstIndex(of: ")"), open < close else { return nil }
        return String(suffix[suffix.index(after: open)..<close])
    }

    private static func extractURL(prefix: String, in text: String) -> URL? {
        guard !text.isEmpty else { return nil }
        let regex: NSRegularExpression?
        if prefix == "https?://" {
            regex = Regex.httpURL
        } else if prefix == "mailto:" {
            regex = Regex.mailtoURL
        } else {
            regex = try? NSRegularExpression(pattern: #"<(\#(prefix)[^>]+)>"#, options: .caseInsensitive)
        }
        guard let regex,
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return URL(string: String(text[range]))
    }

    private static func cleanHop(_ raw: String) -> String {
        Regex.whitespace.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func domain(of address: String) -> String? {
        guard let at = address.lastIndex(of: "@") else { return nil }
        let dom = address[address.index(after: at)...]
            .trimmingCharacters(in: CharacterSet(charactersIn: "> \t\n"))
            .lowercased()
        return dom.isEmpty ? nil : dom
    }

    private static func domainsShareOrg(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        let lParts = lhs.split(separator: ".")
        let rParts = rhs.split(separator: ".")
        guard lParts.count >= 2, rParts.count >= 2 else { return false }
        return lParts.suffix(2).joined(separator: ".") == rParts.suffix(2).joined(separator: ".")
    }
}
