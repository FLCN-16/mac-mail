import CoreFoundation
import Foundation
#if canImport(os)
import os
#endif

/// Parsed representation of an RFC 5322 / MIME message produced by `MIMEParser`.
public struct ParsedMIMEMessage: Equatable, Sendable {
    public let headers: [HeaderField]
    public let subject: String?
    public let from: EmailParticipant?
    public let to: [EmailParticipant]
    public let cc: [EmailParticipant]
    public let replyTo: [EmailParticipant]
    public let date: Date?
    public let textBody: String?
    public let htmlBody: String?
    public let calendarICS: String?
    public let inlineImages: [String: InlineImageResource]
    public let attachments: [EmailAttachment]
    public let authStatus: MessageAuthStatus?
    public let listUnsubscribeURL: URL?
}

/// Zero-dependency pure-Swift RFC 5322 / MIME parser (`parse` + recursive `walk`).
public enum MIMEParser {
    public static func parse(rawData: Data) -> ParsedMIMEMessage {
        let text = String(data: rawData, encoding: .utf8)
            ?? String(data: rawData, encoding: .isoLatin1)
            ?? String(decoding: rawData, as: UTF8.self)
        return parse(rawString: text)
    }

    public static func parse(rawString: String) -> ParsedMIMEMessage {
        let normalized = rawString.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let (headerBlock, bodyBlock) = splitHeaderAndBody(normalized)
        let headers = parseHeaders(headerBlock)

        var collector = PartCollector()
        walk(headers: headers, body: bodyBlock, collector: &collector)

        let subject = headerValue("Subject", in: headers).map(decodeRFC2047)
        let from = headerValue("From", in: headers).flatMap { parseParticipantList($0).first }
        let to = headerValue("To", in: headers).map(parseParticipantList) ?? []
        let cc = headerValue("Cc", in: headers).map(parseParticipantList) ?? []
        let replyTo = headerValue("Reply-To", in: headers).map(parseParticipantList) ?? []
        let date = headerValue("Date", in: headers).flatMap(parseRFC2822Date)
        let authStatus = headerValue("Authentication-Results", in: headers).map(parseAuthResults)
        let unsubscribe = headerValue("List-Unsubscribe", in: headers).flatMap(parseListUnsubscribeURL)

        let textBody = collector.textParts.isEmpty ? nil : collector.textParts.joined(separator: "\n\n")
        let htmlBody = collector.htmlParts.isEmpty ? nil : collector.htmlParts.joined(separator: "\n")

        return ParsedMIMEMessage(
            headers: headers,
            subject: subject,
            from: from,
            to: to,
            cc: cc,
            replyTo: replyTo,
            date: date,
            textBody: textBody,
            htmlBody: htmlBody,
            calendarICS: collector.calendarParts.first,
            inlineImages: collector.inlineImages,
            attachments: collector.attachments,
            authStatus: authStatus,
            listUnsubscribeURL: unsubscribe
        )
    }

    // MARK: - Recursive MIME Walker

    private struct PartCollector {
        var textParts: [String] = []
        var htmlParts: [String] = []
        var calendarParts: [String] = []
        var inlineImages: [String: InlineImageResource] = [:]
        var attachments: [EmailAttachment] = []
    }

    private static func walk(headers: [HeaderField], body: String, collector: inout PartCollector) {
        let contentTypeHeader = headerValue("Content-Type", in: headers) ?? "text/plain; charset=utf-8"
        let (mimeType, params) = parseParameterizedHeader(contentTypeHeader)
        let lowerMime = mimeType.lowercased()

        if lowerMime.hasPrefix("multipart/"), let boundary = params["boundary"], !boundary.isEmpty {
            let parts = splitMultipartBody(body, boundary: boundary)
            for part in parts {
                let (partHeaderBlock, partBody) = splitHeaderAndBody(part)
                let partHeaders = parseHeaders(partHeaderBlock)
                walk(headers: partHeaders, body: partBody, collector: &collector)
            }
            return
        }

        let transferEncoding = (headerValue("Content-Transfer-Encoding", in: headers) ?? "7bit")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let decodedData = decodeTransferEncoding(body, encoding: transferEncoding)
        let charset = params["charset"] ?? "utf-8"

        let dispositionHeader = headerValue("Content-Disposition", in: headers)
        let (disposition, dispParams) = dispositionHeader.map(parseParameterizedHeader) ?? ("", [:])
        let lowerDisposition = disposition.lowercased()
        let rawContentID = headerValue("Content-ID", in: headers)?
            .trimmingCharacters(in: CharacterSet(charactersIn: "<> \t\n"))
        let rawFilename = dispParams["filename"] ?? params["name"]
        let safeFilename = rawFilename.map { sanitizeFilename(decodeRFC2047($0)) }

        if let cid = rawContentID, !cid.isEmpty, lowerMime.hasPrefix("image/") {
            collector.inlineImages[cid] = InlineImageResource(
                contentID: cid,
                mimeType: lowerMime,
                data: decodedData
            )
            if lowerDisposition != "attachment" {
                return
            }
        }

        if lowerDisposition == "attachment" || (!lowerMime.hasPrefix("text/") && safeFilename != nil) {
            let name = safeFilename ?? "attachment"
            collector.attachments.append(
                EmailAttachment(
                    filename: name,
                    mimeType: lowerMime,
                    byteSize: decodedData.count,
                    data: decodedData
                )
            )
            return
        }

        let decodedString = decodeString(decodedData, charset: charset)
        switch lowerMime {
        case "text/plain":
            collector.textParts.append(decodedString)
        case "text/html":
            collector.htmlParts.append(decodedString)
        case "text/calendar":
            collector.calendarParts.append(decodedString)
        default:
            if lowerMime.hasPrefix("image/"), let cid = rawContentID, !cid.isEmpty {
                collector.inlineImages[cid] = InlineImageResource(contentID: cid, mimeType: lowerMime, data: decodedData)
            } else if let name = safeFilename {
                collector.attachments.append(
                    EmailAttachment(filename: name, mimeType: lowerMime, byteSize: decodedData.count, data: decodedData)
                )
            }
        }
    }

    // MARK: - Header & Body Splitting

    private static func splitHeaderAndBody(_ text: String) -> (String, String) {
        if let range = text.range(of: "\n\n") {
            return (String(text[..<range.lowerBound]), String(text[range.upperBound...]))
        }
        return (text, "")
    }

    private static func parseHeaders(_ block: String) -> [HeaderField] {
        var unfolded: [String] = []
        for line in block.split(separator: "\n", omittingEmptySubsequences: false) {
            let str = String(line)
            if (str.hasPrefix(" ") || str.hasPrefix("\t")), let last = unfolded.popLast() {
                unfolded.append(last + " " + str.trimmingCharacters(in: .whitespaces))
            } else if !str.isEmpty {
                unfolded.append(str)
            }
        }
        return unfolded.compactMap { line in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            return HeaderField(name: name, value: value)
        }
    }

    private static func headerValue(_ name: String, in headers: [HeaderField]) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    private static func parseParameterizedHeader(_ value: String) -> (String, [String: String]) {
        let segments = splitSemicolonsRespectingQuotes(value)
        let primary = segments.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var params: [String: String] = [:]
        for seg in segments.dropFirst() {
            guard let eq = seg.firstIndex(of: "=") else { continue }
            let key = String(seg[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var val = String(seg[seg.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if val.hasPrefix("\""), val.hasSuffix("\""), val.count >= 2 {
                val = String(val.dropFirst().dropLast())
            }
            params[key] = val
        }
        return (primary, params)
    }

    private static func splitSemicolonsRespectingQuotes(_ text: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        for ch in text {
            if ch == "\"" { inQuotes.toggle() }
            if ch == ";" && !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        parts.append(current)
        return parts
    }

    private static func splitMultipartBody(_ body: String, boundary: String) -> [String] {
        let delimiter = "--" + boundary
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var parts: [String] = []
        var active: [String]? = nil

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == delimiter + "--" {
                if let active { parts.append(active.joined(separator: "\n")) }
                break
            } else if trimmed == delimiter {
                if let active { parts.append(active.joined(separator: "\n")) }
                active = []
            } else if active != nil {
                active?.append(line)
            }
        }
        return parts
    }

    // MARK: - Encodings & Charsets

    public static func decodeTransferEncoding(_ text: String, encoding: String) -> Data {
        switch encoding {
        case "base64":
            let cleaned = text.filter { !$0.isWhitespace }
            return Data(base64Encoded: cleaned, options: .ignoreUnknownCharacters) ?? Data(text.utf8)
        case "quoted-printable":
            return decodeQuotedPrintable(text)
        default:
            return Data(text.utf8)
        }
    }

    public static func decodeQuotedPrintable(_ input: String) -> Data {
        let softBreakRemoved = input.replacingOccurrences(of: "=\n", with: "")
        var bytes = [UInt8]()
        bytes.reserveCapacity(softBreakRemoved.utf8.count)
        let utf8 = Array(softBreakRemoved.utf8)
        var i = 0
        while i < utf8.count {
            if utf8[i] == 0x3D /* '=' */, i + 2 < utf8.count,
               let hi = hexVal(utf8[i + 1]), let lo = hexVal(utf8[i + 2]) {
                bytes.append((hi << 4) | lo)
                i += 3
            } else {
                bytes.append(utf8[i])
                i += 1
            }
        }
        return Data(bytes)
    }

    private static let rfc2047Regex = try! NSRegularExpression(pattern: #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#)
    private static let listUnsubscribeRegex = try! NSRegularExpression(pattern: #"<(https?://[^>]+)>"#, options: .caseInsensitive)
    private static let authResultRegexes: [(key: String, regex: NSRegularExpression)] = [
        ("spf", try! NSRegularExpression(pattern: #"\bspf=([a-zA-Z0-9_-]+)"#, options: .caseInsensitive)),
        ("dkim", try! NSRegularExpression(pattern: #"\bdkim=([a-zA-Z0-9_-]+)"#, options: .caseInsensitive)),
        ("dmarc", try! NSRegularExpression(pattern: #"\bdmarc=([a-zA-Z0-9_-]+)"#, options: .caseInsensitive))
    ]
    private static let rfc2822FormatterLock = MailLock(initialState: {
        let formats = [
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "d MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss z",
            "yyyy-MM-dd'T'HH:mm:ssZ"
        ]
        return formats.map { fmt -> DateFormatter in
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = fmt
            return f
        }
    }())

    public static func decodeRFC2047(_ input: String) -> String {
        guard input.contains("=?") else { return input }
        let ns = input as NSString
        let matches = rfc2047Regex.matches(in: input, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        var result = ""
        var lastEnd = 0
        var previousWasEncodedWord = false

        for match in matches {
            let range = match.range
            let between = ns.substring(with: NSRange(location: lastEnd, length: range.location - lastEnd))
            if !(previousWasEncodedWord && between.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                result += between
            }
            let charset = ns.substring(with: match.range(at: 1))
            let enc = ns.substring(with: match.range(at: 2)).uppercased()
            let payload = ns.substring(with: match.range(at: 3))

            let data: Data
            if enc == "B" {
                data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters) ?? Data(payload.utf8)
            } else {
                data = decodeQuotedPrintable(payload.replacingOccurrences(of: "_", with: " "))
            }
            result += decodeString(data, charset: charset)
            lastEnd = range.location + range.length
            previousWasEncodedWord = true
        }
        result += ns.substring(from: lastEnd)
        return result
    }

    public static func decodeString(_ data: Data, charset: String) -> String {
        #if canImport(Darwin)
        let cfEnc = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
        if cfEnc != kCFStringEncodingInvalidId {
            let nsEnc = CFStringConvertEncodingToNSStringEncoding(cfEnc)
            if let decoded = String(data: data, encoding: String.Encoding(rawValue: nsEnc)) {
                return decoded
            }
        }
        #endif
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? String(decoding: data, as: UTF8.self)
    }

    private static func hexVal(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48
        case 65...70: return byte - 55
        case 97...102: return byte - 87
        default: return nil
        }
    }

    private static func sanitizeFilename(_ name: String) -> String {
        let base = URL(fileURLWithPath: name.replacingOccurrences(of: "\\", with: "/")).lastPathComponent
        let cleaned = base.replacingOccurrences(of: "..", with: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "attachment" : cleaned
    }

    public static func parseParticipantList(_ raw: String) -> [EmailParticipant] {
        var results: [EmailParticipant] = []
        var current = ""
        var inQuotes = false
        for ch in raw {
            if ch == "\"" { inQuotes.toggle() }
            if ch == "," && !inQuotes {
                if let p = parseSingleParticipant(current) { results.append(p) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        if let p = parseSingleParticipant(current) { results.append(p) }
        return results
    }

    private static func parseSingleParticipant(_ raw: String) -> EmailParticipant? {
        let trimmed = decodeRFC2047(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let open = trimmed.lastIndex(of: "<"), let close = trimmed.lastIndex(of: ">"), open < close {
            let address = String(trimmed[trimmed.index(after: open)..<close]).trimmingCharacters(in: .whitespacesAndNewlines)
            var name = String(trimmed[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
            if name.hasPrefix("\""), name.hasSuffix("\""), name.count >= 2 {
                name = String(name.dropFirst().dropLast())
            }
            guard !address.isEmpty else { return nil }
            return EmailParticipant(name: name, address: address)
        }
        return EmailParticipant(name: nil, address: trimmed)
    }

    private static func parseRFC2822Date(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return rfc2822FormatterLock.withLock { formatters in
            for formatter in formatters {
                if let d = formatter.date(from: trimmed) {
                    return d
                }
            }
            return nil
        }
    }

    private static func parseAuthResults(_ raw: String) -> MessageAuthStatus {
        func extract(_ regex: NSRegularExpression) -> String? {
            guard let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
                  let r = Range(match.range(at: 1), in: raw) else { return nil }
            return String(raw[r]).lowercased()
        }
        return MessageAuthStatus(
            spf: extract(authResultRegexes[0].regex),
            dkim: extract(authResultRegexes[1].regex),
            dmarc: extract(authResultRegexes[2].regex)
        )
    }

    private static func parseListUnsubscribeURL(_ raw: String) -> URL? {
        guard let match = listUnsubscribeRegex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
              let r = Range(match.range(at: 1), in: raw) else { return nil }
        return URL(string: String(raw[r]))
    }
}
