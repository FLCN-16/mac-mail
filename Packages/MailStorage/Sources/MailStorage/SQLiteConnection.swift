#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum MailStorageError: Error, LocalizedError, Sendable, Equatable {
    case openFailed(path: String, code: Int32, message: String)
    case prepareFailed(sql: String, code: Int32, message: String)
    case stepFailed(sql: String, code: Int32, message: String)
    case invalidData(String)
    case notFound(String)
    case conflict(String)
    case invalidPath(String)
    case databaseUnavailable

    public var errorDescription: String? {
        switch self {
        case .openFailed(let path, let code, let message):
            "Failed to open SQLite database at \(path) (code \(code)): \(message)"
        case .prepareFailed(_, let code, let message):
            "SQLite prepare error (code \(code)): \(message)"
        case .stepFailed(_, let code, let message):
            "SQLite execution error (code \(code)): \(message)"
        case .invalidData(let reason):
            "Invalid database record: \(reason)"
        case .notFound(let entity):
            "Record not found: \(entity)"
        case .conflict(let reason):
            "Database conflict: \(reason)"
        case .invalidPath(let path):
            "Invalid storage path: \(path)"
        case .databaseUnavailable:
            "The local mail database is not open yet. Try again after the app finishes launching."
        }
    }
}

public enum SQLiteValue: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    public init(_ value: Int) { self = .int(Int64(value)) }
    public init(_ value: Int64) { self = .int(value) }
    public init(_ value: Bool) { self = .int(value ? 1 : 0) }
    public init(_ value: Double) { self = .double(value) }
    public init(_ value: Date) { self = .double(value.timeIntervalSince1970) }
    public init(_ value: String) { self = .text(value) }
    public init(_ value: Data) { self = .blob(value) }

    public static func optional(_ value: String?) -> SQLiteValue { value.map(SQLiteValue.text) ?? .null }
    public static func optional(_ value: Int?) -> SQLiteValue { value.map { .int(Int64($0)) } ?? .null }
    public static func optional(_ value: Int64?) -> SQLiteValue { value.map(SQLiteValue.int) ?? .null }
    public static func optional(_ value: Double?) -> SQLiteValue { value.map(SQLiteValue.double) ?? .null }
    public static func optional(_ value: Date?) -> SQLiteValue { value.map { .double($0.timeIntervalSince1970) } ?? .null }
    public static func optional(_ value: Data?) -> SQLiteValue { value.map(SQLiteValue.blob) ?? .null }
}

public struct SQLiteRow: @unchecked Sendable {
    private let stmt: OpaquePointer
    private let columnIndexByName: [String: Int32]

    init(stmt: OpaquePointer, columnIndexByName: [String: Int32]) {
        self.stmt = stmt
        self.columnIndexByName = columnIndexByName
    }

    private func idx(_ name: String) throws -> Int32 {
        guard let i = columnIndexByName[name] else {
            throw MailStorageError.invalidData("Missing column '\(name)' in query result")
        }
        return i
    }

    public func isNull(_ column: String) throws -> Bool {
        sqlite3_column_type(stmt, try idx(column)) == SQLITE_NULL
    }

    public func string(_ column: String) throws -> String {
        let i = try idx(column)
        guard sqlite3_column_type(stmt, i) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, i) else {
            throw MailStorageError.invalidData("Expected non-null TEXT for column '\(column)'")
        }
        return String(cString: cStr)
    }

    public func optionalString(_ column: String) throws -> String? {
        let i = try idx(column)
        guard sqlite3_column_type(stmt, i) != SQLITE_NULL,
              let cStr = sqlite3_column_text(stmt, i) else {
            return nil
        }
        return String(cString: cStr)
    }

    public func int(_ column: String) throws -> Int {
        Int(try int64(column))
    }

    public func optionalInt(_ column: String) throws -> Int? {
        try optionalInt64(column).map(Int.init)
    }

    public func int64(_ column: String) throws -> Int64 {
        let i = try idx(column)
        guard sqlite3_column_type(stmt, i) != SQLITE_NULL else {
            throw MailStorageError.invalidData("Expected non-null INTEGER for column '\(column)'")
        }
        return sqlite3_column_int64(stmt, i)
    }

    public func optionalInt64(_ column: String) throws -> Int64? {
        let i = try idx(column)
        guard sqlite3_column_type(stmt, i) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(stmt, i)
    }

    public func bool(_ column: String) throws -> Bool {
        try int64(column) != 0
    }

    public func double(_ column: String) throws -> Double {
        let i = try idx(column)
        guard sqlite3_column_type(stmt, i) != SQLITE_NULL else {
            throw MailStorageError.invalidData("Expected non-null REAL for column '\(column)'")
        }
        return sqlite3_column_double(stmt, i)
    }

    public func optionalDouble(_ column: String) throws -> Double? {
        let i = try idx(column)
        guard sqlite3_column_type(stmt, i) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, i)
    }

    public func date(_ column: String) throws -> Date {
        Date(timeIntervalSince1970: try double(column))
    }

    public func optionalDate(_ column: String) throws -> Date? {
        try optionalDouble(column).map { Date(timeIntervalSince1970: $0) }
    }

    public func data(_ column: String) throws -> Data {
        guard let bytes = try optionalData(column) else {
            throw MailStorageError.invalidData("Expected non-null BLOB for column '\(column)'")
        }
        return bytes
    }

    public func optionalData(_ column: String) throws -> Data? {
        let i = try idx(column)
        guard sqlite3_column_type(stmt, i) != SQLITE_NULL else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, i))
        if count == 0 { return Data() }
        guard let ptr = sqlite3_column_blob(stmt, i) else { return Data() }
        return Data(bytes: ptr, count: count)
    }
}

/// Low-level, non-Sendable SQLite connection confined to its owning actor.
final class SQLiteConnection {
    private var db: OpaquePointer?
    let path: String
    let isReadOnly: Bool
    let isEncrypted: Bool

    init(path: String, readOnly: Bool = false, encryptionKey: SymmetricKey? = nil) throws {
        self.path = path
        self.isReadOnly = readOnly
        let useEncryptedVFS = (path != ":memory:") ? encryptionKey : nil
        self.isEncrypted = useEncryptedVFS != nil

        let vfsName: String?
        if let key = useEncryptedVFS {
            if !readOnly {
                try EncryptedBlockCipher.migratePlaintextSQLiteFileIfNeeded(at: URL(fileURLWithPath: path), key: key)
            }
            vfsName = try EncryptedSQLiteVFSRegistry.ensureRegistered(for: key)
        } else {
            vfsName = nil
        }

        let flags = readOnly
            ? (SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
            : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)

        var handle: OpaquePointer?
        let rc: Int32
        if let vfsName {
            rc = vfsName.withCString { cVFS in
                sqlite3_open_v2(path, &handle, flags, cVFS)
            }
        } else {
            rc = sqlite3_open_v2(path, &handle, flags, nil)
        }
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            if let handle { sqlite3_close_v2(handle) }
            throw MailStorageError.openFailed(path: path, code: rc, message: msg)
        }
        self.db = handle
        do {
            try configurePragmas()
            // Force immediate header read & decryption verification so wrong keys fail at open time
            _ = try query("SELECT name FROM sqlite_master LIMIT 1;") { try $0.string("name") }
        } catch {
            sqlite3_close_v2(handle)
            self.db = nil
            throw error
        }
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    private func configurePragmas() throws {
        try execute("PRAGMA busy_timeout = 5000;")
        try execute("PRAGMA foreign_keys = ON;")
        try execute("PRAGMA temp_store = MEMORY;")
        if !isReadOnly {
            if path != ":memory:" {
                try execute("PRAGMA page_size = 4096;")
                try execute("PRAGMA journal_mode = WAL;")
            }
            try execute("PRAGMA synchronous = NORMAL;")
        }
    }

    func execute(_ sql: String) throws {
        guard let db else { throw MailStorageError.invalidData("Database connection is closed") }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errMsg { sqlite3_free(errMsg) }
            throw MailStorageError.stepFailed(sql: sql, code: rc, message: msg)
        }
    }

    func run(_ sql: String, arguments: [SQLiteValue] = []) throws {
        let stmt = try prepare(sql, arguments: arguments)
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw MailStorageError.stepFailed(sql: sql, code: rc, message: lastErrorMessage())
        }
    }

    func query<T>(_ sql: String, arguments: [SQLiteValue] = [], map: (SQLiteRow) throws -> T) throws -> [T] {
        let stmt = try prepare(sql, arguments: arguments)
        defer { sqlite3_finalize(stmt) }
        let colMap = buildColumnMap(stmt)
        var results: [T] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                results.append(try map(SQLiteRow(stmt: stmt, columnIndexByName: colMap)))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw MailStorageError.stepFailed(sql: sql, code: rc, message: lastErrorMessage())
            }
        }
        return results
    }

    func queryOne<T>(_ sql: String, arguments: [SQLiteValue] = [], map: (SQLiteRow) throws -> T) throws -> T? {
        let stmt = try prepare(sql, arguments: arguments)
        defer { sqlite3_finalize(stmt) }
        let colMap = buildColumnMap(stmt)
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_ROW {
            return try map(SQLiteRow(stmt: stmt, columnIndexByName: colMap))
        } else if rc == SQLITE_DONE {
            return nil
        } else {
            throw MailStorageError.stepFailed(sql: sql, code: rc, message: lastErrorMessage())
        }
    }

    func transaction<T>(deferred: Bool = false, _ body: () throws -> T) throws -> T {
        try execute(deferred ? "BEGIN DEFERRED TRANSACTION;" : "BEGIN IMMEDIATE TRANSACTION;")
        do {
            let value = try body()
            try execute("COMMIT;")
            return value
        } catch {
            try? execute("ROLLBACK;")
            throw error
        }
    }

    var changesCount: Int {
        guard let db else { return 0 }
        return Int(sqlite3_changes(db))
    }

    private func prepare(_ sql: String, arguments: [SQLiteValue]) throws -> OpaquePointer {
        guard let db else { throw MailStorageError.invalidData("Database connection is closed") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else {
            throw MailStorageError.prepareFailed(sql: sql, code: rc, message: lastErrorMessage())
        }
        do {
            try bind(arguments, to: stmt, sql: sql)
            return stmt
        } catch {
            sqlite3_finalize(stmt)
            throw error
        }
    }

    private func bind(_ arguments: [SQLiteValue], to stmt: OpaquePointer, sql: String) throws {
        for (idx, value) in arguments.enumerated() {
            let bindIdx = Int32(idx + 1)
            let rc: Int32
            switch value {
            case .null:
                rc = sqlite3_bind_null(stmt, bindIdx)
            case .int(let v):
                rc = sqlite3_bind_int64(stmt, bindIdx, v)
            case .double(let v):
                rc = sqlite3_bind_double(stmt, bindIdx, v)
            case .text(let s):
                rc = sqlite3_bind_text(stmt, bindIdx, s, -1, sqliteTransient)
            case .blob(let data):
                if data.isEmpty {
                    rc = sqlite3_bind_zeroblob(stmt, bindIdx, 0)
                } else {
                    rc = data.withUnsafeBytes { rawBuffer in
                        sqlite3_bind_blob(stmt, bindIdx, rawBuffer.baseAddress, Int32(data.count), sqliteTransient)
                    }
                }
            }
            guard rc == SQLITE_OK else {
                throw MailStorageError.prepareFailed(sql: sql, code: rc, message: lastErrorMessage())
            }
        }
    }

    private func buildColumnMap(_ stmt: OpaquePointer) -> [String: Int32] {
        let count = sqlite3_column_count(stmt)
        var map: [String: Int32] = [:]
        map.reserveCapacity(Int(count))
        for i in 0..<count {
            if let cName = sqlite3_column_name(stmt, i) {
                map[String(cString: cName)] = i
            }
        }
        return map
    }

    private func lastErrorMessage() -> String {
        guard let db else { return "Connection closed" }
        return String(cString: sqlite3_errmsg(db))
    }
}
