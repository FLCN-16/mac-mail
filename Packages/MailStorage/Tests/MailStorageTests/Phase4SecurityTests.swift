#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation
import Testing
@testable import MailStorage

/// Phase 4 security: app-group store location and migration, shared master
/// key between app and widget, and the deliberate flip of the Phase 0
/// characterization test (Docs/SurveyVerification.md finding 3).
@Suite("Phase 4 — Shared store & key migration")
@MainActor
struct Phase4SecurityTests {

    private func scratchDir() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "MacMailPhase4-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    @Test("defaultContainerURL resolves the shared app-group path when the container exists, else falls back")
    func appGroupContainerResolution() throws {
        let fallback = URL.applicationSupportDirectory
            .appending(path: "MacMail", directoryHint: .isDirectory)

        #if canImport(Darwin)
        let groupURL = MailDatabase.defaultContainerURL(appGroupID: MailDatabase.sharedAppGroupID)
        if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: MailDatabase.sharedAppGroupID) != nil {
            // Entitlement or signed dev process present: the shared container wins.
            #expect(groupURL.path(percentEncoded: false).contains("Group Containers"))
            #expect(groupURL != fallback)
        } else {
            // Unsigned CI process: the container does not resolve, so the
            // process-local fallback is the documented behavior.
            #expect(groupURL.standardizedFileURL == fallback.standardizedFileURL)
        }
        #else
        let groupURL = MailDatabase.defaultContainerURL(appGroupID: MailDatabase.sharedAppGroupID)
        #expect(groupURL.path.hasSuffix("MacMail"))
        #endif
        #expect(!MailDatabase.sharedAppGroupID.isEmpty)
    }

    @Test("Legacy store migrates into the shared container with WAL, SHM, and blobs")
    func legacyStoreMigration() throws {
        let legacyDir = scratchDir()
        let sharedDir = scratchDir()
        defer {
            try? FileManager.default.removeItem(at: legacyDir)
            try? FileManager.default.removeItem(at: sharedDir)
        }

        // Seed a legacy store that looks like a pre-Phase-4 install.
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
            at: legacyDir.appending(path: "Blobs", directoryHint: .isDirectory),
            withIntermediateDirectories: true
        )
        try Data("legacy".utf8).write(to: legacyDir.appending(path: "mail.sqlite"))
        try Data("wal".utf8).write(to: legacyDir.appending(path: "mail.sqlite-wal"))
        try Data("blob".utf8).write(to: legacyDir.appending(path: "Blobs/att.bin"))

        #expect(try DatabaseStoreMigrator.migrateLegacyStoreIfNeeded(source: legacyDir, destination: sharedDir))

        #expect(FileManager.default.fileExists(atPath: sharedDir.appending(path: "mail.sqlite").path))
        #expect(FileManager.default.fileExists(atPath: sharedDir.appending(path: "mail.sqlite-wal").path))
        #expect(FileManager.default.fileExists(atPath: sharedDir.appending(path: "Blobs/att.bin").path))
        // Migrated, not copied: the legacy database must not survive in place.
        #expect(!FileManager.default.fileExists(atPath: legacyDir.appending(path: "mail.sqlite").path))

        // Idempotent: a second pass is a no-op.
        #expect(try !DatabaseStoreMigrator.migrateLegacyStoreIfNeeded(source: legacyDir, destination: sharedDir))
        #expect(try !DatabaseStoreMigrator.migrateLegacyStoreIfNeeded(source: legacyDir, destination: legacyDir))
    }

    @Test("Migration never overwrites an existing shared store")
    func migrationRefusesToOverwrite() throws {
        let legacyDir = scratchDir()
        let sharedDir = scratchDir()
        defer {
            try? FileManager.default.removeItem(at: legacyDir)
            try? FileManager.default.removeItem(at: sharedDir)
        }
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        try Data("legacy".utf8).write(to: legacyDir.appending(path: "mail.sqlite"))
        try FileManager.default.createDirectory(at: sharedDir, withIntermediateDirectories: true)
        try Data("shared".utf8).write(to: sharedDir.appending(path: "mail.sqlite"))

        #expect(try !DatabaseStoreMigrator.migrateLegacyStoreIfNeeded(source: legacyDir, destination: sharedDir))
        #expect(try String(contentsOf: sharedDir.appending(path: "mail.sqlite"), encoding: .utf8) == "shared")
    }

    @Test("Shared key store persists a stable key into the injected container")
    func sharedKeyStoreRoundTrip() throws {
        let container = scratchDir()
        defer { try? FileManager.default.removeItem(at: container) }

        // Pre-existing Keychain keys take priority — assert the test
        // environment does not have one so the file path is exercised.
        if try DatabaseKeyManager.readKey() != nil {
            DatabaseKeyManager.deleteKey()
        }

        // Pin the keychain source to empty: suites run in parallel and other
        // tests create manager keys, which would otherwise race this test's
        // two loadOrCreateKey calls across different sources.
        let first = try SharedDatabaseKeyStore.loadOrCreateKey(
            appGroupID: "test.group",
            resolveContainer: { _ in container },
            resolveKeychain: { nil }
        )
        let second = try SharedDatabaseKeyStore.loadOrCreateKey(
            appGroupID: "test.group",
            resolveContainer: { _ in container },
            resolveKeychain: { nil }
        )
        #expect(first.withUnsafeBytes { Data($0) } == second.withUnsafeBytes { Data($0) })
        #expect(FileManager.default.fileExists(atPath: SharedDatabaseKeyStore.keyURL(in: container).path))

        // A containerless environment defers to the manager's own store.
        let fallback = try SharedDatabaseKeyStore.loadOrCreateKey(
            appGroupID: "test.group",
            resolveContainer: { _ in nil }
        )
        #expect(fallback.withUnsafeBytes { Data($0) }.count == 32)
        DatabaseKeyManager.deleteKey()
    }

    @Test("Opening with no explicit key defaults to encryption on with a manager-held key (SEC-04)")
    func defaultOpenIsEncrypted() async throws {
        let dir = scratchDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Ensure the manager creates a fresh key rather than reusing one.
        if try DatabaseKeyManager.readKey() != nil {
            DatabaseKeyManager.deleteKey()
        }

        let db = try MailDatabase(directoryURL: dir)
        #expect(await db.isEncrypted == true)

        // The on-disk file carries no SQLite magic header and no plaintext.
        try await db.walCheckpoint()
        let header = try FileHandle(forReadingFrom: dir.appending(path: "mail.sqlite"))
            .read(upToCount: 16) ?? Data()
        #expect(header != Data("SQLite format 3\u{0}".utf8))
        DatabaseKeyManager.deleteKey()
    }
}
