#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation

/// Master-key sharing between the MacMail app and the MailWidgets extension.
///
/// The database is encrypted by default (MailDatabase resolves a key via
/// `DatabaseKeyManager`), but the Keychain is process-scoped: a widget
/// extension cannot read the app's generic-password item without a
/// keychain-sharing entitlement backed by a team ID. Phase 4 fixes widget
/// access (SYS-01) by mirroring the master key into the shared app-group
/// container, which both processes can read once the app-group entitlement
/// is present.
///
/// Resolution order:
/// 1. Keychain key (pre-Phase-4 installs) — mirrored into the shared file on
///    first read so existing encrypted stores keep their key.
/// 2. Shared-container key file (`mail.sqlite.master-key`).
/// 3. Fallback: `DatabaseKeyManager.loadOrCreateKey()` when no shared
///    container resolves (missing entitlement, unit tests, Linux runs).
public enum SharedDatabaseKeyStore {
    public static let keyFilename = "mail.sqlite.master-key"

    /// Loads or creates the master key shared through `appGroupID`.
    public static func loadOrCreateKey(appGroupID: String?) throws -> SymmetricKey {
        try loadOrCreateKey(appGroupID: appGroupID, resolveContainer: Self.defaultContainer)
    }

    /// Injectable variant for tests: `resolveContainer` stands in for the
    /// app-group container lookup and `resolveKeychain` for the Keychain
    /// read, so tests can pin both sources and avoid cross-test races on
    /// the shared keychain.
    public static func loadOrCreateKey(
        appGroupID: String?,
        resolveContainer: (String?) -> URL?,
        resolveKeychain: () throws -> SymmetricKey? = { try DatabaseKeyManager.readKey() }
    ) throws -> SymmetricKey {
        let container = resolveContainer(appGroupID)

        // 1. Migrate a Keychain-held key into the shared container.
        if let keychainKey = try resolveKeychain() {
            if let container {
                // Best-effort mirror: the Keychain copy stays authoritative.
                try? persist(keychainKey, to: container)
            }
            return keychainKey
        }

        // 2. Shared-container key file.
        if let container {
            return try loadOrCreateFileKey(in: container)
        }

        // 3. No shared container available.
        return try DatabaseKeyManager.loadOrCreateKey()
    }

    static func defaultContainer(_ appGroupID: String?) -> URL? {
        guard let appGroupID else { return nil }
        #if canImport(Darwin)
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
        #else
        // Non-Darwin test runs: no app-group containers exist.
        return nil
        #endif
    }

    static func keyURL(in container: URL) -> URL {
        container.appending(path: keyFilename, directoryHint: .notDirectory)
    }

    static func loadOrCreateFileKey(in container: URL) throws -> SymmetricKey {
        let url = keyURL(in: container)
        if let data = try? Data(contentsOf: url), data.count == 32 {
            return SymmetricKey(data: data)
        }
        // SymmetricKey(size:) fills from the system's secure RNG; persisting
        // the raw bytes keeps the file and the in-memory key identical.
        let key = SymmetricKey(size: .bits256)
        try persist(key, to: container)
        return key
    }

    static func persist(_ key: SymmetricKey, to container: URL) throws {
        let url = keyURL(in: container)
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let data = key.withUnsafeBytes { Data($0) }
        try data.write(to: url, options: .atomic)
        #if canImport(Darwin)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #endif
    }
}

/// Moves a legacy (pre-app-group) database store into the shared container
/// before the database opens. The widget-side fix in `Docs/SurveyVerification.md`
/// finding 3 changes where `mail.sqlite` lives; this migrates existing
/// installs so no mailbox data is stranded in the old process-local directory.
public enum DatabaseStoreMigrator {
    /// Database files moved along with the store: the main file plus WAL/SHM
    /// sidecars. The `Blobs` attachment directory moves as a unit.
    public static let databaseFilenames = ["mail.sqlite", "mail.sqlite-wal", "mail.sqlite-shm"]
    public static let blobsFolderName = "Blobs"

    /// Moves `source`'s store into `destination` when `destination` is empty
    /// and `source` holds a database. Returns `true` when files were moved.
    @discardableResult
    public static func migrateLegacyStoreIfNeeded(
        source: URL,
        destination: URL,
        fileManager: FileManager = .default
    ) throws -> Bool {
        let sourceDB = source.appending(path: "mail.sqlite", directoryHint: .notDirectory)
        let destinationDB = destination.appending(path: "mail.sqlite", directoryHint: .notDirectory)
        guard source.standardizedFileURL != destination.standardizedFileURL,
              fileManager.fileExists(atPath: sourceDB.path),
              !fileManager.fileExists(atPath: destinationDB.path) else { return false }

        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        for filename in databaseFilenames {
            let origin = source.appending(path: filename, directoryHint: .notDirectory)
            guard fileManager.fileExists(atPath: origin.path) else { continue }
            try fileManager.moveItem(
                at: origin,
                to: destination.appending(path: filename, directoryHint: .notDirectory)
            )
        }
        let blobsOrigin = source.appending(path: blobsFolderName, directoryHint: .isDirectory)
        if fileManager.fileExists(atPath: blobsOrigin.path) {
            let blobsDestination = destination.appending(path: blobsFolderName, directoryHint: .isDirectory)
            if !fileManager.fileExists(atPath: blobsDestination.path) {
                try fileManager.moveItem(at: blobsOrigin, to: blobsDestination)
            }
        }
        return true
    }
}
