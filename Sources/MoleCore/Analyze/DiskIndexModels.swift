import CryptoKit
import Darwin
import Foundation

// MARK: - Persistent Disk Index Models & Policies (Stage p17)

/// Controls how small files are compacted into per-directory category aggregates
/// so on-disk SQLite indexes remain compact even on 90%+ full volumes while
/// preserving exact totals, all three measure modes, and p16 category breakdowns.
public struct DiskIndexCompactionPolicy: Sendable, Equatable {
    /// Files with `allocatedBytes >= minFileBytes` or `apparentBytes >= minFileBytes`
    /// are always stored as individual rows.
    public let minFileBytes: Int64
    /// Maximum number of smaller files (below `minFileBytes`) kept individually per directory
    /// ranked by `allocatedBytes` descending.
    public let topFilesPerDirectory: Int
    /// Additional smaller sparse files kept individually per directory ranked by `apparentBytes` descending.
    public let topApparentFilesPerDirectory: Int

    public init(
        minFileBytes: Int64 = 512 * 1024,
        topFilesPerDirectory: Int = 10,
        topApparentFilesPerDirectory: Int = 4
    ) {
        self.minFileBytes = max(0, minFileBytes)
        self.topFilesPerDirectory = max(0, topFilesPerDirectory)
        self.topApparentFilesPerDirectory = max(0, topApparentFilesPerDirectory)
    }

    /// Balanced default for near-full macOS disks: stores every directory,
    /// every file >= 512 KiB, and top 10 smaller files per directory; aggregates the rest.
    public static let standard = DiskIndexCompactionPolicy()

    /// Extra-compact policy suitable for whole-volume (`/`) indexes.
    public static let wholeVolume = DiskIndexCompactionPolicy(
        minFileBytes: 1024 * 1024,
        topFilesPerDirectory: 6,
        topApparentFilesPerDirectory: 2
    )

    /// Stores every file individually (useful for small tests or baseline comparisons).
    public static let keepAll = DiskIndexCompactionPolicy(
        minFileBytes: 0,
        topFilesPerDirectory: Int.max,
        topApparentFilesPerDirectory: 0
    )
}

/// Stable bit-packed flags stored in `nodes.flags` (1 byte in SQLite varint encoding).
public enum DiskIndexNodeFlags {
    public static let isDirBit: Int64 = 1 << 0
    public static let scanStatusMask: Int64 = 0b11 << 1
    public static let categoryMask: Int64 = 0b1111 << 3
    public static let isHardLinkBit: Int64 = 1 << 7

    public static func encode(
        isDir: Bool,
        scanStatus: ScanStatus,
        category: DiskItemCategory,
        isHardLink: Bool = false
    ) -> Int64 {
        var bits: Int64 = isDir ? isDirBit : 0
        bits |= (scanStatusCode(scanStatus) << 1)
        bits |= (categoryCode(category) << 3)
        if isHardLink {
            bits |= isHardLinkBit
        }
        return bits
    }

    public static func isDir(_ flags: Int64) -> Bool {
        (flags & isDirBit) != 0
    }

    public static func isHardLink(_ flags: Int64) -> Bool {
        (flags & isHardLinkBit) != 0
    }

    public static func scanStatus(_ flags: Int64) -> ScanStatus {
        let code = (flags & scanStatusMask) >> 1
        switch code {
        case 1: return .partial
        case 2: return .unavailable
        default: return .complete
        }
    }

    public static func category(_ flags: Int64) -> DiskItemCategory {
        let code = Int((flags & categoryMask) >> 3)
        return category(fromCode: code)
    }

    public static func scanStatusCode(_ status: ScanStatus) -> Int64 {
        switch status {
        case .complete: return 0
        case .partial: return 1
        case .unavailable: return 2
        }
    }

    public static func categoryCode(_ category: DiskItemCategory) -> Int64 {
        switch category {
        case .codeRepo: return 0
        case .gitObjects: return 1
        case .cache: return 2
        case .buildArtifacts: return 3
        case .dependencies: return 4
        case .toolchains: return 5
        case .media: return 6
        case .archives: return 7
        case .documents: return 8
        case .applications: return 9
        case .system: return 10
        case .other: return 11
        }
    }

    public static func category(fromCode code: Int) -> DiskItemCategory {
        switch code {
        case 0: return .codeRepo
        case 1: return .gitObjects
        case 2: return .cache
        case 3: return .buildArtifacts
        case 4: return .dependencies
        case 5: return .toolchains
        case 6: return .media
        case 7: return .archives
        case 8: return .documents
        case 9: return .applications
        case 10: return .system
        default: return .other
        }
    }
}

/// Strategy used during a scan or incremental update.
public enum DiskIndexIncrementalStrategy: String, Sendable, Codable, Equatable {
    case fullScan = "full"
    case fsEvents = "fsevents"
    case mtimeWalk = "mtime_walk"

    public var displayName: String {
        switch self {
        case .fullScan: return "完整扫描"
        case .fsEvents: return "FSEvents 增量更新"
        case .mtimeWalk: return "目录时间戳增量更新"
        }
    }
}

/// Metadata stored inside each per-root SQLite index DB.
public struct DiskIndexMetadata: Sendable, Equatable, Codable {
    public let rootPath: String
    public let volumeUUID: String
    public let rootDevice: UInt64
    public let fsEventsUUID: String?
    public let fsEventsLastEventID: UInt64
    public let lastScanAt: Date
    public let lastAccessedAt: Date
    public let scanDuration: TimeInterval
    public let totalFiles: Int64
    public let totalDirectories: Int64
    public let totalAllocatedBytes: Int64
    public let totalApparentBytes: Int64
    public let totalUnreadableCount: Int
    public let skippedCloudCount: Int
    public let hardLinkDuplicatesSkipped: Int
    public let usedBulkAPI: Bool
    public let isWholeVolume: Bool
    public let storedNodeCount: Int64
    public let aggregatedFileCount: Int64

    public var totalLogicalItems: Int64 {
        totalFiles + totalDirectories
    }

    public init(
        rootPath: String,
        volumeUUID: String,
        rootDevice: UInt64,
        fsEventsUUID: String?,
        fsEventsLastEventID: UInt64,
        lastScanAt: Date,
        lastAccessedAt: Date,
        scanDuration: TimeInterval,
        totalFiles: Int64,
        totalDirectories: Int64,
        totalAllocatedBytes: Int64,
        totalApparentBytes: Int64,
        totalUnreadableCount: Int,
        skippedCloudCount: Int,
        hardLinkDuplicatesSkipped: Int,
        usedBulkAPI: Bool,
        isWholeVolume: Bool,
        storedNodeCount: Int64,
        aggregatedFileCount: Int64
    ) {
        self.rootPath = rootPath
        self.volumeUUID = volumeUUID
        self.rootDevice = rootDevice
        self.fsEventsUUID = fsEventsUUID
        self.fsEventsLastEventID = fsEventsLastEventID
        self.lastScanAt = lastScanAt
        self.lastAccessedAt = lastAccessedAt
        self.scanDuration = scanDuration
        self.totalFiles = totalFiles
        self.totalDirectories = totalDirectories
        self.totalAllocatedBytes = totalAllocatedBytes
        self.totalApparentBytes = totalApparentBytes
        self.totalUnreadableCount = totalUnreadableCount
        self.skippedCloudCount = skippedCloudCount
        self.hardLinkDuplicatesSkipped = hardLinkDuplicatesSkipped
        self.usedBulkAPI = usedBulkAPI
        self.isWholeVolume = isWholeVolume
        self.storedNodeCount = storedNodeCount
        self.aggregatedFileCount = aggregatedFileCount
    }
}

/// Summary returned after an indexed scan or incremental update finishes.
public struct DiskIndexScanSummary: Sendable, Equatable {
    public let databaseURL: URL
    public let metadata: DiskIndexMetadata
    public let strategy: DiskIndexIncrementalStrategy
    public let reusedDirectoryCount: Int64
    public let rescannedDirectoryCount: Int64
    public let databaseSizeBytes: Int64

    public var bytesPerStoredNode: Double {
        guard metadata.storedNodeCount > 0 else { return 0 }
        return Double(databaseSizeBytes) / Double(metadata.storedNodeCount)
    }

    public var bytesPerLogicalItem: Double {
        let total = metadata.totalLogicalItems
        guard total > 0 else { return 0 }
        return Double(databaseSizeBytes) / Double(total)
    }

    public init(
        databaseURL: URL,
        metadata: DiskIndexMetadata,
        strategy: DiskIndexIncrementalStrategy,
        reusedDirectoryCount: Int64,
        rescannedDirectoryCount: Int64,
        databaseSizeBytes: Int64
    ) {
        self.databaseURL = databaseURL
        self.metadata = metadata
        self.strategy = strategy
        self.reusedDirectoryCount = reusedDirectoryCount
        self.rescannedDirectoryCount = rescannedDirectoryCount
        self.databaseSizeBytes = databaseSizeBytes
    }
}

/// Per-index summary entry displayed in Settings → 索引管理.
public struct DiskIndexEntryInfo: Sendable, Equatable, Identifiable {
    public var id: String { databaseURL.path }
    public let databaseURL: URL
    public let filename: String
    public let rootPath: String
    public let volumeUUID: String
    public let sizeBytes: Int64
    public let lastScanAt: Date
    public let lastAccessedAt: Date
    public let totalFiles: Int64
    public let totalDirectories: Int64
    public let storedNodeCount: Int64
    public let aggregatedFileCount: Int64
    public let isWholeVolume: Bool
    public let hasFSEventsCursor: Bool

    public var bytesPerStoredNode: Double {
        guard storedNodeCount > 0 else { return 0 }
        return Double(sizeBytes) / Double(storedNodeCount)
    }

    public var sizeDisplay: String {
        ByteSizeParser.formatDecimal(sizeBytes)
    }

    public func displayRootPath(homeDirectory: String = NSHomeDirectory()) -> String {
        if rootPath == "/" {
            return "Macintosh HD (/)"
        }
        if rootPath == homeDirectory {
            return "~"
        }
        if rootPath.hasPrefix(homeDirectory + "/") {
            return "~" + rootPath.dropFirst(homeDirectory.count)
        }
        return rootPath
    }

    public init(
        databaseURL: URL,
        filename: String,
        rootPath: String,
        volumeUUID: String,
        sizeBytes: Int64,
        lastScanAt: Date,
        lastAccessedAt: Date,
        totalFiles: Int64,
        totalDirectories: Int64,
        storedNodeCount: Int64,
        aggregatedFileCount: Int64,
        isWholeVolume: Bool,
        hasFSEventsCursor: Bool
    ) {
        self.databaseURL = databaseURL
        self.filename = filename
        self.rootPath = rootPath
        self.volumeUUID = volumeUUID
        self.sizeBytes = sizeBytes
        self.lastScanAt = lastScanAt
        self.lastAccessedAt = lastAccessedAt
        self.totalFiles = totalFiles
        self.totalDirectories = totalDirectories
        self.storedNodeCount = storedNodeCount
        self.aggregatedFileCount = aggregatedFileCount
        self.isWholeVolume = isWholeVolume
        self.hasFSEventsCursor = hasFSEventsCursor
    }
}

/// Auto-prune policy for persistent SQLite indexes.
public struct DiskIndexPrunePolicy: Sendable, Equatable {
    /// Remove indexes not accessed for more than this many days (default: 30 days).
    public let maxAgeDays: Int
    /// Maximum total bytes across all index files before pruning oldest-accessed first (default: 2 GB).
    public let maxTotalBytes: Int64

    public init(
        maxAgeDays: Int = 30,
        maxTotalBytes: Int64 = 2 * 1024 * 1024 * 1024
    ) {
        self.maxAgeDays = max(1, maxAgeDays)
        self.maxTotalBytes = max(1024 * 1024, maxTotalBytes)
    }

    public static let `default` = DiskIndexPrunePolicy()
}

public struct DiskIndexPruneResult: Sendable, Equatable {
    public let removedCount: Int
    public let reclaimedBytes: Int64
    public let remainingCount: Int
    public let remainingBytes: Int64

    public init(removedCount: Int, reclaimedBytes: Int64, remainingCount: Int, remainingBytes: Int64) {
        self.removedCount = removedCount
        self.reclaimedBytes = reclaimedBytes
        self.remainingCount = remainingCount
        self.remainingBytes = remainingBytes
    }
}

public enum DiskIndexError: Error, LocalizedError, Sendable, Equatable {
    case openFailed(String)
    case sqlError(code: Int32, message: String)
    case corruptOrIncompatibleSchema(String)
    case unsafeIndexDeletionPath(String)
    case rootNotFoundInIndex(String)
    case scanCancelled

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg):
            return "无法打开磁盘索引数据库：\(msg)"
        case .sqlError(let code, let msg):
            return "磁盘索引 SQLite 错误 (\(code))：\(msg)"
        case .corruptOrIncompatibleSchema(let msg):
            return "磁盘索引版本不兼容或已损坏：\(msg)"
        case .unsafeIndexDeletionPath(let path):
            return "安全拦截：拒绝删除非 MoleGUI 索引目录内的路径 \(path)"
        case .rootNotFoundInIndex(let path):
            return "索引中未找到路径：\(path)"
        case .scanCancelled:
            return "扫描已取消"
        }
    }
}

// MARK: - Whole Startup Volume Policy (macOS APFS Firmlink & Mountpoint Rules)

/// Pure, testable rules preventing firmlink double-counting and cross-device traversal
/// when scanning `/` (Macintosh HD) or `/System/Volumes/Data`.
public enum WholeVolumeScanPolicy: Sendable {
    public static func isWholeVolumeRoot(_ rawPath: String) -> Bool {
        let norm = NativeDiskScanTree.normalizePath(rawPath)
        return norm == "/" || norm == "/System/Volumes/Data"
    }

    /// Directories skipped when scanning `/` so APFS firmlinks (`/Users`, `/Applications`,
    /// `/Library`, `/private`, `/opt`, `/usr/local`, `/System/Library/Caches`, ...) are
    /// traversed exactly once through their canonical `/` path and never double-counted via
    /// `/System/Volumes/Data`, and virtual/external roots (`/Volumes`, `/dev`, `/.vol`, ...)
    /// are never entered.
    private static let rootSkippedPaths: Set<String> = [
        "/Volumes",
        "/dev",
        "/.vol",
        "/.nofollow",
        "/.resolve",
        "/home",
        "/System/Volumes/Data",
        "/System/Volumes/BaseSystem",
        "/System/Volumes/Recovery",
        "/System/Volumes/FieldService",
        "/System/Volumes/FieldServiceDiagnostic",
        "/System/Volumes/FieldServiceRepair",
        "/System/Volumes/Preboot",
        "/System/Volumes/Update",
        "/System/Volumes/VM",
        "/System/Volumes/Hardware",
        "/System/Volumes/iSCPreboot",
        "/System/Volumes/xarts",
    ]

    private static let dataVolumeSkippedPaths: Set<String> = [
        "/System/Volumes/Data/Volumes",
        "/System/Volumes/Data/dev",
        "/System/Volumes/Data/home",
    ]

    /// Returns `true` if `candidatePath` must be skipped during traversal of `scanRoot`.
    /// Note: `/private/var/vm` (swap/sleepimage) is deliberately NOT skipped — it is
    /// counted read-only on the startup volume and strictly protected from deletion.
    public static func shouldSkipDirectory(path rawCandidate: String, scanRoot rawRoot: String) -> Bool {
        let candidate = NativeDiskScanTree.normalizePath(rawCandidate)
        let root = NativeDiskScanTree.normalizePath(rawRoot)

        // Never enter `/Volumes` unless the user explicitly requested scanning a path under `/Volumes/*`.
        if !PathSafety.isExternalVolume(root) && PathSafety.isExternalVolume(candidate) {
            return true
        }

        if root == "/" {
            if rootSkippedPaths.contains(candidate) {
                return true
            }
            // Also guard against any nested path inside /System/Volumes/Data
            if candidate.hasPrefix("/System/Volumes/Data/") {
                return true
            }
        } else if root == "/System/Volumes/Data" {
            if dataVolumeSkippedPaths.contains(candidate) {
                return true
            }
        }

        // Never enter `/dev` or `/.vol` from any non-dev ancestor.
        if candidate == "/dev" || candidate == "/.vol" || candidate == "/.nofollow" || candidate == "/.resolve" {
            return true
        }

        return false
    }

    /// Normalizes FSEvents paths when watching `/` so `/System/Volumes/Data/Users/...`
    /// maps cleanly to `/Users/...` and macOS symlinked aliases (`/var/...`, `/tmp/...`, `/etc/...`)
    /// map back to their real directory paths (`/private/var/...`, `/private/tmp/...`, `/private/etc/...`)
    /// matching the canonical `/` index tree.
    public static func normalizeFSEventPath(_ rawPath: String, forScanRoot rawRoot: String) -> String {
        var cleaned = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.count > 1 && cleaned.hasSuffix("/") {
            cleaned.removeLast()
        }
        if cleaned.isEmpty { cleaned = "/" }

        let root = NativeDiskScanTree.normalizePath(rawRoot)
        if root == "/" {
            if cleaned.hasPrefix("/System/Volumes/Data/") {
                let stripped = String(cleaned.dropFirst("/System/Volumes/Data".count))
                cleaned = stripped.isEmpty ? "/" : stripped
            } else if cleaned == "/System/Volumes/Data" {
                cleaned = "/"
            }
            if cleaned == "/var" || cleaned.hasPrefix("/var/") {
                cleaned = "/private" + cleaned
            } else if cleaned == "/tmp" || cleaned.hasPrefix("/tmp/") {
                cleaned = "/private" + cleaned
            } else if cleaned == "/etc" || cleaned.hasPrefix("/etc/") {
                cleaned = "/private" + cleaned
            }
            return cleaned
        }
        return NativeDiskScanTree.normalizePath(cleaned)
    }

    /// Returns `true` if `candidatePath` or any of its ancestors should be skipped for `scanRoot`.
    public static func shouldSkipPathOrAncestor(_ rawCandidate: String, scanRoot rawRoot: String) -> Bool {
        var cursor = rawCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
        while cursor.count > 1 && cursor.hasSuffix("/") { cursor.removeLast() }
        if cursor.isEmpty { return false }
        let root = NativeDiskScanTree.normalizePath(rawRoot)
        while true {
            if shouldSkipDirectory(path: cursor, scanRoot: root) {
                return true
            }
            if cursor == "/" || cursor == root { break }
            guard let slash = cursor.lastIndex(of: "/") else { break }
            cursor = slash == cursor.startIndex ? "/" : String(cursor[..<slash])
        }
        return false
    }
}

// MARK: - Deterministic Per-Root Database Identity

public enum DiskIndexVolumeIdentity: Sendable {
    /// Resolves a stable volume identifier (volume UUID string if available, otherwise `statfs` fsid hex).
    public static func volumeIdentifier(for rawPath: String) -> String {
        let norm = NativeDiskScanTree.normalizePath(rawPath)
        let url = URL(fileURLWithPath: norm)
        if let values = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]),
           let uuid = values.volumeUUIDString,
           !uuid.isEmpty {
            return uuid.uppercased()
        }
        var sfs = Darwin.statfs()
        let rc = norm.withCString { statfs($0, &sfs) }
        if rc == 0 {
            return String(format: "FSID-%08X-%08X", UInt32(bitPattern: sfs.f_fsid.val.0), UInt32(bitPattern: sfs.f_fsid.val.1))
        }
        return "UNKNOWN-VOL"
    }

    /// Deterministic filename (`<32-char SHA256 hex>.sqlite`) keyed by canonical root + volume UUID/fsid.
    public static func databaseFilename(forRoot rawRoot: String, volumeUUID: String) -> String {
        let canonical = NativeDiskScanTree.normalizePath(rawRoot)
        let key = "\(volumeUUID)|\(canonical)"
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.prefix(16).map { String(format: "%02x", $0) }.joined()
        return "\(hex).sqlite"
    }
}
