import Foundation

// MARK: - Uninstall Tabs & Item Kinds

public enum UninstallTab: String, CaseIterable, Identifiable, Sendable, Hashable {
    case applications
    case plugins
    case widgets
    case preferencePanes

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .applications: return "应用程序"
        case .plugins: return "插件"
        case .widgets: return "小组件"
        case .preferencePanes: return "偏好设置面板"
        }
    }

    public var symbol: String {
        switch self {
        case .applications: return "app.dashed"
        case .plugins: return "puzzlepiece.extension.fill"
        case .widgets: return "square.grid.2x2.fill"
        case .preferencePanes: return "slider.horizontal.3"
        }
    }
}

public enum AppItemKind: String, Sendable, Codable, Hashable, CaseIterable {
    case application
    case plugin
    case internetPlugin
    case quickLook
    case screenSaver
    case spotlightImporter
    case widget
    case preferencePane

    public var displayName: String {
        switch self {
        case .application: return "应用程序"
        case .plugin: return "应用插件"
        case .internetPlugin: return "浏览器插件"
        case .quickLook: return "快速查看插件"
        case .screenSaver: return "屏幕保护程序"
        case .spotlightImporter: return "聚焦索引插件"
        case .widget: return "小组件"
        case .preferencePane: return "偏好设置面板"
        }
    }

    public var tab: UninstallTab {
        switch self {
        case .application:
            return .applications
        case .plugin, .internetPlugin, .quickLook, .screenSaver, .spotlightImporter:
            return .plugins
        case .widget:
            return .widgets
        case .preferencePane:
            return .preferencePanes
        }
    }

    public static func fromPathExtension(_ ext: String) -> AppItemKind? {
        switch ext.lowercased() {
        case "app": return .application
        case "prefpane": return .preferencePane
        case "wdgt", "appex": return .widget
        case "qlgenerator": return .quickLook
        case "saver": return .screenSaver
        case "mdimporter": return .spotlightImporter
        case "plugin", "component", "vst", "vst3", "audiounit", "bundle": return .plugin
        case "webplugin": return .internetPlugin
        default: return nil
        }
    }
}

// MARK: - Installed App / Bundle Item

public struct InstalledApp: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let bundleIdentifier: String
    public let executableName: String?
    public let version: String?
    public let path: String
    public let sizeBytes: Int64?
    public let source: String
    public let kind: AppItemKind
    public let isSystemOrProtected: Bool
    public let protectionReason: String?
    public let isRunning: Bool
    public let isExternalVolume: Bool
    public let uninstallName: String

    public init(
        name: String,
        bundleIdentifier: String,
        executableName: String? = nil,
        version: String? = nil,
        path: String,
        sizeBytes: Int64? = nil,
        source: String = "本地应用",
        kind: AppItemKind = .application,
        isSystemOrProtected: Bool = false,
        protectionReason: String? = nil,
        isRunning: Bool = false,
        uninstallName: String? = nil
    ) {
        let standardized = (path as NSString).standardizingPath
        self.id = standardized
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.executableName = executableName
        self.version = version
        self.path = standardized
        self.sizeBytes = sizeBytes
        self.source = source
        self.kind = kind
        self.isSystemOrProtected = isSystemOrProtected
        self.protectionReason = protectionReason
        self.isRunning = isRunning
        self.isExternalVolume = PathSafety.isExternalVolume(standardized)
        if let uninstallName, !uninstallName.isEmpty {
            self.uninstallName = uninstallName
        } else {
            self.uninstallName = URL(fileURLWithPath: standardized).deletingPathExtension().lastPathComponent
        }
    }

    public var sizeDisplay: String {
        guard let sizeBytes else { return "未测量" }
        return ByteSizeParser.formatDecimal(sizeBytes)
    }

    public var canUninstall: Bool {
        !isSystemOrProtected && !isExternalVolume
    }
}

// MARK: - Related File Discovery Models

public enum RelatedFileCategory: String, Sendable, CaseIterable, Identifiable, Codable, Hashable {
    case appBundle
    case applicationSupport
    case caches
    case preferences
    case containers
    case savedState
    case logs
    case launchAgents
    case scriptsAndPlugins
    case receipts

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appBundle: return "主程序本体"
        case .applicationSupport: return "应用支持数据"
        case .caches: return "缓存与网页存储"
        case .preferences: return "偏好设置"
        case .containers: return "沙盒与群组容器"
        case .savedState: return "窗口状态与自动保存"
        case .logs: return "日志与崩溃报告"
        case .launchAgents: return "启动项与后台助手"
        case .scriptsAndPlugins: return "脚本与扩展组件"
        case .receipts: return "安装包回执"
        }
    }

    public var symbol: String {
        switch self {
        case .appBundle: return "app.fill"
        case .applicationSupport: return "folder.fill.badge.gearshape"
        case .caches: return "internaldrive.fill"
        case .preferences: return "slider.horizontal.3"
        case .containers: return "shippingbox.fill"
        case .savedState: return "macwindow.on.rectangle"
        case .logs: return "doc.text.magnifyingglass"
        case .launchAgents: return "bolt.badge.clock.fill"
        case .scriptsAndPlugins: return "puzzlepiece.extension.fill"
        case .receipts: return "doc.badge.gearshape.fill"
        }
    }

    public var sortOrder: Int {
        switch self {
        case .appBundle: return 0
        case .applicationSupport: return 1
        case .caches: return 2
        case .preferences: return 3
        case .containers: return 4
        case .savedState: return 5
        case .logs: return 6
        case .launchAgents: return 7
        case .scriptsAndPlugins: return 8
        case .receipts: return 9
        }
    }
}

public enum RelatedFileMatchReason: Sendable, Equatable, Hashable {
    case primaryBundle
    case bundleIdentifier(String)
    case appName(String)
    case executableName(String)
    case vendorSubpath(vendor: String, target: String)
    case launchAgentReference(String)
    case packageReceipt(String)

    public var displayText: String {
        switch self {
        case .primaryBundle:
            return "程序本体"
        case .bundleIdentifier:
            return "匹配 Bundle ID"
        case .appName:
            return "匹配应用名称"
        case .executableName:
            return "匹配可执行文件"
        case .vendorSubpath(let vendor, _):
            return "匹配厂商子目录 (\(vendor))"
        case .launchAgentReference:
            return "匹配启动代理配置"
        case .packageReceipt:
            return "匹配安装包回执"
        }
    }
}

public struct RelatedFile: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let path: String
    public let name: String
    public let category: RelatedFileCategory
    public let sizeBytes: Int64
    public let isDirectory: Bool
    public let matchReason: RelatedFileMatchReason
    public let needsAdmin: Bool
    public let isProtected: Bool
    public let protectionReason: String?

    public init(
        path: String,
        name: String? = nil,
        category: RelatedFileCategory,
        sizeBytes: Int64,
        isDirectory: Bool,
        matchReason: RelatedFileMatchReason,
        needsAdmin: Bool = false,
        isProtected: Bool = false,
        protectionReason: String? = nil
    ) {
        let standardized = (path as NSString).standardizingPath
        self.id = standardized
        self.path = standardized
        self.name = name ?? URL(fileURLWithPath: standardized).lastPathComponent
        self.category = category
        self.sizeBytes = max(0, sizeBytes)
        self.isDirectory = isDirectory
        self.matchReason = matchReason
        self.needsAdmin = needsAdmin
        self.isProtected = isProtected
        self.protectionReason = protectionReason
    }

    public var isExternalVolume: Bool {
        PathSafety.isExternalVolume(path)
    }

    public var isSelectable: Bool {
        !isProtected && !isExternalVolume
    }

    public var isSelectedByDefault: Bool {
        !needsAdmin && !isProtected && !isExternalVolume
    }

    public var sizeDisplay: String {
        ByteSizeParser.formatDecimal(sizeBytes)
    }
}

public struct RelatedFileGroup: Identifiable, Sendable, Equatable {
    public var id: RelatedFileCategory { category }
    public let category: RelatedFileCategory
    public let files: [RelatedFile]

    public init(category: RelatedFileCategory, files: [RelatedFile]) {
        self.category = category
        self.files = files
    }

    public var totalBytes: Int64 {
        files.reduce(0) { $0 + $1.sizeBytes }
    }
}

public struct UninstallScanReport: Sendable, Equatable {
    public let app: InstalledApp
    public let relatedFiles: [RelatedFile]
    public let scannedAt: Date
    public let warnings: [String]

    public init(
        app: InstalledApp,
        relatedFiles: [RelatedFile],
        scannedAt: Date = Date(),
        warnings: [String] = []
    ) {
        self.app = app
        self.relatedFiles = relatedFiles
        self.scannedAt = scannedAt
        self.warnings = warnings
    }

    public var groupedFiles: [RelatedFileGroup] {
        let dict = Dictionary(grouping: relatedFiles, by: \.category)
        return dict.keys
            .sorted { $0.sortOrder < $1.sortOrder }
            .map { cat in
                let sorted = (dict[cat] ?? []).sorted {
                    if $0.sizeBytes == $1.sizeBytes {
                        return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                    }
                    return $0.sizeBytes > $1.sizeBytes
                }
                return RelatedFileGroup(category: cat, files: sorted)
            }
    }

    public var totalBytes: Int64 {
        relatedFiles.reduce(0) { $0 + $1.sizeBytes }
    }

    public var defaultSelectedIDs: Set<String> {
        guard app.canUninstall else { return [] }
        return Set(relatedFiles.filter(\.isSelectedByDefault).map(\.id))
    }

    public var adminOnlyCount: Int {
        relatedFiles.filter(\.needsAdmin).count
    }
}

// MARK: - Trash Removal Result Models

public struct TrashSkippedItem: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { path }
    public let path: String
    public let reason: String

    public init(path: String, reason: String) {
        self.path = path
        self.reason = reason
    }
}

public enum TrashItemOutcome: Sendable, Equatable, Hashable {
    case trashed
    case cancelled
    case skipped(String)
    case failed(String)

    public var statusBadge: String {
        switch self {
        case .trashed: return "成功"
        case .cancelled: return "已取消"
        case .skipped: return "已跳过"
        case .failed: return "失败"
        }
    }

    public var detailText: String? {
        switch self {
        case .trashed: return nil
        case .cancelled: return "用户取消了管理员授权"
        case .skipped(let reason): return reason
        case .failed(let reason): return reason
        }
    }
}

public struct TrashItemResult: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let needsAdmin: Bool
    public let outcome: TrashItemOutcome
    public let sizeBytes: Int64

    public init(
        path: String,
        name: String? = nil,
        needsAdmin: Bool = false,
        outcome: TrashItemOutcome,
        sizeBytes: Int64 = 0
    ) {
        self.path = path
        self.name = name ?? URL(fileURLWithPath: path).lastPathComponent
        self.needsAdmin = needsAdmin
        self.outcome = outcome
        self.sizeBytes = max(0, sizeBytes)
    }
}

public struct TrashedItemRecord: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { originalPath }
    public let originalPath: String
    public let trashPath: String?
    public let name: String
    public let sizeBytes: Int64
    public let category: RelatedFileCategory
    public let needsAdmin: Bool

    public init(
        originalPath: String,
        trashPath: String?,
        name: String? = nil,
        sizeBytes: Int64 = 0,
        category: RelatedFileCategory = .appBundle,
        needsAdmin: Bool = false
    ) {
        let normOrig = UninstallPathAllowlist.normalize(originalPath)
        self.originalPath = normOrig
        self.trashPath = trashPath.map { UninstallPathAllowlist.normalize($0) }
        self.name = name ?? URL(fileURLWithPath: normOrig).lastPathComponent
        self.sizeBytes = max(0, sizeBytes)
        self.category = category
        self.needsAdmin = needsAdmin
    }

    public var trashURL: URL? {
        guard let trashPath, !trashPath.isEmpty else { return nil }
        return URL(fileURLWithPath: trashPath)
    }

    public var sizeDisplay: String {
        ByteSizeParser.formatDecimal(sizeBytes)
    }
}

public enum TrashRestoreOutcome: Sendable, Equatable, Hashable {
    case restored
    case skipped(String)
    case failed(String)

    public var statusBadge: String {
        switch self {
        case .restored: return "已还原"
        case .skipped: return "已跳过"
        case .failed: return "还原失败"
        }
    }

    public var detailText: String? {
        switch self {
        case .restored: return nil
        case .skipped(let reason): return reason
        case .failed(let reason): return reason
        }
    }
}

public struct TrashRestoreItemResult: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { originalPath }
    public let originalPath: String
    public let trashPath: String?
    public let name: String
    public let outcome: TrashRestoreOutcome

    public init(originalPath: String, trashPath: String?, name: String? = nil, outcome: TrashRestoreOutcome) {
        self.originalPath = originalPath
        self.trashPath = trashPath
        self.name = name ?? URL(fileURLWithPath: originalPath).lastPathComponent
        self.outcome = outcome
    }
}

public struct TrashRestoreResult: Sendable, Equatable {
    public let restoredPaths: [String]
    public let itemResults: [TrashRestoreItemResult]
    public let restoredAt: Date

    public init(
        restoredPaths: [String],
        itemResults: [TrashRestoreItemResult] = [],
        restoredAt: Date = Date()
    ) {
        self.restoredPaths = restoredPaths
        self.itemResults = itemResults
        self.restoredAt = restoredAt
    }

    public var failures: [TrashRestoreItemResult] {
        itemResults.filter {
            if case .restored = $0.outcome { return false }
            return true
        }
    }

    public var isFullSuccess: Bool {
        !restoredPaths.isEmpty && failures.isEmpty
    }
}

public struct TrashRemovalResult: Sendable, Equatable {
    public let trashedPaths: [String]
    public let trashedRecords: [TrashedItemRecord]
    public let skipped: [TrashSkippedItem]
    public let itemResults: [TrashItemResult]
    public let freedBytes: Int64
    public let wasAdminCancelled: Bool
    public let trashedAt: Date

    public init(
        trashedPaths: [String],
        trashedRecords: [TrashedItemRecord] = [],
        skipped: [TrashSkippedItem] = [],
        itemResults: [TrashItemResult] = [],
        freedBytes: Int64,
        wasAdminCancelled: Bool = false,
        trashedAt: Date = Date()
    ) {
        self.trashedPaths = trashedPaths
        self.trashedRecords = trashedRecords
        self.skipped = skipped
        self.itemResults = itemResults
        self.freedBytes = max(0, freedBytes)
        self.wasAdminCancelled = wasAdminCancelled
        self.trashedAt = trashedAt
    }

    public var trashURLs: [URL] {
        trashedRecords.compactMap(\.trashURL)
    }

    public var canRevealInTrash: Bool {
        !trashURLs.isEmpty
    }

    public var canUndo: Bool {
        !trashURLs.isEmpty
    }

    public var hasPartialFailure: Bool {
        !skipped.isEmpty || wasAdminCancelled || failedCount > 0
    }

    public var cancelledCount: Int {
        itemResults.filter { $0.outcome == .cancelled }.count
    }

    public var failedCount: Int {
        itemResults.filter {
            if case .failed = $0.outcome { return true }
            return false
        }.count
    }
}

// MARK: - Post-Action / Missing-Bundle State Models

public struct UninstallPostTrashState: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let app: InstalledApp
    public let result: TrashRemovalResult
    public let bundleWasRemoved: Bool
    public let restoreResult: TrashRestoreResult?

    public init(
        id: UUID = UUID(),
        app: InstalledApp,
        result: TrashRemovalResult,
        bundleWasRemoved: Bool,
        restoreResult: TrashRestoreResult? = nil
    ) {
        self.id = id
        self.app = app
        self.result = result
        self.bundleWasRemoved = bundleWasRemoved
        self.restoreResult = restoreResult
    }
}

public struct MissingAppNotice: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let app: InstalledApp
    public let detectedAt: Date

    public init(id: UUID = UUID(), app: InstalledApp, detectedAt: Date = Date()) {
        self.id = id
        self.app = app
        self.detectedAt = detectedAt
    }
}

public enum UninstallRescanDecision: Sendable, Equatable {
    case activeReport(UninstallScanReport)
    case alreadyRemovedWithTrashResult(UninstallPostTrashState)
    case missingBundle(MissingAppNotice)
}

// MARK: - SmartDelete Candidate Model

public struct SmartDeleteCandidate: Identifiable, Sendable, Equatable {
    public var id: String { trashedAppPath }
    public let trashedAppPath: String
    public let report: UninstallScanReport

    public init(trashedAppPath: String, report: UninstallScanReport) {
        self.trashedAppPath = (trashedAppPath as NSString).standardizingPath
        self.report = report
    }

    public var leftoverCount: Int {
        report.relatedFiles.count
    }

    public var leftoverBytes: Int64 {
        report.totalBytes
    }
}
