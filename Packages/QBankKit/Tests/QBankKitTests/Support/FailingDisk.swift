import Foundation
import SQLite3
import Synchronization

/// A disk that can fail one write with a real I/O error, for a test that needs SQLite to meet one at
/// a chosen statement. It is a SQLite VFS over the default one: a connection opened on `uri(for:)`
/// reads and writes through it, and everything passes straight through until a write is set to fail.
/// Each disk is told apart by an id in that URI, so tests running at once never fail each other's writes.
struct FailingDisk {
    /// SQLite's `SQLITE_IOERR_WRITE`, which Swift does not import, and the code of the failed write.
    static let writeError = SQLITE_IOERR | (3 << 8)

    private let id = UUID().uuidString

    /// The `file:` URI that opens `path` on this disk.
    func uri(for path: String) -> String {
        FailingVFS.register()
        return "\(URL(filePath: path).absoluteString)?vfs=\(FailingVFS.name)&disk=\(id)"
    }

    /// Runs `body` with the disk set to fail its next write, then sets it back.
    @discardableResult
    func failingNextWrite<Result, Failure: Error>(_ body: () throws(Failure) -> Result) throws(Failure) -> Result {
        FailingVFS.armed.withLock { _ = $0.insert(id) }
        defer { FailingVFS.armed.withLock { _ = $0.remove(id) } }
        return try body()
    }
}

/// The VFS behind every `FailingDisk`. SQLite gives each file it opens `szOsFile` bytes: this VFS
/// keeps its own methods and the file's name at the front, and the default VFS's file after them.
private enum FailingVFS {
    static let name = "qbank-failing-disk"
    /// The disks whose next write fails.
    static let armed = Mutex<Set<String>>([])

    private static let nameOffset = MemoryLayout<sqlite3_file>.stride
    private static let fileOffset = nameOffset + MemoryLayout<UnsafePointer<CChar>?>.stride

    nonisolated(unsafe) private static let base = sqlite3_vfs_find(nil)!

    private static func inner(_ file: UnsafeMutablePointer<sqlite3_file>?) -> UnsafeMutablePointer<sqlite3_file> {
        (UnsafeMutableRawPointer(file!) + fileOffset).assumingMemoryBound(to: sqlite3_file.self)
    }

    private static func methods(_ file: UnsafeMutablePointer<sqlite3_file>?) -> sqlite3_io_methods {
        inner(file).pointee.pMethods.pointee
    }

    /// Whether this write is the one an armed disk fails, which disarms the disk.
    private static func failsWrite(_ file: UnsafeMutablePointer<sqlite3_file>?) -> Bool {
        // SQLite keeps the name valid until the file closes, and the database's URI parameters
        // readable through a journal's name too. A temporary file has no name.
        let name = UnsafeMutableRawPointer(file!).load(fromByteOffset: nameOffset, as: UnsafePointer<CChar>?.self)
        guard let disk = name.flatMap({ sqlite3_uri_parameter($0, "disk") }).map({ String(cString: $0) }) else { return false }
        return armed.withLock { $0.remove(disk) != nil }
    }

    nonisolated(unsafe) private static let ioMethods: UnsafeMutablePointer<sqlite3_io_methods> = {
        let pointer = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 1)
        // Version 1 leaves out shared memory and memory mapping, which a rollback journal never uses.
        pointer.initialize(
            to: sqlite3_io_methods(
                iVersion: 1,
                xClose: { methods($0).xClose(inner($0)) },
                xRead: { methods($0).xRead(inner($0), $1, $2, $3) },
                xWrite: { failsWrite($0) ? FailingDisk.writeError : methods($0).xWrite(inner($0), $1, $2, $3) },
                xTruncate: { methods($0).xTruncate(inner($0), $1) },
                xSync: { methods($0).xSync(inner($0), $1) },
                xFileSize: { methods($0).xFileSize(inner($0), $1) },
                xLock: { methods($0).xLock(inner($0), $1) },
                xUnlock: { methods($0).xUnlock(inner($0), $1) },
                xCheckReservedLock: { methods($0).xCheckReservedLock(inner($0), $1) },
                xFileControl: { methods($0).xFileControl(inner($0), $1, $2) },
                xSectorSize: { methods($0).xSectorSize(inner($0)) },
                xDeviceCharacteristics: { methods($0).xDeviceCharacteristics(inner($0)) },
                xShmMap: nil, xShmLock: nil, xShmBarrier: nil, xShmUnmap: nil, xFetch: nil, xUnfetch: nil))
        return pointer
    }()

    /// Registers the VFS the first time a disk asks for it; it then lives as long as the process.
    private static let registration: Void = {
        let vfs = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
        vfs.initialize(to: base.pointee)
        vfs.pointee.pNext = nil
        vfs.pointee.zName = UnsafePointer(strdup(name))
        vfs.pointee.szOsFile = Int32(fileOffset) + base.pointee.szOsFile
        vfs.pointee.xOpen = { _, name, file, flags, outFlags in
            UnsafeMutableRawPointer(file!).storeBytes(of: name, toByteOffset: nameOffset, as: UnsafePointer<CChar>?.self)
            let code = base.pointee.xOpen(base, name, inner(file), flags, outFlags)
            // SQLite closes a file whose methods are set even when its open failed.
            file!.pointee.pMethods = inner(file).pointee.pMethods == nil ? nil : UnsafePointer(ioMethods)
            return code
        }
        let code = sqlite3_vfs_register(vfs, 0)
        precondition(code == SQLITE_OK, "could not register the failing disk: \(code)")
    }()

    static func register() { registration }
}
