import Foundation

// MARK: - Disk Measure Mode (Stage p14)

/// Measurement metric used by the native disk scanner and treemap/list views.
public enum DiskMeasureMode: String, Sendable, Codable, Hashable, CaseIterable, Identifiable {
    /// Physical disk blocks allocated (`st_blocks * 512` / `ATTR_FILE_ALLOCSIZE`).
    case allocated = "实际占用"
    /// Apparent/logical file byte length (`st_size` / `ATTR_FILE_DATALENGTH`).
    case apparent = "文件大小"
    /// Regular file count.
    case fileCount = "文件个数"

    public var id: String { rawValue }

    public var shortDescription: String {
        switch self {
        case .allocated: return "按磁盘实际分配块统计（含稀疏文件与资源分支差异）"
        case .apparent: return "按文件逻辑字节大小统计（st_size）"
        case .fileCount: return "按目录内包含的普通文件个数统计"
        }
    }

    public func format(_ value: Int64, includePlus: Bool = false) -> String {
        let clamped = max(0, value)
        let suffix = includePlus ? "+" : ""
        switch self {
        case .allocated, .apparent:
            return ByteSizeParser.formatDecimal(clamped, includePlus: includePlus)
        case .fileCount:
            return "\(Self.formatCount(clamped))\(suffix) 个文件"
        }
    }

    public func formatCompact(_ value: Int64, includePlus: Bool = false) -> String {
        let clamped = max(0, value)
        let suffix = includePlus ? "+" : ""
        switch self {
        case .allocated, .apparent:
            return ByteSizeParser.formatDecimal(clamped, includePlus: includePlus)
        case .fileCount:
            return "\(Self.formatCount(clamped))\(suffix) 项"
        }
    }

    public static func formatCount(_ count: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: NSNumber(value: max(0, count))) ?? "\(max(0, count))"
    }
}

// MARK: - Unreadable Path Record & Native Scan Progress

public struct UnreadableScanPath: Sendable, Codable, Equatable, Identifiable {
    public var id: String { "\(path)|\(errnoCode)" }
    public let path: String
    public let reason: String
    public let errnoCode: Int32
    public let isCloudPlaceholder: Bool

    public init(
        path: String,
        reason: String,
        errnoCode: Int32 = 0,
        isCloudPlaceholder: Bool = false
    ) {
        self.path = path
        self.reason = reason
        self.errnoCode = errnoCode
        self.isCloudPlaceholder = isCloudPlaceholder
    }

    public func displayPath(homeDirectory: String = NSHomeDirectory()) -> String {
        if path == homeDirectory {
            return "~"
        }
        if path.hasPrefix(homeDirectory + "/") {
            return "~" + path.dropFirst(homeDirectory.count)
        }
        return path
    }
}

public struct NativeDiskScanProgress: Sendable, Equatable {
    public let rootPath: String
    public let scannedFiles: Int64
    public let scannedDirectories: Int64
    public let scannedAllocatedBytes: Int64
    public let scannedApparentBytes: Int64
    public let unreadableCount: Int
    public let skippedCloudCount: Int
    public let currentDirectory: String
    public let elapsed: TimeInterval
    public let isHeartbeat: Bool
    /// Number of unchanged directories reused from the persistent index during an incremental update.
    public let reusedDirectories: Int64
    /// Whether this scan is an incremental index update rather than a full scan.
    public let isIncremental: Bool
    /// Optional status phase label (e.g. "正在回放 FSEvents 变更…" / "正在汇总索引…").
    public let phaseLabel: String?

    public init(
        rootPath: String,
        scannedFiles: Int64,
        scannedDirectories: Int64,
        scannedAllocatedBytes: Int64,
        scannedApparentBytes: Int64,
        unreadableCount: Int,
        skippedCloudCount: Int,
        currentDirectory: String,
        elapsed: TimeInterval,
        isHeartbeat: Bool = false,
        reusedDirectories: Int64 = 0,
        isIncremental: Bool = false,
        phaseLabel: String? = nil
    ) {
        self.rootPath = rootPath
        self.scannedFiles = scannedFiles
        self.scannedDirectories = scannedDirectories
        self.scannedAllocatedBytes = scannedAllocatedBytes
        self.scannedApparentBytes = scannedApparentBytes
        self.unreadableCount = unreadableCount
        self.skippedCloudCount = skippedCloudCount
        self.currentDirectory = currentDirectory
        self.elapsed = max(0, elapsed)
        self.isHeartbeat = isHeartbeat
        self.reusedDirectories = max(0, reusedDirectories)
        self.isIncremental = isIncremental
        self.phaseLabel = phaseLabel
    }

    public var formattedElapsed: String {
        let totalSeconds = max(0, Int(elapsed.rounded(.down)))
        let mins = totalSeconds / 60
        let secs = totalSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    public func displayCurrentDirectory(homeDirectory: String = NSHomeDirectory()) -> String {
        guard !currentDirectory.isEmpty else { return rootPath }
        if currentDirectory == homeDirectory { return "~" }
        if currentDirectory.hasPrefix(homeDirectory + "/") {
            return "~" + currentDirectory.dropFirst(homeDirectory.count)
        }
        return currentDirectory
    }
}

public struct NativeDiskScanOptions: Sendable, Equatable {
    public let workerCount: Int
    public let useBulkAPI: Bool
    public let maxReportedUnreadablePaths: Int
    public let progressIntervalMilliseconds: Int
    public let heartbeatIntervalMilliseconds: Int
    public let perDirectoryDelayMilliseconds: Int

    public init(
        workerCount: Int = 4,
        useBulkAPI: Bool = true,
        maxReportedUnreadablePaths: Int = 200,
        progressIntervalMilliseconds: Int = 80,
        heartbeatIntervalMilliseconds: Int = 200,
        perDirectoryDelayMilliseconds: Int = 0
    ) {
        self.workerCount = min(max(workerCount, 1), 8)
        self.useBulkAPI = useBulkAPI
        self.maxReportedUnreadablePaths = max(1, maxReportedUnreadablePaths)
        self.progressIntervalMilliseconds = max(20, progressIntervalMilliseconds)
        self.heartbeatIntervalMilliseconds = max(50, heartbeatIntervalMilliseconds)
        self.perDirectoryDelayMilliseconds = max(0, perDirectoryDelayMilliseconds)
    }
}
