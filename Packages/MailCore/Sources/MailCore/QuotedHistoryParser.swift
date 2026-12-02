import Foundation

public struct QuotedSplitResult: Equatable, Sendable {
    public let primaryText: String
    public let quotedText: String?

    public init(primaryText: String, quotedText: String?) {
        self.primaryText = primaryText
        self.quotedText = quotedText
    }
}

/// Splits conversational email bodies into primary new content and collapsible quoted history / signatures.
public enum QuotedHistoryParser {
    public static func split(_ text: String) -> QuotedSplitResult {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        for (index, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Standard reply attribution header ("On Mon, ... wrote:")
            if index > 0 && isAttributionHeader(trimmed, nextLine: index + 1 < lines.count ? lines[index + 1].trimmingCharacters(in: .whitespaces) : nil) {
                return splitAt(lines, index: index)
            }

            // Outlook / Forward separators
            if index > 0 && (trimmed == "-----Original Message-----"
                || trimmed == "---------- Forwarded message ---------"
                || trimmed.hasPrefix("________________________________")) {
                return splitAt(lines, index: index)
            }

            // Block of quoted `>` lines
            if index > 0 && trimmed.hasPrefix(">") {
                return splitAt(lines, index: index)
            }
        }

        return QuotedSplitResult(primaryText: normalized.trimmingCharacters(in: .whitespacesAndNewlines), quotedText: nil)
    }

    private static func isAttributionHeader(_ line: String, nextLine: String?) -> Bool {
        let lower = line.lowercased()
        if lower.hasPrefix("on ") && lower.hasSuffix("wrote:") {
            return true
        }
        if lower.hasPrefix("on "), let nextLine, nextLine.lowercased().hasSuffix("wrote:") {
            return true
        }
        return false
    }

    private static func splitAt(_ lines: [String], index: Int) -> QuotedSplitResult {
        let primary = lines[..<index].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        let quoted = lines[index...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if primary.isEmpty || quoted.isEmpty {
            return QuotedSplitResult(
                primaryText: lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines),
                quotedText: nil
            )
        }
        return QuotedSplitResult(primaryText: primary, quotedText: quoted)
    }
}
