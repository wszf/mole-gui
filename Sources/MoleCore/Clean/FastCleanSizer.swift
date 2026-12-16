import Darwin
import Foundation

// MARK: - Sizing Configuration & Result

public enum FastCleanSizeMode: String, Sendable, Equatable {
    /// Uses `MacOSBulkDirReader` (`getattrlistbulk` `ATTR_FILE_ALLOCSIZE` / `st_blocks * 512`) only.
    /// Fastest mode; may count shared APFS clone blocks that deleting one clone will not free.
    case allocatedBlocks
    /// Matches Mole 1.75.0 `_cleanup_path_sizes_kb` (`vendor/mole-runtime/bin/clean.sh:761-809`):
    /// requests `ATTR_CMNEXT_PRIVATESIZE` inline inside `getattrlistbulk(FSOPT_ATTR_CMN_EXTENDED)`
    /// (with fallback to `MacOSBulkDirReader` / `getattrlist`) so shared APFS clone blocks are excluded
    /// with zero per-file syscalls.
    case apfsPrivateSize
}

public struct FastCleanSizeMeasurement: Sendable, Equatable {
    /// Exact measured bytes (or `nil` when measurement timed out / was cancelled / unreadable).
    public let rawBytes: Int64?
    /// Bytes rounded up to 1 KiB blocks (`ceil(rawBytes / 1024) * 1024`), matching Mole's
    /// `int(($bytes + 1023) / 1024) * 1024` reporting (`vendor/mole-runtime/bin/clean.sh:806, 495`).
    public let kibRoundedBytes: Int64?
    public let regularFileCount: Int
    public let timedOut: Bool

    public init(rawBytes: Int64?, regularFileCount: Int = 0, timedOut: Bool = false) {
        self.rawBytes = rawBytes
        if let rawBytes {
            if rawBytes <= 0 {
                self.kibRoundedBytes = 0
            } else {
                self.kibRoundedBytes = ((rawBytes + 1023) / 1024) * 1024
            }
        } else {
            self.kibRoundedBytes = nil
        }
        self.regularFileCount = regularFileCount
        self.timedOut = timedOut
    }
}

// MARK: - Fast Native Parallel Sizer

/// Measures candidate files and directories in parallel using `getattrlistbulk(2)`
/// (requesting `ATTR_CMNEXT_PRIVATESIZE` inline via `FSOPT_ATTR_CMN_EXTENDED` for APFS private size)
/// with automatic fallback to `MacOSBulkDirReader`, bounded concurrency, per-target timeouts,
/// same-device containment, and hardlink accounting.
public enum FastCleanSizer {
    private static let attrBitMapCount: UInt16 = 5
    private static let attrCmnName: UInt32 = 0x0000_0001
    private static let attrCmnDevID: UInt32 = 0x0000_0002
    private static let attrCmnObjType: UInt32 = 0x0000_0008
    private static let attrCmnFlags: UInt32 = 0x0004_0000
    private static let attrCmnFileID: UInt32 = 0x0200_0000
    private static let attrCmnError: UInt32 = 0x2000_0000
    private static let attrCmnReturnedAttrs: UInt32 = 0x8000_0000

    private static let attrFileLinkCount: UInt32 = 0x0000_0001
    private static let attrFileAllocSize: UInt32 = 0x0000_0004
    private static let attrCmnExtPrivateSize: UInt32 = 0x0000_0008

    private static let vnodeReg: UInt32 = 1
    private static let vnodeDir: UInt32 = 2
    private static let ufCompressedFlag: UInt32 = 0x20
    private static let sfDatalessFlag: UInt32 = 0x4000_0000

    private static let fsoptNoFollow: UInt32 = 0x01
    private static let fsoptAttrCmnExtended: UInt32 = 0x20

    /// One-shot snapshot of mounted filesystem paths via `getfsstat(2)` (`MNT_NOWAIT`).
    /// Eliminates redundant per-directory `fstatat` calls for 99.999% of directories while
    /// preserving strict same-device (`-mount`) safety whenever a mount point is encountered.
    public static func currentMountPointPaths() -> Set<String> {
        let count = Darwin.getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        let capacity = Int(count) + 8
        var mounts = [Darwin.statfs](repeating: Darwin.statfs(), count: capacity)
        let actual = Darwin.getfsstat(&mounts, Int32(capacity * MemoryLayout<Darwin.statfs>.stride), MNT_NOWAIT)
        guard actual > 0 else { return [] }
        var set = Set<String>()
        set.reserveCapacity(Int(actual))
        for i in 0..<min(Int(actual), capacity) {
            let mntPath = withUnsafePointer(to: mounts[i].f_mntonname) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { cStr in
                    String(cString: cStr)
                }
            }
            if !mntPath.isEmpty {
                set.insert(mntPath)
            }
        }
        return set
    }

    private struct HardlinkKey: Hashable {
        let device: UInt64
        let inode: UInt64
    }

    private struct HardlinkAccum {
        var seenCount: UInt32
        let linkCount: UInt32
        let sizeBytes: Int64
    }

    /// Measures a single file or directory synchronously on the calling worker thread.
    /// Never follows symlinks, never crosses mount points, respects `timeout` and `shouldCancel`.
    public static func measurePath(
        _ path: String,
        mode: FastCleanSizeMode = .apfsPrivateSize,
        timeout: TimeInterval = 15.0,
        buffer: BulkDirBuffer? = nil,
        mountPoints: Set<String>? = nil,
        shouldCancel: () -> Bool = { false }
    ) -> FastCleanSizeMeasurement {
        guard !shouldCancel() else {
            return FastCleanSizeMeasurement(rawBytes: nil, timedOut: false)
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        let timeoutNs: UInt64 = timeout > 0
            ? UInt64(min(timeout, 3600) * 1_000_000_000)
            : 0
        let deadlineNs: UInt64 = timeoutNs > 0 ? startNs &+ timeoutNs : 0

        var timedOut = false
        func checkStop() -> Bool {
            if shouldCancel() { return true }
            if deadlineNs > 0 && DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                timedOut = true
                return true
            }
            return false
        }

        // Lstat the root (`bin/clean.sh:782-783`): symlinks and missing targets count as 0.
        let rootEntry: RawDirEntry
        switch MacOSBulkDirReader.lstatEntry(at: path) {
        case .success(let entry):
            rootEntry = entry
        case .failure:
            return FastCleanSizeMeasurement(rawBytes: 0, regularFileCount: 0, timedOut: false)
        }

        if rootEntry.kind == .symlink {
            return FastCleanSizeMeasurement(rawBytes: 0, regularFileCount: 0, timedOut: false)
        }

        if rootEntry.kind == .file {
            if rootEntry.linkCount > 1 {
                // Mirrors `bin/clean.sh:794-805`: single hardlinked file with nlink > 1
                // has external links outside this root, so removing it frees 0 blocks.
                return FastCleanSizeMeasurement(rawBytes: 0, regularFileCount: 1, timedOut: false)
            }
            let size = effectiveSingleFileBytes(path: path, entry: rootEntry, mode: mode)
            return FastCleanSizeMeasurement(rawBytes: size, regularFileCount: 1, timedOut: false)
        }

        guard rootEntry.kind == .directory else {
            return FastCleanSizeMeasurement(rawBytes: 0, regularFileCount: 0, timedOut: false)
        }

        let rootDevice = rootEntry.device
        let activeBuffer = buffer ?? BulkDirBuffer()
        let activeMountPoints = mountPoints ?? currentMountPointPaths()
        var totalBytes: Int64 = 0
        var fileCount = 0
        var hardlinks: [HardlinkKey: HardlinkAccum] = [:]
        var stack: [String] = [path]
        stack.reserveCapacity(64)

        let wantPrivate = (mode == .apfsPrivateSize)
        var checkCounter = 0
        while let dirPath = stack.popLast() {
            checkCounter += 1
            if (checkCounter & 15) == 0 && checkStop() {
                break
            }

            if !accumulateDirectoryFast(
                at: dirPath,
                rootDevice: rootDevice,
                mountPoints: activeMountPoints,
                wantPrivateSize: wantPrivate,
                buffer: activeBuffer,
                stack: &stack,
                totalBytes: &totalBytes,
                fileCount: &fileCount,
                hardlinks: &hardlinks,
                shouldCancel: checkStop
            ) {
                // Fallback to MacOSBulkDirReader if bulk extended attributes aren't supported on this FS.
                guard case .success(let listing) = MacOSBulkDirReader.readDirectory(
                    at: dirPath,
                    useBulkAPI: true,
                    buffer: activeBuffer,
                    shouldCancel: checkStop
                ) else {
                    continue
                }
                for entry in listing.entries where entry.device == rootDevice {
                    switch entry.kind {
                    case .directory:
                        if !entry.isDataless {
                            stack.append(dirPath == "/" ? "/\(entry.name)" : "\(dirPath)/\(entry.name)")
                        }
                    case .file:
                        fileCount += 1
                        let size = entry.allocatedBytes
                        if entry.linkCount > 1 {
                            let key = HardlinkKey(device: entry.device, inode: entry.inode)
                            if var existing = hardlinks[key] {
                                existing.seenCount &+= 1
                                hardlinks[key] = existing
                            } else {
                                hardlinks[key] = HardlinkAccum(seenCount: 1, linkCount: entry.linkCount, sizeBytes: size)
                            }
                        } else {
                            totalBytes &+= size
                        }
                    case .symlink, .other:
                        continue
                    }
                }
            }
        }

        if shouldCancel() {
            return FastCleanSizeMeasurement(rawBytes: nil, regularFileCount: fileCount, timedOut: false)
        }
        if timedOut {
            return FastCleanSizeMeasurement(rawBytes: nil, regularFileCount: fileCount, timedOut: true)
        }

        for accum in hardlinks.values where accum.seenCount == accum.linkCount {
            totalBytes &+= accum.sizeBytes
        }

        return FastCleanSizeMeasurement(rawBytes: max(0, totalBytes), regularFileCount: fileCount, timedOut: false)
    }

    /// Reads one directory using `getattrlistbulk(2)` with `FSOPT_ATTR_CMN_EXTENDED` so both
    /// `ATTR_FILE_ALLOCSIZE` and APFS `ATTR_CMNEXT_PRIVATESIZE` arrive in the exact same bulk
    /// kernel call — zero per-file `getattrlist` syscalls!
    /// Returns `false` only if `getattrlistbulk` reports ENOTSUP/ENOSYS/EINVAL on first fill.
    private static func accumulateDirectoryFast(
        at dirPath: String,
        rootDevice: UInt64,
        mountPoints: Set<String>,
        wantPrivateSize: Bool,
        buffer: BulkDirBuffer,
        stack: inout [String],
        totalBytes: inout Int64,
        fileCount: inout Int,
        hardlinks: inout [HardlinkKey: HardlinkAccum],
        shouldCancel: () -> Bool
    ) -> Bool {
        let fd = dirPath.withCString { cPath in
            Darwin.open(cPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        }
        if fd < 0 {
            return true // unreadable/missing directory: nothing to add, no need to retry
        }
        defer { Darwin.close(fd) }

        let reqCommon: UInt32 = attrCmnReturnedAttrs | attrCmnName | attrCmnDevID | attrCmnObjType
            | attrCmnFlags | attrCmnFileID | attrCmnError
        let reqFile: UInt32 = attrFileLinkCount | attrFileAllocSize
        let reqExt: UInt32 = wantPrivateSize ? attrCmnExtPrivateSize : 0
        let options: UInt64 = wantPrivateSize ? UInt64(fsoptAttrCmnExtended) : 0

        var attrList = attrlist(
            bitmapcount: attrBitMapCount,
            reserved: 0,
            commonattr: reqCommon,
            volattr: 0,
            dirattr: 0,
            fileattr: reqFile,
            forkattr: reqExt
        )

        let basePtr = buffer.storage.baseAddress!
        let bufSize = buffer.storage.count
        var isFirstFill = true

        while !shouldCancel() {
            var count: Int32 = 0
            while true {
                count = Darwin.getattrlistbulk(fd, &attrList, basePtr, bufSize, options)
                if count >= 0 { break }
                if errno == EINTR { continue }
                break
            }

            if count < 0 {
                let err = errno
                if isFirstFill && (err == ENOTSUP || err == ENOSYS || err == EINVAL) {
                    return false
                }
                return true
            }

            isFirstFill = false
            if count == 0 {
                break
            }

            var offset = 0
            for _ in 0..<Int(count) {
                guard offset + 24 <= bufSize else { return true }
                let recordLength = Int(basePtr.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                guard recordLength >= 24, offset + recordLength <= bufSize else { return true }

                let recordEnd = offset + recordLength
                let returnedCommon = basePtr.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)
                let returnedFile = basePtr.loadUnaligned(fromByteOffset: offset + 16, as: UInt32.self)
                let returnedExt = basePtr.loadUnaligned(fromByteOffset: offset + 20, as: UInt32.self)
                var cursor = offset + 24

                var itemErrno: Int32 = 0
                if (returnedCommon & attrCmnError) != 0 {
                    guard cursor + 4 <= recordEnd else { return true }
                    itemErrno = Int32(bitPattern: basePtr.loadUnaligned(fromByteOffset: cursor, as: UInt32.self))
                    cursor += 4
                }

                var nameStart = 0
                var nameLen = 0
                var hasName = false
                if (returnedCommon & attrCmnName) != 0 {
                    guard cursor + 8 <= recordEnd else { return true }
                    let refPos = cursor
                    let dataOffset = Int(basePtr.loadUnaligned(fromByteOffset: cursor, as: Int32.self))
                    let dataLength = Int(basePtr.loadUnaligned(fromByteOffset: cursor + 4, as: UInt32.self))
                    cursor += 8
                    let start = refPos + dataOffset
                    if dataLength >= 1 && start >= offset && start + dataLength <= recordEnd {
                        nameStart = start
                        nameLen = dataLength - 1
                        hasName = true
                    }
                }

                if itemErrno != 0 || !hasName {
                    offset = recordEnd
                    continue
                }

                // Skip "." and ".." without allocating a String.
                let nameBytePtr = basePtr.advanced(by: nameStart).assumingMemoryBound(to: UInt8.self)
                if (nameLen == 1 && nameBytePtr[0] == 0x2E)
                    || (nameLen == 2 && nameBytePtr[0] == 0x2E && nameBytePtr[1] == 0x2E)
                {
                    offset = recordEnd
                    continue
                }

                let requiredCommon: UInt32 = attrCmnDevID | attrCmnObjType | attrCmnFlags | attrCmnFileID
                guard (returnedCommon & requiredCommon) == requiredCommon, cursor + 20 <= recordEnd else {
                    offset = recordEnd
                    continue
                }

                let devRaw = basePtr.loadUnaligned(fromByteOffset: cursor, as: Int32.self)
                cursor += 4
                let objType = basePtr.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                cursor += 4
                let flags = basePtr.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                cursor += 4
                let fileID = basePtr.loadUnaligned(fromByteOffset: cursor, as: UInt64.self)
                cursor += 8

                if objType == vnodeDir {
                    if (flags & sfDatalessFlag) == 0 {
                        let dev = UInt64(bitPattern: Int64(devRaw))
                        if dev == rootDevice {
                            let name = String(decoding: UnsafeBufferPointer(start: nameBytePtr, count: nameLen), as: UTF8.self)
                            let childPath = dirPath == "/" ? "/\(name)" : "\(dirPath)/\(name)"
                            if !mountPoints.contains(childPath) {
                                stack.append(childPath)
                            }
                        }
                    }
                } else if objType == vnodeReg {
                    let dev = UInt64(bitPattern: Int64(devRaw))
                    if dev == rootDevice {
                        var linkCount: UInt32 = 1
                        var allocSize: Int64 = 0
                        if (returnedFile & attrFileLinkCount) != 0, cursor + 4 <= recordEnd {
                            linkCount = basePtr.loadUnaligned(fromByteOffset: cursor, as: UInt32.self)
                            cursor += 4
                        }
                        if (returnedFile & attrFileAllocSize) != 0, cursor + 8 <= recordEnd {
                            allocSize = max(0, basePtr.loadUnaligned(fromByteOffset: cursor, as: Int64.self))
                            cursor += 8
                        }
                        var effectiveSize = allocSize
                        if wantPrivateSize,
                           (flags & ufCompressedFlag) == 0,
                           (returnedExt & attrCmnExtPrivateSize) != 0,
                           cursor + 8 <= recordEnd
                        {
                            let privRaw = basePtr.loadUnaligned(fromByteOffset: cursor, as: UInt64.self)
                            let privClamped = privRaw > UInt64(Int64.max) ? Int64.max : Int64(privRaw)
                            effectiveSize = min(privClamped, allocSize)
                        }

                        fileCount += 1
                        if linkCount > 1 {
                            let key = HardlinkKey(device: dev, inode: fileID)
                            if var existing = hardlinks[key] {
                                existing.seenCount &+= 1
                                hardlinks[key] = existing
                            } else {
                                hardlinks[key] = HardlinkAccum(seenCount: 1, linkCount: linkCount, sizeBytes: effectiveSize)
                            }
                        } else {
                            totalBytes &+= effectiveSize
                        }
                    }
                }

                offset = recordEnd
            }
        }

        return true
    }

    /// Measures a batch of paths concurrently with bounded worker concurrency.
    /// Returns results aligned with the input `paths` array.
    public static func measurePaths(
        _ paths: [String],
        mode: FastCleanSizeMode = .apfsPrivateSize,
        maxConcurrency: Int = 8,
        perTargetTimeout: TimeInterval = 15.0
    ) async -> [FastCleanSizeMeasurement] {
        guard !paths.isEmpty else { return [] }
        let workerCount = max(1, min(maxConcurrency, paths.count))

        let mountPoints = currentMountPointPaths()
        if workerCount == 1 {
            let buf = BulkDirBuffer()
            return paths.map { path in
                measurePath(
                    path,
                    mode: mode,
                    timeout: perTargetTimeout,
                    buffer: buf,
                    mountPoints: mountPoints,
                    shouldCancel: { Task.isCancelled }
                )
            }
        }

        // Use a work-stealing index cursor with one reusable 64KB BulkDirBuffer per worker thread.
        final class IndexCursor: @unchecked Sendable {
            private let lock = NSLock()
            private var nextIndex = 0
            let total: Int
            init(total: Int) { self.total = total }
            func next() -> Int? {
                lock.lock()
                defer { lock.unlock() }
                guard nextIndex < total else { return nil }
                let idx = nextIndex
                nextIndex += 1
                return idx
            }
        }

        let resultsPtr = UnsafeMutablePointer<FastCleanSizeMeasurement>.allocate(capacity: paths.count)
        resultsPtr.initialize(repeating: FastCleanSizeMeasurement(rawBytes: nil), count: paths.count)
        defer {
            resultsPtr.deinitialize(count: paths.count)
            resultsPtr.deallocate()
        }
        nonisolated(unsafe) let unsafeResults = resultsPtr
        let cursor = IndexCursor(total: paths.count)

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<workerCount {
                group.addTask {
                    let buf = BulkDirBuffer()
                    while let idx = cursor.next() {
                        if Task.isCancelled { break }
                        unsafeResults[idx] = measurePath(
                            paths[idx],
                            mode: mode,
                            timeout: perTargetTimeout,
                            buffer: buf,
                            mountPoints: mountPoints,
                            shouldCancel: { Task.isCancelled }
                        )
                    }
                }
            }
        }

        var output: [FastCleanSizeMeasurement] = []
        output.reserveCapacity(paths.count)
        for i in 0..<paths.count {
            output.append(resultsPtr[i])
        }
        return output
    }

    private static func effectiveSingleFileBytes(
        path: String,
        entry: RawDirEntry,
        mode: FastCleanSizeMode
    ) -> Int64 {
        guard mode == .apfsPrivateSize,
              entry.allocatedBytes > 0,
              (entry.flags & ufCompressedFlag) == 0
        else {
            return entry.allocatedBytes
        }
        return queryPrivateBytes(at: path, allocatedFallback: entry.allocatedBytes)
    }

    /// Single-file fallback using `getattrlist(2)` with `FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED`
    /// (`vendor/mole-runtime/bin/clean.sh:768-780`).
    private static func queryPrivateBytes(at path: String, allocatedFallback: Int64) -> Int64 {
        var list = attrlist(
            bitmapcount: attrBitMapCount,
            reserved: 0,
            commonattr: attrCmnReturnedAttrs | attrCmnFlags,
            volattr: 0,
            dirattr: 0,
            fileattr: 0,
            forkattr: attrCmnExtPrivateSize
        )
        var reply = [UInt8](repeating: 0, count: 40)
        let rc: Int32 = path.withCString { cPath in
            reply.withUnsafeMutableBytes { buf in
                Darwin.getattrlist(
                    cPath,
                    &list,
                    buf.baseAddress,
                    buf.count,
                    fsoptNoFollow | fsoptAttrCmnExtended
                )
            }
        }
        guard rc == 0 else { return allocatedFallback }

        return reply.withUnsafeBytes { raw in
            let length = raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
            let returnedCommon = raw.loadUnaligned(fromByteOffset: 4, as: UInt32.self)
            let returnedExtended = raw.loadUnaligned(fromByteOffset: 20, as: UInt32.self)
            guard length >= 36,
                  (returnedCommon & attrCmnFlags) != 0,
                  (returnedExtended & attrCmnExtPrivateSize) != 0
            else {
                return allocatedFallback
            }
            let flags = raw.loadUnaligned(fromByteOffset: 24, as: UInt32.self)
            if (flags & ufCompressedFlag) != 0 {
                return allocatedFallback
            }
            let privateSize = raw.loadUnaligned(fromByteOffset: 28, as: UInt64.self)
            let clamped = privateSize > UInt64(Int64.max) ? Int64.max : Int64(privateSize)
            return min(clamped, allocatedFallback)
        }
    }
}
