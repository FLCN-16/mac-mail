import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// An editable RFC 5322 message with plain text, HTML, and optional file attachments.
@MainActor
enum MailExport {
    static func write(_ draft: MailDraft, store: ComposeStore, to url: URL) throws {
        let mixed = UUID().uuidString
        let alternative = UUID().uuidString
        let body = NSMutableAttributedString(attributedString: try NSAttributedString(draft.body, including: \.appKit))
        let context = EnvironmentValues().fontResolutionContext
        for run in draft.body.runs {
            let range = NSRange(run.range, in: draft.body)
            if let font = run.swiftUI.font {
                body.addAttribute(.font, value: font.resolve(in: context).ctFont as NSFont, range: range)
            }
            if let color = run.swiftUI.foregroundColor {
                body.addAttribute(.foregroundColor, value: NSColor(color), range: range)
            }
            if let color = run.swiftUI.backgroundColor {
                body.addAttribute(.backgroundColor, value: NSColor(color), range: range)
            }
            if run.swiftUI.underlineStyle != nil {
                body.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
            if run.swiftUI.strikethroughStyle != nil {
                body.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range)
            }
        }
        let html = try body.data(from: NSRange(location: 0, length: body.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.html,
                                                      .characterEncoding: String.Encoding.utf8.rawValue])
        func base64(_ data: Data) -> String {
            data.base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        }
        func cleaned(_ text: String) -> String {
            text.components(separatedBy: .newlines).joined(separator: " ")
        }
        var lines = ["X-Unsent: 1", "MIME-Version: 1.0"]
        for (name, value) in [("To", draft.to), ("Cc", draft.cc), ("Bcc", draft.bcc)] where !value.isEmpty {
            lines.append(name + ": " + cleaned(value).replacingOccurrences(of: ";", with: ","))
        }
        // Split encoded words between characters to keep each one below the RFC 2047 limit.
        var chunks: [Data] = []
        var chunk = Data()
        for scalar in cleaned(draft.subject).unicodeScalars {
            let bytes = Data(String(scalar).utf8)
            if chunk.count + bytes.count > 42 { chunks.append(chunk); chunk = Data() }
            chunk.append(bytes)
        }
        chunks.append(chunk)
        lines.append("Subject: " + chunks.map { "=?UTF-8?B?" + $0.base64EncodedString() + "?=" }.joined(separator: "\r\n "))
        lines += ["Content-Type: multipart/mixed; boundary=\"\(mixed)\"", "", "--" + mixed,
                  "Content-Type: multipart/alternative; boundary=\"\(alternative)\"", ""]
        for (type, data) in [("plain", Data(String(draft.body.characters).utf8)), ("html", html)] {
            lines += ["--" + alternative, "Content-Type: text/\(type); charset=UTF-8",
                      "Content-Transfer-Encoding: base64", "", base64(data)]
        }
        lines.append("--" + alternative + "--")
        for file in draft.attachments {
            let path = store.file(file, in: draft.id)
            let mime = UTType(filenameExtension: path.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
            let name = file.name.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "attachment"
            lines += ["--" + mixed, "Content-Type: " + mime,
                      "Content-Disposition: attachment; filename*=utf-8''" + name,
                      "Content-Transfer-Encoding: base64", "", base64(try Data(contentsOf: path))]
        }
        lines += ["--" + mixed + "--", ""]
        try Data(lines.joined(separator: "\r\n").utf8).write(to: url, options: .atomic)
    }
}
