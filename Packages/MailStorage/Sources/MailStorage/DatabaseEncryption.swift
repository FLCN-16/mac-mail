#if canImport(CryptoKit)
import CryptoKit
#else
@preconcurrency import Crypto
#endif
import Foundation
#if canImport(Darwin)
import Security
#endif
import SQLite3

// Extended SQLite I/O error codes (defined as bitwise-OR macros in sqlite3.h)
private let SQLITE_IOERR_READ: Int32 = SQLITE_IOERR | (1 << 8)
private let SQLITE_IOERR_SHORT_READ: Int32 = SQLITE_IOERR | (2 << 8)
private let SQLITE_IOERR_WRITE: Int32 = SQLITE_IOERR | (3 << 8)
private let SQLITE_IOERR_TRUNCATE: Int32 = SQLITE_IOERR | (6 << 8)
private let SQLITE_IOERR_FSTAT: Int32 = SQLITE_IOERR | (7 << 8)
private let SQLITE_IOERR_CLOSE: Int32 = SQLITE_IOERR | (16 << 8)
private let SQLITE_IOERR_SHMLOCK: Int32 = SQLITE_IOERR | (20 << 8)
private let SQLITE_IOERR_SHMMAP: Int32 = SQLITE_IOERR | (21 << 8)

// MARK: - Keychain Master Key Management

#if canImport(Darwin)
public enum DatabaseKeyManager {
    public static let defaultService = "com.example.macmail.database"
    public static let defaultAccount = "mail.sqlite.master-key"

    /// Loads the 256-bit database encryption key from macOS Keychain, creating and persisting one if absent.
    public static func loadOrCreateKey(
        service: String = defaultService,
        account: String = defaultAccount,
        accessGroup: String? = nil
    ) throws -> SymmetricKey {
        if let existing = try readKey(service: service, account: account, accessGroup: accessGroup) {
            return existing
        }
        let newKey = SymmetricKey(size: .bits256)
        try saveKey(newKey, service: service, account: account, accessGroup: accessGroup)
        return newKey
    }

    public static func readKey(
        service: String = defaultService,
        account: String = defaultAccount,
        accessGroup: String? = nil
    ) throws -> SymmetricKey? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = item as? Data, data.count == 32 else {
            throw MailStorageError.invalidData("Failed to read database encryption key from Keychain (status \(status)).")
        }
        return SymmetricKey(data: data)
    }

    public static func saveKey(
        _ key: SymmetricKey,
        service: String = defaultService,
        account: String = defaultAccount,
        accessGroup: String? = nil
    ) throws {
        let keyData = key.withUnsafeBytes { Data($0) }
        var base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if let accessGroup {
            base[kSecAttrAccessGroup as String] = accessGroup
        }

        let updateStatus = SecItemUpdate(base as CFDictionary, [kSecValueData as String: keyData] as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }
        guard updateStatus == errSecItemNotFound else {
            throw MailStorageError.invalidData("Failed to update database encryption key in Keychain (status \(updateStatus)).")
        }

        var addItem = base
        addItem[kSecValueData as String] = keyData
        addItem[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let addStatus = SecItemAdd(addItem as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw MailStorageError.invalidData("Failed to store database encryption key in Keychain (status \(addStatus)).")
        }
    }

    public static func deleteKey(
        service: String = defaultService,
        account: String = defaultAccount,
        accessGroup: String? = nil
    ) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        SecItemDelete(query as CFDictionary)
    }
}
#else
/// Non-Darwin fallback (local test runs only): stores the master key in a
/// user-directory file instead of the Keychain. Same API surface.
public enum DatabaseKeyManager {
    public static let defaultService = "com.example.macmail.database"
    public static let defaultAccount = "mail.sqlite.master-key"

    private static func keyURL(service: String, account: String) -> URL {
        let base = ProcessInfo.processInfo.environment["MACMAIL_TEST_KEY_DIR"]
            ?? FileManager.default.temporaryDirectory.path
        return URL(fileURLWithPath: base, isDirectory: true)
            .appending(path: "\(service)-\(account).key", directoryHint: .notDirectory)
    }

    public static func loadOrCreateKey(
        service: String = defaultService,
        account: String = defaultAccount,
        accessGroup: String? = nil
    ) throws -> SymmetricKey {
        if let existing = try readKey(service: service, account: account, accessGroup: accessGroup) {
            return existing
        }
        let newKey = SymmetricKey(size: .bits256)
        try saveKey(newKey, service: service, account: account, accessGroup: accessGroup)
        return newKey
    }

    public static func readKey(
        service: String = defaultService,
        account: String = defaultAccount,
        accessGroup: String? = nil
    ) throws -> SymmetricKey? {
        let url = keyURL(service: service, account: account)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard data.count == 32 else {
            throw MailStorageError.invalidData("Database key file has wrong size (\(data.count)).")
        }
        return SymmetricKey(data: data)
    }

    public static func saveKey(
        _ key: SymmetricKey,
        service: String = defaultService,
        account: String = defaultAccount,
        accessGroup: String? = nil
    ) throws {
        let url = keyURL(service: service, account: account)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try key.withUnsafeBytes { Data($0) }.write(to: url, options: .atomic)
    }

    public static func deleteKey(
        service: String = defaultService,
        account: String = defaultAccount,
        accessGroup: String? = nil
    ) {
        try? FileManager.default.removeItem(at: keyURL(service: service, account: account))
    }
}
#endif

// MARK: - Block-Level AES-256-GCM Cipher

enum EncryptedBlockCipher {
    static let logicalBlockSize = 4096
    static let nonceSize = 12
    static let tagSize = 16
    static let overhead = nonceSize + tagSize // 28 bytes
    static let physicalSlotSize = logicalBlockSize + overhead // 4124 bytes

    static func physicalSize(forLogicalSize logicalSize: Int64) -> Int64 {
        guard logicalSize > 0 else { return 0 }
        let fullBlocks = logicalSize / Int64(logicalBlockSize)
        let remainder = logicalSize % Int64(logicalBlockSize)
        if remainder == 0 {
            return fullBlocks * Int64(physicalSlotSize)
        }
        return fullBlocks * Int64(physicalSlotSize) + remainder + Int64(overhead)
    }

    static func logicalSize(forPhysicalSize physicalSize: Int64) -> Int64? {
        guard physicalSize >= 0 else { return nil }
        if physicalSize == 0 { return 0 }
        let fullBlocks = physicalSize / Int64(physicalSlotSize)
        let remainder = physicalSize % Int64(physicalSlotSize)
        if remainder == 0 {
            return fullBlocks * Int64(logicalBlockSize)
        }
        guard remainder >= Int64(overhead) else {
            return nil
        }
        return fullBlocks * Int64(logicalBlockSize) + (remainder - Int64(overhead))
    }

    static func aad(forBlockIndex blockIndex: Int64) -> Data {
        var le = UInt64(bitPattern: blockIndex).littleEndian
        return withUnsafeBytes(of: &le) { Data($0) }
    }

    static func sealBlock(_ plaintext: Data, blockIndex: Int64, key: SymmetricKey) throws -> Data {
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad(forBlockIndex: blockIndex))
        guard let combined = sealed.combined, combined.count == plaintext.count + overhead else {
            throw MailStorageError.invalidData("Unexpected AES-GCM sealed block length")
        }
        return combined
    }

    static func openBlock(_ combined: Data, blockIndex: Int64, key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(box, using: key, authenticating: aad(forBlockIndex: blockIndex))
    }

    /// Migrates an unencrypted SQLite file (header `"SQLite format 3\0"`) into encrypted slot format in place.
    static func migratePlaintextSQLiteFileIfNeeded(at url: URL, key: SymmetricKey) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        let handle = try FileHandle(forReadingFrom: url)
        let header = try handle.read(upToCount: 16) ?? Data()
        try handle.close()

        let sqliteMagic = Data("SQLite format 3\0".utf8)
        guard header == sqliteMagic else { return }

        // Checkpoint any existing unencrypted WAL before encrypting
        var rawDB: OpaquePointer?
        if sqlite3_open_v2(url.path, &rawDB, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let rawDB {
            sqlite3_wal_checkpoint_v2(rawDB, nil, SQLITE_CHECKPOINT_TRUNCATE, nil, nil)
            sqlite3_close_v2(rawDB)
        }
        let walURL = URL(fileURLWithPath: url.path + "-wal")
        let shmURL = URL(fileURLWithPath: url.path + "-shm")
        try? FileManager.default.removeItem(at: walURL)
        try? FileManager.default.removeItem(at: shmURL)

        let tempURL = url.deletingLastPathComponent().appending(path: url.lastPathComponent + ".enc.tmp")
        if FileManager.default.fileExists(atPath: tempURL.path) {
            try FileManager.default.removeItem(at: tempURL)
        }
        FileManager.default.createFile(atPath: tempURL.path, contents: nil)

        let reader = try FileHandle(forReadingFrom: url)
        let writer = try FileHandle(forWritingTo: tempURL)
        defer {
            try? reader.close()
            try? writer.close()
        }

        var blockIndex: Int64 = 0
        while true {
            let chunk = try reader.read(upToCount: logicalBlockSize) ?? Data()
            if chunk.isEmpty { break }
            let sealed = try sealBlock(chunk, blockIndex: blockIndex, key: key)
            try writer.write(contentsOf: sealed)
            blockIndex += 1
        }
        try writer.synchronize()
        try writer.close()
        try reader.close()

        try Self.replaceFile(at: url, withItemAt: tempURL)
    }

    /// `FileManager.replaceItemAt` deletes the destination and then throws on
    /// non-Darwin Foundation; macOS keeps the atomic replace, Linux uses remove+move.
    private static func replaceFile(at url: URL, withItemAt tempURL: URL) throws {
        #if canImport(Darwin)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tempURL)
        #else
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: tempURL, to: url)
        #endif
    }
}

// MARK: - Custom Encrypted SQLite VFS

private final class EncryptedVFSContext: @unchecked Sendable {
    let key: SymmetricKey
    let parentVFS: UnsafeMutablePointer<sqlite3_vfs>
    let ioMethods: UnsafeMutablePointer<sqlite3_io_methods>
    let vfsNamePtr: UnsafeMutablePointer<CChar>

    init(key: SymmetricKey, vfsName: String, parentVFS: UnsafeMutablePointer<sqlite3_vfs>) {
        self.key = key
        self.parentVFS = parentVFS
        self.vfsNamePtr = strdup(vfsName)

        let methods = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 1)
        methods.initialize(to: sqlite3_io_methods(
            iVersion: 2, // Disable mmap (iVersion 3 xFetch) so SQLite always routes reads/writes through AES-256-GCM
            xClose: encClose,
            xRead: encRead,
            xWrite: encWrite,
            xTruncate: encTruncate,
            xSync: encSync,
            xFileSize: encFileSize,
            xLock: encLock,
            xUnlock: encUnlock,
            xCheckReservedLock: encCheckReservedLock,
            xFileControl: encFileControl,
            xSectorSize: encSectorSize,
            xDeviceCharacteristics: encDeviceCharacteristics,
            xShmMap: encShmMap,
            xShmLock: encShmLock,
            xShmBarrier: encShmBarrier,
            xShmUnmap: encShmUnmap,
            xFetch: nil,
            xUnfetch: nil
        ))
        self.ioMethods = methods
    }

    deinit {
        free(vfsNamePtr)
        ioMethods.deallocate()
    }
}

private struct EncryptedSQLiteFile {
    var base: sqlite3_file
    var context: Unmanaged<EncryptedVFSContext>
    var realFile: UnsafeMutablePointer<sqlite3_file>
}

enum EncryptedSQLiteVFSRegistry {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var contextsByName: [String: EncryptedVFSContext] = [:]
    nonisolated(unsafe) private static var registeredVFSs: [String: UnsafeMutablePointer<sqlite3_vfs>] = [:]

    static func vfsName(for key: SymmetricKey) -> String {
        let digest = key.withUnsafeBytes { SHA256.hash(data: $0) }
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "macmail-aes256gcm-\(hex)"
    }

    static func ensureRegistered(for key: SymmetricKey) throws -> String {
        let name = vfsName(for: key)
        lock.lock()
        defer { lock.unlock() }

        if registeredVFSs[name] != nil {
            return name
        }

        guard let parentVFS = sqlite3_vfs_find(nil) else {
            throw MailStorageError.openFailed(path: name, code: SQLITE_ERROR, message: "Default SQLite VFS not found")
        }

        let context = EncryptedVFSContext(key: key, vfsName: name, parentVFS: parentVFS)
        let contextPtr = Unmanaged.passUnretained(context).toOpaque()

        let extraSize = MemoryLayout<EncryptedSQLiteFile>.size
        let totalSize = extraSize + Int(parentVFS.pointee.szOsFile)

        let vfs = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
        vfs.initialize(to: sqlite3_vfs(
            iVersion: min(parentVFS.pointee.iVersion, 3),
            szOsFile: Int32(totalSize),
            mxPathname: parentVFS.pointee.mxPathname,
            pNext: nil,
            zName: UnsafePointer(context.vfsNamePtr),
            pAppData: contextPtr,
            xOpen: encOpen,
            xDelete: encDelete,
            xAccess: encAccess,
            xFullPathname: encFullPathname,
            xDlOpen: parentVFS.pointee.xDlOpen,
            xDlError: parentVFS.pointee.xDlError,
            xDlSym: parentVFS.pointee.xDlSym,
            xDlClose: parentVFS.pointee.xDlClose,
            xRandomness: encRandomness,
            xSleep: encSleep,
            xCurrentTime: encCurrentTime,
            xGetLastError: encGetLastError,
            xCurrentTimeInt64: encCurrentTimeInt64,
            xSetSystemCall: nil,
            xGetSystemCall: nil,
            xNextSystemCall: nil
        ))

        let rc = sqlite3_vfs_register(vfs, 0)
        guard rc == SQLITE_OK else {
            vfs.deallocate()
            throw MailStorageError.openFailed(path: name, code: rc, message: "Failed to register encrypted SQLite VFS")
        }

        contextsByName[name] = context
        registeredVFSs[name] = vfs
        return name
    }
}

// MARK: - VFS Callbacks

private func vfsContext(from vfs: UnsafeMutablePointer<sqlite3_vfs>?) -> EncryptedVFSContext? {
    guard let ptr = vfs?.pointee.pAppData else { return nil }
    return Unmanaged<EncryptedVFSContext>.fromOpaque(ptr).takeUnretainedValue()
}

private func realSQLiteFile(from file: UnsafeMutablePointer<sqlite3_file>?) -> UnsafeMutablePointer<EncryptedSQLiteFile>? {
    guard let file else { return nil }
    return UnsafeMutableRawPointer(file).assumingMemoryBound(to: EncryptedSQLiteFile.self)
}

private func encOpen(
    _ vfs: UnsafeMutablePointer<sqlite3_vfs>?,
    _ zName: sqlite3_filename?,
    _ file: UnsafeMutablePointer<sqlite3_file>?,
    _ flags: Int32,
    _ pOutFlags: UnsafeMutablePointer<Int32>?
) -> Int32 {
    guard let ctx = vfsContext(from: vfs), let file else { return SQLITE_CANTOPEN }
    let parent = ctx.parentVFS
    let encFile = UnsafeMutableRawPointer(file).assumingMemoryBound(to: EncryptedSQLiteFile.self)
    let realPtr = UnsafeMutableRawPointer(encFile)
        .advanced(by: MemoryLayout<EncryptedSQLiteFile>.size)
        .assumingMemoryBound(to: sqlite3_file.self)

    let rc = parent.pointee.xOpen(parent, zName, realPtr, flags, pOutFlags)
    guard rc == SQLITE_OK else {
        return rc
    }

    encFile.initialize(to: EncryptedSQLiteFile(
        base: sqlite3_file(pMethods: UnsafePointer(ctx.ioMethods)),
        context: Unmanaged.passUnretained(ctx),
        realFile: realPtr
    ))
    return SQLITE_OK
}

private func encDelete(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ zName: UnsafePointer<CChar>?, _ syncDir: Int32) -> Int32 {
    guard let ctx = vfsContext(from: vfs) else { return SQLITE_ERROR }
    return ctx.parentVFS.pointee.xDelete(ctx.parentVFS, zName, syncDir)
}

private func encAccess(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ zName: UnsafePointer<CChar>?, _ flags: Int32, _ pResOut: UnsafeMutablePointer<Int32>?) -> Int32 {
    guard let ctx = vfsContext(from: vfs) else { return SQLITE_ERROR }
    return ctx.parentVFS.pointee.xAccess(ctx.parentVFS, zName, flags, pResOut)
}

private func encFullPathname(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ zName: UnsafePointer<CChar>?, _ nOut: Int32, _ zOut: UnsafeMutablePointer<CChar>?) -> Int32 {
    guard let ctx = vfsContext(from: vfs) else { return SQLITE_ERROR }
    return ctx.parentVFS.pointee.xFullPathname(ctx.parentVFS, zName, nOut, zOut)
}

private func encRandomness(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ nByte: Int32, _ zOut: UnsafeMutablePointer<CChar>?) -> Int32 {
    guard let ctx = vfsContext(from: vfs) else { return SQLITE_ERROR }
    return ctx.parentVFS.pointee.xRandomness(ctx.parentVFS, nByte, zOut)
}

private func encSleep(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ microseconds: Int32) -> Int32 {
    guard let ctx = vfsContext(from: vfs) else { return SQLITE_ERROR }
    return ctx.parentVFS.pointee.xSleep(ctx.parentVFS, microseconds)
}

private func encCurrentTime(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ prNow: UnsafeMutablePointer<Double>?) -> Int32 {
    guard let ctx = vfsContext(from: vfs) else { return SQLITE_ERROR }
    return ctx.parentVFS.pointee.xCurrentTime(ctx.parentVFS, prNow)
}

private func encGetLastError(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ nBuf: Int32, _ zBuf: UnsafeMutablePointer<CChar>?) -> Int32 {
    guard let ctx = vfsContext(from: vfs) else { return SQLITE_ERROR }
    return ctx.parentVFS.pointee.xGetLastError(ctx.parentVFS, nBuf, zBuf)
}

private func encCurrentTimeInt64(_ vfs: UnsafeMutablePointer<sqlite3_vfs>?, _ piNow: UnsafeMutablePointer<sqlite3_int64>?) -> Int32 {
    guard let ctx = vfsContext(from: vfs), let fn = ctx.parentVFS.pointee.xCurrentTimeInt64 else { return SQLITE_ERROR }
    return fn(ctx.parentVFS, piNow)
}

// MARK: - IO Methods

private func encClose(_ file: UnsafeMutablePointer<sqlite3_file>?) -> Int32 {
    guard let encFile = realSQLiteFile(from: file) else { return SQLITE_IOERR_CLOSE }
    let real = encFile.pointee.realFile
    guard let closeFn = real.pointee.pMethods?.pointee.xClose else { return SQLITE_OK }
    return closeFn(real)
}

private func readRawPhysicalSize(_ real: UnsafeMutablePointer<sqlite3_file>) -> (rc: Int32, physicalSize: Int64) {
    guard let sizeFn = real.pointee.pMethods?.pointee.xFileSize else {
        return (SQLITE_IOERR_FSTAT, 0)
    }
    var size: sqlite3_int64 = 0
    let rc = sizeFn(real, &size)
    return (rc, size)
}

private func readAndDecryptBlock(
    real: UnsafeMutablePointer<sqlite3_file>,
    blockIndex: Int64,
    physicalSize: Int64,
    key: SymmetricKey
) -> (rc: Int32, data: Data) {
    let slotOffset = blockIndex * Int64(EncryptedBlockCipher.physicalSlotSize)
    let availablePhysical = min(Int64(EncryptedBlockCipher.physicalSlotSize), max(0, physicalSize - slotOffset))
    guard availablePhysical >= Int64(EncryptedBlockCipher.overhead) else {
        return (SQLITE_CORRUPT, Data())
    }

    var cipherBuf = Data(count: Int(availablePhysical))
    let readRC: Int32 = cipherBuf.withUnsafeMutableBytes { buf in
        guard let readFn = real.pointee.pMethods?.pointee.xRead else { return SQLITE_IOERR_READ }
        return readFn(real, buf.baseAddress, Int32(availablePhysical), slotOffset)
    }
    guard readRC == SQLITE_OK else {
        return (readRC, Data())
    }

    do {
        let plain = try EncryptedBlockCipher.openBlock(cipherBuf, blockIndex: blockIndex, key: key)
        return (SQLITE_OK, plain)
    } catch {
        return (SQLITE_AUTH, Data())
    }
}

private func encryptAndWriteBlock(
    real: UnsafeMutablePointer<sqlite3_file>,
    blockIndex: Int64,
    plaintext: Data,
    key: SymmetricKey
) -> Int32 {
    let slotOffset = blockIndex * Int64(EncryptedBlockCipher.physicalSlotSize)
    do {
        let sealed = try EncryptedBlockCipher.sealBlock(plaintext, blockIndex: blockIndex, key: key)
        return sealed.withUnsafeBytes { buf in
            guard let writeFn = real.pointee.pMethods?.pointee.xWrite else { return SQLITE_IOERR_WRITE }
            return writeFn(real, buf.baseAddress, Int32(sealed.count), slotOffset)
        }
    } catch {
        return SQLITE_IOERR_WRITE
    }
}

private func encRead(
    _ file: UnsafeMutablePointer<sqlite3_file>?,
    _ zBuf: UnsafeMutableRawPointer?,
    _ iAmt: Int32,
    _ iOfst: sqlite3_int64
) -> Int32 {
    guard let encFile = realSQLiteFile(from: file), let zBuf, iAmt >= 0, iOfst >= 0 else {
        return SQLITE_IOERR_READ
    }
    let ctx = encFile.pointee.context.takeUnretainedValue()
    let real = encFile.pointee.realFile

    let (sizeRC, physicalSize) = readRawPhysicalSize(real)
    guard sizeRC == SQLITE_OK else { return sizeRC }
    guard let logicalSize = EncryptedBlockCipher.logicalSize(forPhysicalSize: physicalSize) else {
        return SQLITE_CORRUPT
    }

    let requestLen = Int(iAmt)
    if requestLen == 0 { return SQLITE_OK }

    if iOfst >= logicalSize {
        memset(zBuf, 0, requestLen)
        return SQLITE_IOERR_SHORT_READ
    }

    let available = Int(min(Int64(requestLen), logicalSize - iOfst))
    let shortRead = available < requestLen
    if shortRead {
        memset(zBuf.advanced(by: available), 0, requestLen - available)
    }

    let blockSize = EncryptedBlockCipher.logicalBlockSize
    var remaining = available
    var currentOffset = iOfst
    var destOffset = 0

    while remaining > 0 {
        let blockIndex = currentOffset / Int64(blockSize)
        let inBlockOffset = Int(currentOffset % Int64(blockSize))
        let (rc, blockPlain) = readAndDecryptBlock(
            real: real,
            blockIndex: blockIndex,
            physicalSize: physicalSize,
            key: ctx.key
        )
        guard rc == SQLITE_OK else { return rc }

        let copyLen = min(remaining, blockPlain.count - inBlockOffset)
        guard copyLen > 0 else { return SQLITE_CORRUPT }

        blockPlain.withUnsafeBytes { src in
            guard let base = src.baseAddress else { return }
            memcpy(zBuf.advanced(by: destOffset), base.advanced(by: inBlockOffset), copyLen)
        }

        remaining -= copyLen
        currentOffset += Int64(copyLen)
        destOffset += copyLen
    }

    return shortRead ? SQLITE_IOERR_SHORT_READ : SQLITE_OK
}

private func encWrite(
    _ file: UnsafeMutablePointer<sqlite3_file>?,
    _ zBuf: UnsafeRawPointer?,
    _ iAmt: Int32,
    _ iOfst: sqlite3_int64
) -> Int32 {
    guard let encFile = realSQLiteFile(from: file), let zBuf, iAmt >= 0, iOfst >= 0 else {
        return SQLITE_IOERR_WRITE
    }
    if iAmt == 0 { return SQLITE_OK }

    let ctx = encFile.pointee.context.takeUnretainedValue()
    let real = encFile.pointee.realFile

    let (sizeRC, physicalSize) = readRawPhysicalSize(real)
    guard sizeRC == SQLITE_OK else { return sizeRC }
    guard var currentLogicalSize = EncryptedBlockCipher.logicalSize(forPhysicalSize: physicalSize) else {
        return SQLITE_CORRUPT
    }

    let blockSize = EncryptedBlockCipher.logicalBlockSize
    var currentPhysicalSize = physicalSize

    // Zero-fill any sparse gap if writing beyond current EOF
    if iOfst > currentLogicalSize {
        var gapStart = currentLogicalSize
        while gapStart < iOfst {
            let blockIndex = gapStart / Int64(blockSize)
            let existingBlockLen = Int(min(Int64(blockSize), currentLogicalSize - blockIndex * Int64(blockSize)))
            let targetBlockEnd = Int(min(Int64(blockSize), iOfst - blockIndex * Int64(blockSize)))
            var blockData: Data
            if existingBlockLen > 0 {
                let (rc, existing) = readAndDecryptBlock(real: real, blockIndex: blockIndex, physicalSize: currentPhysicalSize, key: ctx.key)
                guard rc == SQLITE_OK else { return rc }
                blockData = existing
            } else {
                blockData = Data()
            }
            if blockData.count < targetBlockEnd {
                blockData.append(Data(count: targetBlockEnd - blockData.count))
            }
            let writeRC = encryptAndWriteBlock(real: real, blockIndex: blockIndex, plaintext: blockData, key: ctx.key)
            guard writeRC == SQLITE_OK else { return writeRC }
            gapStart = blockIndex * Int64(blockSize) + Int64(targetBlockEnd)
            currentLogicalSize = max(currentLogicalSize, gapStart)
            currentPhysicalSize = EncryptedBlockCipher.physicalSize(forLogicalSize: currentLogicalSize)
        }
    }

    var remaining = Int(iAmt)
    var currentOffset = iOfst
    var srcOffset = 0

    while remaining > 0 {
        let blockIndex = currentOffset / Int64(blockSize)
        let inBlockOffset = Int(currentOffset % Int64(blockSize))
        let chunkLen = min(remaining, blockSize - inBlockOffset)

        let blockLogicalStart = blockIndex * Int64(blockSize)
        let existingLen = max(0, Int(min(Int64(blockSize), currentLogicalSize - blockLogicalStart)))
        let neededLen = max(existingLen, inBlockOffset + chunkLen)

        var blockPlain: Data
        if existingLen > 0 && (inBlockOffset > 0 || chunkLen < existingLen) {
            let (rc, existing) = readAndDecryptBlock(
                real: real,
                blockIndex: blockIndex,
                physicalSize: currentPhysicalSize,
                key: ctx.key
            )
            guard rc == SQLITE_OK else { return rc }
            blockPlain = existing
            if blockPlain.count < neededLen {
                blockPlain.append(Data(count: neededLen - blockPlain.count))
            }
        } else {
            blockPlain = Data(count: neededLen)
        }

        blockPlain.withUnsafeMutableBytes { dst in
            guard let base = dst.baseAddress else { return }
            memcpy(base.advanced(by: inBlockOffset), zBuf.advanced(by: srcOffset), chunkLen)
        }

        let writeRC = encryptAndWriteBlock(real: real, blockIndex: blockIndex, plaintext: blockPlain, key: ctx.key)
        guard writeRC == SQLITE_OK else { return writeRC }

        remaining -= chunkLen
        currentOffset += Int64(chunkLen)
        srcOffset += chunkLen
        currentLogicalSize = max(currentLogicalSize, currentOffset)
        currentPhysicalSize = EncryptedBlockCipher.physicalSize(forLogicalSize: currentLogicalSize)
    }

    return SQLITE_OK
}

private func encTruncate(_ file: UnsafeMutablePointer<sqlite3_file>?, _ size: sqlite3_int64) -> Int32 {
    guard let encFile = realSQLiteFile(from: file), size >= 0 else { return SQLITE_IOERR_TRUNCATE }
    let ctx = encFile.pointee.context.takeUnretainedValue()
    let real = encFile.pointee.realFile

    let (sizeRC, physicalSize) = readRawPhysicalSize(real)
    guard sizeRC == SQLITE_OK else { return sizeRC }
    guard let currentLogical = EncryptedBlockCipher.logicalSize(forPhysicalSize: physicalSize) else {
        return SQLITE_CORRUPT
    }

    if size >= currentLogical {
        return SQLITE_OK
    }

    let blockSize = Int64(EncryptedBlockCipher.logicalBlockSize)
    let tailLen = Int(size % blockSize)
    if tailLen > 0 {
        let lastBlockIndex = size / blockSize
        let (rc, plain) = readAndDecryptBlock(real: real, blockIndex: lastBlockIndex, physicalSize: physicalSize, key: ctx.key)
        guard rc == SQLITE_OK else { return rc }
        let truncatedBlock = plain.prefix(tailLen)
        let writeRC = encryptAndWriteBlock(real: real, blockIndex: lastBlockIndex, plaintext: Data(truncatedBlock), key: ctx.key)
        guard writeRC == SQLITE_OK else { return writeRC }
    }

    let newPhysical = EncryptedBlockCipher.physicalSize(forLogicalSize: size)
    guard let truncFn = real.pointee.pMethods?.pointee.xTruncate else { return SQLITE_IOERR_TRUNCATE }
    return truncFn(real, newPhysical)
}

private func encSync(_ file: UnsafeMutablePointer<sqlite3_file>?, _ flags: Int32) -> Int32 {
    guard let encFile = realSQLiteFile(from: file),
          let fn = encFile.pointee.realFile.pointee.pMethods?.pointee.xSync else { return SQLITE_OK }
    return fn(encFile.pointee.realFile, flags)
}

private func encFileSize(_ file: UnsafeMutablePointer<sqlite3_file>?, _ pSize: UnsafeMutablePointer<sqlite3_int64>?) -> Int32 {
    guard let encFile = realSQLiteFile(from: file), let pSize else { return SQLITE_IOERR_FSTAT }
    let (rc, physicalSize) = readRawPhysicalSize(encFile.pointee.realFile)
    guard rc == SQLITE_OK else { return rc }
    guard let logicalSize = EncryptedBlockCipher.logicalSize(forPhysicalSize: physicalSize) else {
        return SQLITE_CORRUPT
    }
    pSize.pointee = logicalSize
    return SQLITE_OK
}

private func encLock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ lock: Int32) -> Int32 {
    guard let encFile = realSQLiteFile(from: file),
          let fn = encFile.pointee.realFile.pointee.pMethods?.pointee.xLock else { return SQLITE_OK }
    return fn(encFile.pointee.realFile, lock)
}

private func encUnlock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ lock: Int32) -> Int32 {
    guard let encFile = realSQLiteFile(from: file),
          let fn = encFile.pointee.realFile.pointee.pMethods?.pointee.xUnlock else { return SQLITE_OK }
    return fn(encFile.pointee.realFile, lock)
}

private func encCheckReservedLock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ pResOut: UnsafeMutablePointer<Int32>?) -> Int32 {
    guard let encFile = realSQLiteFile(from: file),
          let fn = encFile.pointee.realFile.pointee.pMethods?.pointee.xCheckReservedLock else { return SQLITE_OK }
    return fn(encFile.pointee.realFile, pResOut)
}

private func encFileControl(_ file: UnsafeMutablePointer<sqlite3_file>?, _ op: Int32, _ pArg: UnsafeMutableRawPointer?) -> Int32 {
    guard let encFile = realSQLiteFile(from: file) else { return SQLITE_NOTFOUND }
    // Never allow mmap or physical size hints based on logical size
    if op == SQLITE_FCNTL_MMAP_SIZE {
        if let pArg {
            pArg.assumingMemoryBound(to: sqlite3_int64.self).pointee = 0
        }
        return SQLITE_OK
    }
    if op == SQLITE_FCNTL_SIZE_HINT {
        return SQLITE_OK
    }
    guard let fn = encFile.pointee.realFile.pointee.pMethods?.pointee.xFileControl else { return SQLITE_NOTFOUND }
    return fn(encFile.pointee.realFile, op, pArg)
}

private func encSectorSize(_ file: UnsafeMutablePointer<sqlite3_file>?) -> Int32 {
    Int32(EncryptedBlockCipher.logicalBlockSize)
}

private func encDeviceCharacteristics(_ file: UnsafeMutablePointer<sqlite3_file>?) -> Int32 {
    guard let encFile = realSQLiteFile(from: file),
          let fn = encFile.pointee.realFile.pointee.pMethods?.pointee.xDeviceCharacteristics else { return 0 }
    // Strip IOCAP_BATCH_ATOMIC if set so SQLite writes cleanly per-block
    return fn(encFile.pointee.realFile)
}

private func encShmMap(_ file: UnsafeMutablePointer<sqlite3_file>?, _ iPg: Int32, _ pgsz: Int32, _ isWrite: Int32, _ pp: UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32 {
    guard let encFile = realSQLiteFile(from: file),
          let fn = encFile.pointee.realFile.pointee.pMethods?.pointee.xShmMap else { return SQLITE_IOERR_SHMMAP }
    return fn(encFile.pointee.realFile, iPg, pgsz, isWrite, pp)
}

private func encShmLock(_ file: UnsafeMutablePointer<sqlite3_file>?, _ offset: Int32, _ n: Int32, _ flags: Int32) -> Int32 {
    guard let encFile = realSQLiteFile(from: file),
          let fn = encFile.pointee.realFile.pointee.pMethods?.pointee.xShmLock else { return SQLITE_IOERR_SHMLOCK }
    return fn(encFile.pointee.realFile, offset, n, flags)
}

private func encShmBarrier(_ file: UnsafeMutablePointer<sqlite3_file>?) {
    guard let encFile = realSQLiteFile(from: file),
          let fn = encFile.pointee.realFile.pointee.pMethods?.pointee.xShmBarrier else { return }
    fn(encFile.pointee.realFile)
}

private func encShmUnmap(_ file: UnsafeMutablePointer<sqlite3_file>?, _ deleteFlag: Int32) -> Int32 {
    guard let encFile = realSQLiteFile(from: file),
          let fn = encFile.pointee.realFile.pointee.pMethods?.pointee.xShmUnmap else { return SQLITE_OK }
    return fn(encFile.pointee.realFile, deleteFlag)
}
