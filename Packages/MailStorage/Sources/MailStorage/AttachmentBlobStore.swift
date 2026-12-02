#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation

/// Content-addressed local blob storage with AES-256-GCM encryption at rest and strict path-traversal protection (`T26`).
public struct AttachmentBlobStore: Sendable {
    public let rootURL: URL
    private let encryptionKey: SymmetricKey

    public init(rootURL: URL, encryptionKey: SymmetricKey = SymmetricKey(size: .bits256)) {
        self.rootURL = rootURL
        self.encryptionKey = encryptionKey
    }

    public static func sanitizeFilename(_ rawName: String) -> String {
        let normalized = rawName.replacingOccurrences(of: "\\", with: "/")
        let last = normalized.split(separator: "/").last.map(String.init) ?? ""
        let trimmed = last.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return "attachment"
        }
        return trimmed.replacingOccurrences(of: "..", with: "_")
    }

    public static func sha256Hex(_ data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    @discardableResult
    public func writeBlob(data: Data, accountID: String, preferredID: String = UUID().uuidString) throws -> (relativeRef: String, sha256: String) {
        let safeAccount = Self.sanitizeSegment(accountID)
        let safeID = Self.sanitizeSegment(preferredID)
        let hash = Self.sha256Hex(data)
        let prefix = String(hash.prefix(2))
        let relativeRef = "\(safeAccount)/\(prefix)/\(safeID)-\(hash.prefix(12))"
        let destination = try resolveURL(forRelativeRef: relativeRef)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let sealed = try AES.GCM.seal(data, using: encryptionKey, authenticating: Data(relativeRef.utf8))
        guard let combined = sealed.combined else {
            throw MailStorageError.invalidData("Failed to encrypt attachment blob")
        }
        try combined.write(to: destination, options: .atomic)
        return (relativeRef, hash)
    }

    public func readBlob(relativeRef: String) throws -> Data {
        let url = try resolveURL(forRelativeRef: relativeRef)
        let cipher = try Data(contentsOf: url)
        let box = try AES.GCM.SealedBox(combined: cipher)
        return try AES.GCM.open(box, using: encryptionKey, authenticating: Data(relativeRef.utf8))
    }

    public func deleteBlob(relativeRef: String) throws {
        let url = try resolveURL(forRelativeRef: relativeRef)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    public func deleteAccountBlobs(accountID: String) throws {
        let safeAccount = Self.sanitizeSegment(accountID)
        let accountDir = rootURL.appending(path: safeAccount, directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: accountDir.path) {
            try FileManager.default.removeItem(at: accountDir)
        }
    }

    public func totalBytes(forAccount accountID: String) -> Int64 {
        let safeAccount = Self.sanitizeSegment(accountID)
        let accountDir = rootURL.appending(path: safeAccount, directoryHint: .isDirectory)
        guard let enumerator = FileManager.default.enumerator(
            at: accountDir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    public func resolveURL(forRelativeRef relativeRef: String) throws -> URL {
        let standardizedRoot = rootURL.standardizedFileURL
        let candidate = standardizedRoot.appending(path: relativeRef).standardizedFileURL
        let rootPrefix = standardizedRoot.path.hasSuffix("/") ? standardizedRoot.path : standardizedRoot.path + "/"
        guard candidate.path.hasPrefix(rootPrefix) else {
            throw MailStorageError.invalidPath("Attempted path traversal outside blob store: \(relativeRef)")
        }
        return candidate
    }

    private static func sanitizeSegment(_ value: String) -> String {
        let filtered = value.map { ch -> Character in
            (ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == ".") ? ch : "_"
        }
        let result = String(filtered)
        if result.isEmpty || result == "." || result == ".." {
            return UUID().uuidString
        }
        return result.replacingOccurrences(of: "..", with: "_")
    }
}
