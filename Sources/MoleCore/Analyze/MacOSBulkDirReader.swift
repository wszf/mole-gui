import Darwin
import Foundation

/// Low-level macOS directory entry metadata collected via `getattrlistbulk(2)`
/// with automatic fallback to `fdopendir`/`readdir` + `fstatat(AT_SYMLINK_NOFOLLOW)`.
///
/// Inspired by DiskTree (`macos.rs`, MIT License — Tobi Lütke / Jason Lee).
public enum RawEntryKind: Sendable, Equatable {
    case file
    case directory
    case symlink
    case other
}

public struct RawDirEntry: Sendable, Equatable {
    public let name: String
    public let kind: RawEntryKind
    /// Physical allocated bytes on disk (`ATTR_FILE_ALLOCSIZE` / `st_blocks * 512`).
    public let allocatedBytes: Int64
    /// Apparent/logical byte length (`ATTR_FILE_DATALENGTH` / `st_size`).
    public let apparentBytes: Int64
    public let device: UInt64
    public let inode: UInt64
    public let linkCount: UInt32
    public let flags: UInt32
    /// Modification time seconds since Unix epoch (`st_mtimespec.tv_sec`).
    public let mtimeSec: Int64
    /// Modification time nanoseconds (`st_mtimespec.tv_nsec`).
    public let mtimeNsec: Int64

    /// `SF_DATALESS` from `<sys/stat.h>` (`0x40000000`).
    public static let sfDatalessFlag: UInt32 = 0x4000_0000

    public var isDataless: Bool {
        (flags & Self.sfDatalessFlag) != 0
    }

    public init(
        name: String,
        kind: RawEntryKind,
        allocatedBytes: Int64,
        apparentBytes: Int64,
        device: UInt64,
        inode: UInt64,
        linkCount: UInt32,
        flags: UInt32,
        mtimeSec: Int64 = 0,
        mtimeNsec: Int64 = 0
    ) {
        self.name = name
        self.kind = kind
        self.allocatedBytes = allocatedBytes
        self.apparentBytes = apparentBytes
        self.device = device
        self.inode = inode
        self.linkCount = linkCount
        self.flags = flags
        self.mtimeSec = mtimeSec
        self.mtimeNsec = mtimeNsec
    }
}

public struct PosixErrnoError: Error, Sendable, Equatable {
    public let code: Int32

    public init(_ code: Int32) {
        self.code = code
    }
}

public struct RawDirEntryError: Sendable, Equatable {
    public let name: String?
    public let errnoCode: Int32

    public init(name: String?, errnoCode: Int32) {
        self.name = name
        self.errnoCode = errnoCode
    }
}

public struct RawDirListing: Sendable {
    public var entries: [RawDirEntry]
    public var entryErrors: [RawDirEntryError]
    public var usedBulkAPI: Bool

    public init(entries: [RawDirEntry] = [], entryErrors: [RawDirEntryError] = [], usedBulkAPI: Bool = true) {
        self.entries = entries
        self.entryErrors = entryErrors
        self.usedBulkAPI = usedBulkAPI
    }
}

/// Reusable 64 KB aligned scratch buffer owned by a single scanner worker thread.
public final class BulkDirBuffer {
    public static let capacity = 64 * 1024
    let storage: UnsafeMutableRawBufferPointer

    public init() {
        self.storage = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.capacity, alignment: 8)
    }

    deinit {
        storage.deallocate()
    }
}

public enum MacOSBulkDirReader {
    // Stable macOS `<sys/attr.h>` and `<sys/vnode.h>` ABI bitmasks.
    private static let attrBitMapCount: UInt16 = 5
    private static let attrCmnName: UInt32 = 0x0000_0001
    private static let attrCmnDevID: UInt32 = 0x0000_0002
    private static let attrCmnObjType: UInt32 = 0x0000_0008
    private static let attrCmnModTime: UInt32 = 0x0000_0400
    private static let attrCmnFlags: UInt32 = 0x0004_0000
    private static let attrCmnFileID: UInt32 = 0x0200_0000
    private static let attrCmnError: UInt32 = 0x2000_0000
    private static let attrCmnReturnedAttrs: UInt32 = 0x8000_0000

    private static let attrFileLinkCount: UInt32 = 0x0000_0001
    private static let attrFileAllocSize: UInt32 = 0x0000_0004
    private static let attrFileDataLength: UInt32 = 0x0000_0200

    private static let vnodeReg: UInt32 = 1
    private static let vnodeDir: UInt32 = 2
    private static let vnodeLnk: UInt32 = 5

    private static let requestedCommonAttrs: UInt32 =
        attrCmnReturnedAttrs | attrCmnName | attrCmnDevID | attrCmnObjType
            | attrCmnModTime | attrCmnFlags | attrCmnFileID | attrCmnError
    private static let requiredCommonAttrs: UInt32 =
        attrCmnDevID | attrCmnObjType | attrCmnModTime | attrCmnFlags | attrCmnFileID
    private static let requestedFileAttrs: UInt32 =
        attrFileLinkCount | attrFileAllocSize | attrFileDataLength

    /// Reads all immediate entries of `path` without following symlinks at `path` itself
    /// or on any child entry. Returns POSIX `errno` on directory-open failure.
    public static func readDirectory(
        at path: String,
        useBulkAPI: Bool = true,
        buffer: BulkDirBuffer? = nil,
        shouldCancel: () -> Bool = { false }
    ) -> Result<RawDirListing, PosixErrnoError> {
        let fd = path.withCString { cPath in
            Darwin.open(cPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        }
        if fd < 0 {
            return .failure(PosixErrnoError(errno))
        }

        if !useBulkAPI {
            return readFallback(consumingFD: fd, shouldCancel: shouldCancel)
        }

        let activeBuffer = buffer ?? BulkDirBuffer()
        var entries: [RawDirEntry] = []
        var entryErrors: [RawDirEntryError] = []
        entries.reserveCapacity(64)

        var attrList = attrlist(
            bitmapcount: attrBitMapCount,
            reserved: 0,
            commonattr: requestedCommonAttrs,
            volattr: 0,
            dirattr: 0,
            fileattr: requestedFileAttrs,
            forkattr: 0
        )

        var isFirstFill = true
        let basePtr = activeBuffer.storage.baseAddress!
        let bufSize = activeBuffer.storage.count

        while !shouldCancel() {
            var count: Int32 = 0
            while true {
                count = Darwin.getattrlistbulk(fd, &attrList, basePtr, bufSize, 0)
                if count >= 0 { break }
                if errno == EINTR { continue }
                break
            }

            if count < 0 {
                let err = errno
                if isFirstFill && (err == ENOTSUP || err == ENOSYS || err == EINVAL) {
                    _ = Darwin.lseek(fd, 0, SEEK_SET)
                    return readFallback(consumingFD: fd, shouldCancel: shouldCancel)
                }
                Darwin.close(fd)
                return .failure(PosixErrnoError(err))
            }

            isFirstFill = false
            if count == 0 {
                break
            }

            var offset = 0
            for _ in 0..<Int(count) {
                guard offset + 24 <= bufSize else {
                    Darwin.close(fd)
                    return .failure(PosixErrnoError(EIO))
                }
                let recordLength = Int(basePtr.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                guard recordLength >= 24, offset + recordLength <= bufSize else {
                    Darwin.close(fd)
                    return .failure(PosixErrnoError(EIO))
                }

                let recordEnd = offset + recordLength
                let returnedCommon = basePtr.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)
                let returnedFile = basePtr.loadUnaligned(fromByteOffset: offset + 16, as: UInt32.self)
                var cursor = offset + 24

                // In getattrlistbulk(2), ATTR_CMN_ERROR appears BEFORE ATTR_CMN_NAME when returned.
                var itemErrno: Int32 = 0
                if (returnedCommon & attrCmnError) != 0 {
                    guard cursor + 4 <= recordEnd else {
                        Darwin.close(fd)
                        return .failure(PosixErrnoError(EIO))
                    }
                    itemErrno = Int32(bitPattern: basePtr.loadUnaligned(fromByteOffset: cursor, as: UInt32.self))
                    cursor += 4
                }

                // ATTR_CMN_NAME: attrreference_t { int32_t offset; uint32_t length (incl. NUL); }
                var entryName: String?
                var nameStart = 0
                var nameCStringLen = 0
                if (returnedCommon & attrCmnName) != 0 {
                    guard cursor + 8 <= recordEnd else {
                        Darwin.close(fd)
                        return .failure(PosixErrnoError(EIO))
                    }
                    let refPos = cursor
                    let dataOffset = Int(basePtr.loadUnaligned(fromByteOffset: cursor, as: Int32.self))
                    let dataLength = Int(basePtr.loadUnaligned(fromByteOffset: cursor + 4, as: UInt32.self))
                    cursor += 8

                    let start = refPos + dataOffset
                    guard dataLength >= 1, start >= offset, start + dataLength <= recordEnd else {
                        Darwin.close(fd)
                        return .failure(PosixErrnoError(EIO))
                    }
                    nameStart = start
                    nameCStringLen = dataLength - 1
                    let nameBytes = UnsafeBufferPointer(
                        start: basePtr.advanced(by: start).assumingMemoryBound(to: UInt8.self),
                        count: nameCStringLen
                    )
                    entryName = String(decoding: nameBytes, as: UTF8.self)
                }

                if itemErrno != 0 {
                    if itemErrno != ENOENT {
                        entryErrors.append(RawDirEntryError(name: entryName, errnoCode: itemErrno))
                    }
                    offset = recordEnd
                    continue
                }

                guard let name = entryName else {
                    offset = recordEnd
                    continue
                }
                if name == "." || name == ".." {
                    offset = recordEnd
                    continue
                }

                var parsedEntry: RawDirEntry?
                if (returnedCommon & requiredCommonAttrs) == requiredCommonAttrs {
                    // Check remaining bytes for dev(4) + objtype(4) + modtime(16) + flags(4) + fileid(8) = 36 bytes
                    if cursor + 36 <= recordEnd {
                        let devRaw = basePtr.loadUnaligned(fromByteOffset: cursor, as: Int32.self)
                        cursor += 4
                        let objType = basePtr.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                        cursor += 4
                        let mtimeSec = basePtr.loadUnaligned(fromByteOffset: cursor, as: Int64.self)
                        cursor += 8
                        let mtimeNsec = basePtr.loadUnaligned(fromByteOffset: cursor, as: Int64.self)
                        cursor += 8
                        let flags = basePtr.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                        cursor += 4
                        let fileID = basePtr.loadUnaligned(fromByteOffset: cursor, as: UInt64.self)
                        cursor += 8

                        let kind: RawEntryKind
                        switch objType {
                        case vnodeDir: kind = .directory
                        case vnodeLnk: kind = .symlink
                        case vnodeReg: kind = .file
                        default: kind = .other
                        }

                        // Always stat directories via `fstatat(dirfd, name, AT_SYMLINK_NOFOLLOW)`:
                        // On macOS, `getattrlistbulk` reports a mount point's covered directory `dev_t`
                        // (the parent volume's device), whereas `fstatat` reports the mounted volume's `st_dev`
                        // so the walker never crosses filesystem boundaries.
                        if kind == .directory {
                            parsedEntry = nil
                        } else if kind == .file {
                            if (returnedFile & requestedFileAttrs) == requestedFileAttrs, cursor + 20 <= recordEnd {
                                let linkCount = basePtr.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                                cursor += 4
                                let allocSize = basePtr.loadUnaligned(fromByteOffset: cursor, as: Int64.self)
                                cursor += 8
                                let dataLen = basePtr.loadUnaligned(fromByteOffset: cursor, as: Int64.self)
                                parsedEntry = RawDirEntry(
                                    name: name,
                                    kind: .file,
                                    allocatedBytes: max(0, allocSize),
                                    apparentBytes: max(0, dataLen),
                                    device: UInt64(bitPattern: Int64(devRaw)),
                                    inode: fileID,
                                    linkCount: linkCount,
                                    flags: flags,
                                    mtimeSec: mtimeSec,
                                    mtimeNsec: mtimeNsec
                                )
                            } else {
                                parsedEntry = nil
                            }
                        } else {
                            // Symlink or special node: do not follow, 0 counted bytes.
                            parsedEntry = RawDirEntry(
                                name: name,
                                kind: kind,
                                allocatedBytes: 0,
                                apparentBytes: 0,
                                device: UInt64(bitPattern: Int64(devRaw)),
                                inode: fileID,
                                linkCount: 1,
                                flags: flags,
                                mtimeSec: mtimeSec,
                                mtimeNsec: mtimeNsec
                            )
                        }
                    }
                }

                if let parsedEntry {
                    entries.append(parsedEntry)
                } else {
                    // Fallback `fstatat` for directories (mount-point st_dev accuracy) or partial attributes.
                    let cNamePtr = basePtr.advanced(by: nameStart).assumingMemoryBound(to: CChar.self)
                    switch statAt(dirfd: fd, cName: cNamePtr, name: name) {
                    case .success(let entry):
                        entries.append(entry)
                    case .failure(let err):
                        if err.code != ENOENT {
                            entryErrors.append(RawDirEntryError(name: name, errnoCode: err.code))
                        }
                    }
                }

                offset = recordEnd
            }
        }

        Darwin.close(fd)
        return .success(RawDirListing(entries: entries, entryErrors: entryErrors, usedBulkAPI: true))
    }

    /// Portable fallback using `fdopendir` + `readdir` + `fstatat(AT_SYMLINK_NOFOLLOW)`.
    /// Consumes and closes `fd`.
    private static func readFallback(
        consumingFD fd: Int32,
        shouldCancel: () -> Bool
    ) -> Result<RawDirListing, PosixErrnoError> {
        guard let dir = Darwin.fdopendir(fd) else {
            let err = errno
            Darwin.close(fd)
            return .failure(PosixErrnoError(err))
        }
        defer { Darwin.closedir(dir) }

        var entries: [RawDirEntry] = []
        var entryErrors: [RawDirEntryError] = []
        entries.reserveCapacity(64)

        while !shouldCancel() {
            errno = 0
            guard let dentPtr = Darwin.readdir(dir) else {
                let err = errno
                if err != 0 {
                    entryErrors.append(RawDirEntryError(name: nil, errnoCode: err))
                }
                break
            }

            let namlen = Int(dentPtr.pointee.d_namlen)
            let nameAndStat: (String, Result<RawDirEntry, PosixErrnoError>)? = withUnsafePointer(to: dentPtr.pointee.d_name) { nameTuplePtr in
                nameTuplePtr.withMemoryRebound(to: CChar.self, capacity: namlen + 1) { cStr in
                    let bytes = UnsafeBufferPointer(
                        start: UnsafeRawPointer(cStr).assumingMemoryBound(to: UInt8.self),
                        count: namlen
                    )
                    let name = String(decoding: bytes, as: UTF8.self)
                    if name == "." || name == ".." {
                        return nil
                    }
                    return (name, statAt(dirfd: Darwin.dirfd(dir), cName: cStr, name: name))
                }
            }

            guard let (name, result) = nameAndStat else { continue }
            switch result {
            case .success(let entry):
                entries.append(entry)
            case .failure(let err):
                if err.code != ENOENT {
                    entryErrors.append(RawDirEntryError(name: name, errnoCode: err.code))
                }
            }
        }

        return .success(RawDirListing(entries: entries, entryErrors: entryErrors, usedBulkAPI: false))
    }

    private static func statAt(dirfd: Int32, cName: UnsafePointer<CChar>, name: String) -> Result<RawDirEntry, PosixErrnoError> {
        var st = Darwin.stat()
        if Darwin.fstatat(dirfd, cName, &st, AT_SYMLINK_NOFOLLOW) != 0 {
            return .failure(PosixErrnoError(errno))
        }
        return .success(entryFromStat(name: name, st: st))
    }

    public static func lstatEntry(at path: String, name: String? = nil) -> Result<RawDirEntry, PosixErrnoError> {
        var st = Darwin.stat()
        let rc = path.withCString { cPath in
            Darwin.lstat(cPath, &st)
        }
        if rc != 0 {
            return .failure(PosixErrnoError(errno))
        }
        let resolvedName = name ?? ((path as NSString).lastPathComponent.isEmpty ? path : (path as NSString).lastPathComponent)
        return .success(entryFromStat(name: resolvedName, st: st))
    }

    private static func entryFromStat(name: String, st: Darwin.stat) -> RawDirEntry {
        let modeType = st.st_mode & S_IFMT
        let kind: RawEntryKind
        switch modeType {
        case S_IFDIR: kind = .directory
        case S_IFLNK: kind = .symlink
        case S_IFREG: kind = .file
        default: kind = .other
        }
        let apparent: Int64 = (kind == .file) ? max(0, Int64(st.st_size)) : 0
        let allocated: Int64 = (kind == .file) ? max(0, Int64(st.st_blocks)).multipliedReportingOverflow(by: 512).partialValue : 0
        return RawDirEntry(
            name: name,
            kind: kind,
            allocatedBytes: allocated,
            apparentBytes: apparent,
            device: UInt64(bitPattern: Int64(st.st_dev)),
            inode: UInt64(st.st_ino),
            linkCount: UInt32(st.st_nlink),
            flags: st.st_flags,
            mtimeSec: Int64(st.st_mtimespec.tv_sec),
            mtimeNsec: Int64(st.st_mtimespec.tv_nsec)
        )
    }

    /// Localized Chinese reason for common POSIX errors encountered during read-only scans.
    public static func localizedReason(for errnoCode: Int32) -> String {
        switch errnoCode {
        case EACCES, EPERM:
            return "权限不足（系统或隐私保护）"
        case ENOTDIR:
            return "目标不是目录"
        case ELOOP:
            return "符号链接层级过多"
        case EIO:
            return "磁盘 I/O 读取错误"
        case ENAMETOOLONG:
            return "路径过长"
        default:
            if let cMsg = strerror(errnoCode) {
                return String(cString: cMsg)
            }
            return "错误码 \(errnoCode)"
        }
    }
}
