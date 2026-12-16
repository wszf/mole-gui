import Darwin
import Foundation

// MARK: - Section Descriptor & Candidate Representation

public enum FastCleanSectionKind: String, CaseIterable, Sendable, Equatable, Hashable {
    case userEssentials = "User essentials"
    case appCaches = "App caches"
    case browsers = "Browsers"
    case cloudAndOffice = "Cloud & Office"
    case developerTools = "Developer tools"
    case appsAndUtilities = "Apps & utilities"
    case virtualization = "Virtualization"
    case applicationSupport = "Application Support"
    case appLeftovers = "App leftovers"
    case appleSiliconUpdates = "Apple Silicon updates"
    case deviceBackupsAndFirmware = "Device backups & firmware"
    case timeMachine = "Time Machine"

    public var title: String { rawValue }

    /// Canonical order matching `vendor/mole-runtime/bin/clean.sh:1944-2025`.
    public static let canonicalOrder: [FastCleanSectionKind] = allCases
}

public struct FastCleanCandidate: Sendable, Equatable, Hashable {
    public let path: String
    public let section: FastCleanSectionKind
    /// Explicit rule-origin target kind set at the point the scanner matches a Mole rule.
    /// Defaults to `.unclassified` (`.fuzzy`, fail-closed) if omitted.
    public let targetKind: FastCleanTargetKind
    /// When `true`, skip sizing and record size as unknown (matches Mole's bulk >100 App Support rule).
    public let skipSizing: Bool
    /// When `true`, the item is a top-level `~/.Trash` entry and uses Mole's `#1517` exemption
    /// (skips `should_protect_path`, still enforces whitelist / compiled-model-cache / SQLite).
    public let isTrashTopLevel: Bool

    public var trustLevel: FastCleanTrustLevel {
        targetKind.trustLevel
    }

    public init(
        path: String,
        section: FastCleanSectionKind,
        targetKind: FastCleanTargetKind = .unclassified,
        skipSizing: Bool = false,
        isTrashTopLevel: Bool = false
    ) {
        self.path = path
        self.section = section
        self.targetKind = targetKind
        self.skipSizing = skipSizing
        self.isTrashTopLevel = isTrashTopLevel
    }
}

// MARK: - Enumeration Context (Injectable for Pure Unit Tests)

public struct FastCleanEnumerationContext: Sendable {
    public let homeDirectory: String
    public let darwinUserCacheDirectory: String?
    public let currentUID: uid_t
    public let environment: [String: String]
    public let now: Date
    public let protection: MolePathProtectionEngine
    public let processSnapshot: CleanProcessSnapshot
    public let enableProjectCacheScan: Bool
    public let projectCacheScanTimeout: TimeInterval
    public let isAppleSilicon: Bool
    private let reverseDNSOwnerCache = ReverseDNSOwnerCache()

    private final class ReverseDNSOwnerCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cache: [String: Bool] = [:]

        func getOrCompute(_ owner: String, compute: () -> Bool) -> Bool {
            lock.lock()
            if let existing = cache[owner] {
                lock.unlock()
                return existing
            }
            lock.unlock()
            let result = compute()
            lock.lock()
            cache[owner] = result
            lock.unlock()
            return result
        }
    }

    public func isReverseDNSCacheOwnerRunningCached(_ owner: String) -> Bool {
        reverseDNSOwnerCache.getOrCompute(owner) {
            processSnapshot.isReverseDNSCacheOwnerRunning(owner)
        }
    }

    public init(
        homeDirectory: String,
        darwinUserCacheDirectory: String?,
        currentUID: uid_t = geteuid(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        now: Date = Date(),
        protection: MolePathProtectionEngine,
        processSnapshot: CleanProcessSnapshot,
        enableProjectCacheScan: Bool = true,
        projectCacheScanTimeout: TimeInterval = 12.0,
        isAppleSilicon: Bool = {
            #if arch(arm64)
            return true
            #else
            return false
            #endif
        }()
    ) {
        self.homeDirectory = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory
        self.darwinUserCacheDirectory = darwinUserCacheDirectory.flatMap { CleanPathValidator.standardizeAbsolute($0) }
        self.currentUID = currentUID
        self.environment = environment
        self.now = now
        self.protection = protection
        self.processSnapshot = processSnapshot
        self.enableProjectCacheScan = enableProjectCacheScan
        self.projectCacheScanTimeout = projectCacheScanTimeout
        self.isAppleSilicon = isAppleSilicon
    }

    public var searchPathDirectories: [String] {
        let pathVal = environment["PATH"]
            ?? "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        return pathVal.split(separator: ":").map(String.init).filter { !$0.isEmpty }
    }

    public func isExecutableInPath(_ tool: String) -> Bool {
        for dir in searchPathDirectories {
            let candidate = (dir as NSString).appendingPathComponent(tool)
            if Darwin.access(candidate, X_OK) == 0 {
                return true
            }
        }
        return false
    }

    public func homePath(_ relative: String) -> String {
        if relative.isEmpty { return homeDirectory }
        return homeDirectory + "/" + relative
    }
}

// MARK: - Target Enumerator (Ported from Mole 1.75.0 `vendor/mole-runtime/lib/clean/*.sh`)

public enum FastCleanTargets {
    /// Enumerates eligible, pre-filtered candidates for a single Mole section.
    /// Every returned candidate has ALREADY passed:
    /// - existence + ownership check
    /// - `should_protect_path`, `is_path_whitelisted`, `holds_compiled_model_cache`
    /// - running-app / SingletonLock / reverse-DNS live-owner / SQLite-in-use checks (BEFORE sizing!)
    public static func enumerateCandidates(
        for section: FastCleanSectionKind,
        context: FastCleanEnumerationContext
    ) -> [FastCleanCandidate] {
        guard !Task.isCancelled else { return [] }
        switch section {
        case .userEssentials:
            return enumerateUserEssentials(ctx: context)
        case .appCaches:
            return enumerateAppCaches(ctx: context)
        case .browsers:
            return enumerateBrowsers(ctx: context)
        case .cloudAndOffice:
            return enumerateCloudAndOffice(ctx: context)
        case .developerTools:
            return enumerateDeveloperTools(ctx: context)
        case .appsAndUtilities:
            return enumerateAppsAndUtilities(ctx: context)
        case .virtualization:
            return enumerateVirtualization(ctx: context)
        case .applicationSupport:
            return enumerateApplicationSupport(ctx: context)
        case .appLeftovers:
            return [] // Conservative: Mole's orphan app scan only deletes 30d+ unowned remnants; documented.
        case .appleSiliconUpdates:
            return enumerateAppleSiliconUpdates(ctx: context)
        case .deviceBackupsAndFirmware:
            return enumerateDeviceFirmware(ctx: context)
        case .timeMachine:
            return [] // Read-only: Mole skips /Volumes unless --external and local .inProgress requires writable volume.
        }
    }

    // MARK: - Section 1: User essentials (`vendor/mole-runtime/lib/clean/user.sh:321-411`)

    private static func enumerateUserEssentials(ctx: FastCleanEnumerationContext) -> [FastCleanCandidate] {
        var out: [FastCleanCandidate] = []

        // 1. User app cache (`user.sh:340-398`)
        if let denoRoot = resolveDenoCacheRoot(ctx: ctx) {
            let denoPhysical = canonicalPhysicalPath(denoRoot)
            let cachesDir = ctx.homePath("Library/Caches")
            for entry in listVisibleChildren(of: cachesDir) {
                let name = (entry as NSString).lastPathComponent
                // Excluded explicitly in `user.sh:356-358`: Google (Chrome live cache), mbx (Rust build cache), Homebrew
                if name == "Google" || name == "mbx" || name == "Homebrew" {
                    continue
                }
                // Chromium SingletonLock check (`user.sh:220-248, 362-365`)
                if isUserCacheRootHeldBySingleton(entry, ctx: ctx) {
                    continue
                }
                // Deno root containment check (`user.sh:366-376`)
                if denoRoot == entry || denoRoot.hasPrefix(entry + "/") {
                    continue
                }
                if let denoPhys = denoPhysical, isExistingDirectory(entry),
                   let entryPhys = canonicalPhysicalPath(entry),
                   (denoPhys == entryPhys || denoPhys.hasPrefix(entryPhys + "/"))
                {
                    continue
                }
                let cacheTargetKind: FastCleanTargetKind = Self.isAmbiguousReverseDNSCacheName(name)
                    ? .ambiguousReverseDNSCache
                    : .userAppCache
                appendEligible(entry, section: .userEssentials, targetKind: cacheTargetKind, ctx: ctx, into: &out)
            }
        }

        // 2. User app logs (`user.sh:278-319, 401`)
        collectUserLogDirectory(ctx.homePath("Library/Logs"), section: .userEssentials, targetKind: .userAppLog, ctx: ctx, into: &out)

        // 3. Trash (`user.sh:42-124, 403`)
        let trashDir = ctx.homePath(".Trash")
        if !ctx.protection.isPathWhitelisted(trashDir) {
            // Only readable when Full Disk Access is granted (or fixture home in tests).
            if let trashEntries = listAllChildrenStrict(of: trashDir) {
                for item in trashEntries {
                    appendEligible(
                        item,
                        section: .userEssentials,
                        targetKind: .userTrash,
                        ctx: ctx,
                        isTrashTopLevel: true,
                        into: &out
                    )
                }
            }
        }

        // 4. Recent items (`user.sh:414-432`)
        let sharedFileList = ctx.homePath("Library/Application Support/com.apple.sharedfilelist")
        for sfl in [
            "com.apple.LSSharedFileList.RecentApplications.sfl2",
            "com.apple.LSSharedFileList.RecentDocuments.sfl2",
            "com.apple.LSSharedFileList.RecentServers.sfl2",
            "com.apple.LSSharedFileList.RecentHosts.sfl2",
        ] {
            appendEligible(sharedFileList + "/" + sfl, section: .userEssentials, targetKind: .recentItemsSharedFileList, ctx: ctx, into: &out)
        }

        return out
    }

    // MARK: - Section 2: App caches (`vendor/mole-runtime/lib/clean/user.sh:1350-1540`)

    private static func enumerateAppCaches(ctx: FastCleanEnumerationContext) -> [FastCleanCandidate] {
        var out: [FastCleanCandidate] = []

        // System/Apple user caches (`user.sh:1356-1375`)
        appendVisibleChildren(of: ctx.homePath("Library/Saved Application State"), section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)
        appendEligible(ctx.homePath("Library/Caches/com.apple.photoanalysisd"), section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)
        appendEligible(ctx.homePath("Library/Caches/com.apple.akd"), section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/com.apple.WebKit.Networking"), section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)
        collectUserLogDirectory(ctx.homePath("Library/DiagnosticReports"), section: .appCaches, targetKind: .userAppLog, ctx: ctx, into: &out)
        appendEligible(ctx.homePath("Library/Caches/com.apple.QuickLook.thumbnailcache"), section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/Quick Look"), section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)
        for match in globVisibleChildren(in: ctx.homePath("Library/Caches"), prefix: "com.apple.iconservices") {
            appendEligible(match, section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)
        }
        appendVisibleChildren(of: ctx.homePath("Library/IdentityCaches"), section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Suggestions"), section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)
        for sourceDir in listVisibleChildren(of: ctx.homePath("Library/Application Support/AddressBook/Sources")) {
            appendEligible(sourceDir + "/Photos.cache", section: .appCaches, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
        }

        // `clean_support_app_data` (`user.sh:1153-1175`):
        // CrashReporter regular files older than 30 days (`safe_find_delete ... "*" 30 "f"`)
        let crashDir = ctx.homePath("Library/Application Support/CrashReporter")
        for file in findRegularFilesOlderThan(days: 30, in: crashDir, maxDepth: 5, nameGlob: "*", now: ctx.now) {
            appendEligible(file, section: .appCaches, targetKind: .ageBasedHeuristicFile, ctx: ctx, into: &out)
        }
        appendVisibleChildren(of: ctx.homePath("Library/Messages/StickerCache"), section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Messages/Caches/Previews/Attachments"), section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Messages/Caches/Previews/StickerCache"), section: .appCaches, targetKind: .systemAppleCache, ctx: ctx, into: &out)

        // Explicit Apple caches (`user.sh:1386-1408`)
        let explicitCacheDirs = [
            "Library/Containers/com.apple.mediaanalysisd/Data/Library/Caches",
            "Library/Containers/com.apple.mediaanalysisd/Data/tmp",
            "Library/Containers/com.apple.AppStore/Data/Library/Caches",
            "Library/Containers/com.apple.configurator.xpc.InternetService/Data/tmp",
            "Library/Containers/com.apple.wallpaper.extension.aerials/Data/tmp",
            "Library/Containers/com.apple.geod/Data/tmp",
            "Library/Containers/com.apple.stocks/Data/Library/Caches",
            "Library/Caches/com.apple.helpd",
            "Library/Caches/GeoServices",
            "Library/Containers/com.apple.AvatarUI.AvatarPickerMemojiPicker/Data/Library/Caches",
            "Library/Containers/com.apple.AMPArtworkAgent/Data/Library/Caches",
            "Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/Library/Caches",
            "Library/Containers/com.apple.NeptuneOneExtension/Data/Library/Caches",
            "Library/Containers/com.apple.AppleMediaServicesUI.UtilityExtension/Data/tmp",
            "Library/Caches/com.apple.AppleMediaServices",
            "Library/Caches/com.apple.duetexpertd",
            "Library/Caches/com.apple.parsecd",
            "Library/Caches/com.apple.python",
        ]
        for rel in explicitCacheDirs {
            let kind: FastCleanTargetKind = rel.hasPrefix("Library/Containers/")
                ? .sandboxedContainerCache
                : .systemAppleCache
            appendVisibleChildren(of: ctx.homePath(rel), section: .appCaches, targetKind: kind, ctx: ctx, into: &out)
        }

        // Sandboxed Containers & Group Containers (`user.sh:1412-1760`):
        // Mole's `_mole_should_refuse_live_user_cache_path` requires `_mole_complete_lsof_mode == 0`
        // for every Container/Group Container cache path (`file_ops.sh:970-986`).
        // When `hasCompleteOpenHandleVisibility == false` (unprivileged user), Mole refuses all of them.
        if ctx.processSnapshot.hasCompleteOpenHandleVisibility {
            enumerateSandboxedContainers(ctx: ctx, into: &out)
        }

        // Handoff pasteboard (`user.sh:1489-1540`): items older than 60 minutes.
        let pasteboardDir = ctx.homePath("Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard")
        if isPhysicalNonSymlinkDirectory(pasteboardDir) && !ctx.protection.isPathWhitelisted(pasteboardDir) {
            let cutoff = ctx.now.timeIntervalSince1970 - 3600
            for child in listVisibleChildren(of: pasteboardDir) where !isSymlink(child) {
                if let mtime = fileMtimeSeconds(child), mtime < cutoff {
                    appendEligible(child, section: .appCaches, targetKind: .ageBasedHeuristicFile, ctx: ctx, into: &out)
                }
            }
        }

        return out
    }

    private static func enumerateSandboxedContainers(
        ctx: FastCleanEnumerationContext,
        into out: inout [FastCleanCandidate]
    ) {
        let containersDir = ctx.homePath("Library/Containers")
        for container in listVisibleChildren(of: containersDir) {
            guard isPhysicalNonSymlinkDirectory(container) else { continue }
            let bundleID = (container as NSString).lastPathComponent
            if ctx.protection.isCriticalSystemComponent(bundleID) || ctx.protection.shouldProtectData(bundleID) {
                continue
            }
            let cacheDir = container + "/Data/Library/Caches"
            guard isPhysicalNonSymlinkDirectory(cacheDir) else { continue }
            let kind: FastCleanTargetKind = Self.isAmbiguousReverseDNSCacheName(bundleID)
                ? .ambiguousReverseDNSCache
                : .sandboxedContainerCache
            for item in listVisibleChildren(of: cacheDir) where !isSymlink(item) {
                appendEligible(item, section: .appCaches, targetKind: kind, ctx: ctx, into: &out)
            }
        }
    }

    // MARK: - Section 3: Browsers (`vendor/mole-runtime/lib/clean/user.sh:2205-2471`)

    private static func enumerateBrowsers(ctx: FastCleanEnumerationContext) -> [FastCleanCandidate] {
        var out: [FastCleanCandidate] = []
        let proc = ctx.processSnapshot

        appendVisibleChildren(of: ctx.homePath("Library/Caches/com.apple.Safari"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)

        // Google Chrome (guard checked BEFORE sizing!)
        if !proc.isGoogleChromeRunning {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/Google/Chrome"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            let chromeRoot = ctx.homePath("Library/Application Support/Google/Chrome")
            let profileLeaves = [
                "Application Cache", "Code Cache", "GPUCache",
                "DawnCache", "GrShaderCache", "GraphiteDawnCache",
            ]
            for profile in listVisibleDirectories(of: chromeRoot) {
                for leaf in profileLeaves {
                    appendVisibleChildren(of: profile + "/" + leaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                }
            }
            for topLeaf in [
                "component_crx_cache", "ShaderCache", "GrShaderCache", "GraphiteDawnCache",
                "Crashpad/completed", "OptGuideOnDeviceModel",
                "OptGuideOnDeviceClassifierModel", "optimization_guide_model_store",
            ] {
                appendVisibleChildren(of: chromeRoot + "/" + topLeaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            }
        }
        appendVisibleChildren(of: ctx.homePath("Library/Application Support/Google/GoogleUpdater/crx_cache"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
        for oldFile in globVisibleChildren(in: ctx.homePath("Library/Application Support/Google/GoogleUpdater"), suffix: ".old") {
            appendEligible(oldFile, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
        }

        // Chromium
        if !proc.isExactProcessRunning(["Chromium"]) {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/Chromium"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
        }

        // Microsoft Edge
        appendVisibleChildren(of: ctx.homePath("Library/Caches/com.microsoft.edgemac"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)

        // Arc
        let arcSupport = ctx.homePath("Library/Application Support/Arc")
        if isExistingDirectory(arcSupport) {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/company.thebrowser.Browser"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            if !proc.isExactProcessRunning(["Arc"]) {
                let arcLeaves = ["Code Cache", "GPUCache", "DawnCache", "GrShaderCache", "GraphiteDawnCache"]
                for base in [arcSupport, arcSupport + "/User Data"] {
                    for profile in listVisibleDirectories(of: base) {
                        for leaf in arcLeaves {
                            appendVisibleChildren(of: profile + "/" + leaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                        }
                    }
                    for topLeaf in ["ShaderCache", "GrShaderCache", "GraphiteDawnCache", "component_crx_cache", "extensions_crx_cache", "Crashpad/completed"] {
                        appendVisibleChildren(of: base + "/" + topLeaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                    }
                }
            }
        }

        // Dia
        appendVisibleChildren(of: ctx.homePath("Library/Caches/company.thebrowser.dia"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
        if isExistingDirectory(ctx.homePath("Library/Application Support/Dia")) && !proc.isExactProcessRunning(["Dia"]) {
            for profile in listVisibleDirectories(of: ctx.homePath("Library/Caches/Dia/User Data")) {
                appendVisibleChildren(of: profile + "/Cache", section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                appendVisibleChildren(of: profile + "/Code Cache", section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            }
            let diaUserData = ctx.homePath("Library/Application Support/Dia/User Data")
            for topLeaf in ["GraphiteDawnCache", "GPUPersistentCache", "component_crx_cache", "extensions_crx_cache"] {
                appendVisibleChildren(of: diaUserData + "/" + topLeaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            }
            for profile in listVisibleDirectories(of: diaUserData) {
                for leaf in ["DawnGraphiteCache", "DawnWebGPUCache", "GPUCache"] {
                    appendVisibleChildren(of: profile + "/" + leaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                }
            }
        }

        // Brave
        if isExistingDirectory(ctx.homePath("Library/Application Support/BraveSoftware")) && !proc.isExactProcessRunning(["Brave Browser"]) {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/BraveSoftware/Brave-Browser"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            let braveRoot = ctx.homePath("Library/Application Support/BraveSoftware/Brave-Browser")
            for profile in listVisibleDirectories(of: braveRoot) {
                for leaf in ["Application Cache", "Code Cache", "GPUCache", "DawnCache", "GrShaderCache", "GraphiteDawnCache"] {
                    appendVisibleChildren(of: profile + "/" + leaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                }
            }
            for topLeaf in ["component_crx_cache", "ShaderCache", "GrShaderCache", "GraphiteDawnCache", "Crashpad/completed"] {
                appendVisibleChildren(of: braveRoot + "/" + topLeaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            }
        }

        // Helium & Yandex
        if isExistingDirectory(ctx.homePath("Library/Application Support/net.imput.helium")) {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/net.imput.helium"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            let helium = ctx.homePath("Library/Application Support/net.imput.helium")
            for profile in listVisibleDirectories(of: helium) {
                appendVisibleChildren(of: profile + "/GPUCache", section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                appendVisibleChildren(of: profile + "/Application Cache", section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            }
            for topLeaf in ["component_crx_cache", "extensions_crx_cache", "GrShaderCache", "GraphiteDawnCache", "ShaderCache"] {
                appendVisibleChildren(of: helium + "/" + topLeaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            }
        }
        if isExistingDirectory(ctx.homePath("Library/Application Support/Yandex")) {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/Yandex/YandexBrowser"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            let yandex = ctx.homePath("Library/Application Support/Yandex/YandexBrowser")
            for topLeaf in ["ShaderCache", "GrShaderCache", "GraphiteDawnCache"] {
                appendVisibleChildren(of: yandex + "/" + topLeaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            }
            for profile in listVisibleDirectories(of: yandex) {
                appendVisibleChildren(of: profile + "/GPUCache", section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            }
        }

        // Firefox
        if !proc.isExactProcessRunning(["Firefox"]) {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/Firefox"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            for profile in listVisibleDirectories(of: ctx.homePath("Library/Application Support/Firefox/Profiles")) {
                appendVisibleChildren(of: profile + "/cache2", section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            }
        }

        // Opera, Vivaldi, Comet, Orion, Zen, QQBrowser3, BrowserOS
        appendVisibleChildren(of: ctx.homePath("Library/Caches/com.operasoftware.Opera"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
        if isExistingDirectory(ctx.homePath("Library/Application Support/Vivaldi")) {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/com.vivaldi.Vivaldi"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            if !proc.isExactProcessRunning(["Vivaldi"]) {
                let vivaldi = ctx.homePath("Library/Application Support/Vivaldi")
                for profile in listVisibleDirectories(of: vivaldi) {
                    for leaf in ["Code Cache", "GPUCache", "DawnCache", "GrShaderCache", "GraphiteDawnCache"] {
                        appendVisibleChildren(of: profile + "/" + leaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                    }
                }
                for topLeaf in ["ShaderCache", "GrShaderCache", "GraphiteDawnCache", "Crashpad/completed"] {
                    appendVisibleChildren(of: vivaldi + "/" + topLeaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                }
            }
        }
        appendVisibleChildren(of: ctx.homePath("Library/Caches/Comet"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/com.kagi.kagimacOS"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/zen"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)

        if isExistingDirectory(ctx.homePath("Library/Application Support/QQBrowser3")) {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/com.tencent.QQBrowser3"), section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            if !proc.isExactProcessRunning(["QQBrowser3"]) {
                let qq = ctx.homePath("Library/Application Support/QQBrowser3")
                for profile in listVisibleDirectories(of: qq) {
                    appendVisibleChildren(of: profile + "/Code Cache", section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                    appendVisibleChildren(of: profile + "/GPUCache", section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                }
                for topLeaf in ["ShaderCache", "GrShaderCache", "GraphiteDawnCache", "component_crx_cache", "Crashpad/completed"] {
                    appendVisibleChildren(of: qq + "/" + topLeaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                }
            }
        }

        let browserOSRunning = proc.isExactProcessRunning(["BrowserOS", "BrowserOS Helper"])
            || proc.matchesCommandLineSubstring("/BrowserOS.app/")
        if !browserOSRunning
            && (isExistingDirectory(ctx.homePath("Library/Application Support/BrowserOS"))
                || isExistingDirectory(ctx.homePath("Library/Caches/BrowserOS")))
        {
            for profile in listVisibleDirectories(of: ctx.homePath("Library/Caches/BrowserOS")) {
                appendVisibleChildren(of: profile + "/Cache", section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                appendVisibleChildren(of: profile + "/Code Cache", section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            }
            let bos = ctx.homePath("Library/Application Support/BrowserOS")
            for profile in listVisibleDirectories(of: bos) {
                for leaf in ["GPUCache", "DawnGraphiteCache", "DawnWebGPUCache"] {
                    appendVisibleChildren(of: profile + "/" + leaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
                }
            }
            for topLeaf in ["ShaderCache", "GrShaderCache", "GraphiteDawnCache", "GPUPersistentCache", "component_crx_cache", "Crashpad/completed"] {
                appendVisibleChildren(of: bos + "/" + topLeaf, section: .browsers, targetKind: .browserCache, ctx: ctx, into: &out)
            }
        }

        return out
    }

    // MARK: - Section 4: Cloud & Office (`vendor/mole-runtime/lib/clean/user.sh:2474-2560`)

    private static func enumerateCloudAndOffice(ctx: FastCleanEnumerationContext) -> [FastCleanCandidate] {
        var out: [FastCleanCandidate] = []
        let proc = ctx.processSnapshot

        if !proc.isExactProcessRunning(["Dropbox"]) {
            appendEligible(ctx.homePath("Library/Caches/com.getdropbox.dropbox"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
            for m in globVisibleChildren(in: ctx.homePath("Library/Caches"), prefix: "com.dropbox.") {
                appendEligible(m, section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
            }
        }
        if !proc.isExactProcessRunning(["Google Drive"]) {
            appendEligible(ctx.homePath("Library/Caches/com.google.GoogleDrive"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        }
        appendEligible(ctx.homePath("Library/Caches/com.baidu.netdisk"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        appendEligible(ctx.homePath("Library/Caches/com.alibaba.teambitiondisk"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        appendEligible(ctx.homePath("Library/Caches/com.box.desktop"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        if !proc.isExactProcessRunning(["OneDrive"]) {
            appendEligible(ctx.homePath("Library/Caches/com.microsoft.OneDrive"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        }

        // Office apps (`user.sh:2534-2560`)
        appendEligible(ctx.homePath("Library/Caches/com.microsoft.Word"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Containers/com.microsoft.Word/Data/Library/Caches"), section: .cloudAndOffice, targetKind: .sandboxedContainerCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Containers/com.microsoft.Word/Data/tmp"), section: .cloudAndOffice, targetKind: .sandboxedContainerCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Containers/com.microsoft.Word/Data/Library/Logs"), section: .cloudAndOffice, targetKind: .sandboxedContainerCache, ctx: ctx, into: &out)
        appendEligible(ctx.homePath("Library/Caches/com.microsoft.Excel"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Containers/com.microsoft.Excel/Data/Library/Caches"), section: .cloudAndOffice, targetKind: .sandboxedContainerCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Containers/com.microsoft.Excel/Data/tmp"), section: .cloudAndOffice, targetKind: .sandboxedContainerCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Containers/com.microsoft.Excel/Data/Library/Logs"), section: .cloudAndOffice, targetKind: .sandboxedContainerCache, ctx: ctx, into: &out)
        appendEligible(ctx.homePath("Library/Caches/com.microsoft.Powerpoint"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/com.microsoft.Outlook"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        for m in globVisibleChildren(in: ctx.homePath("Library/Caches"), prefix: "com.apple.iWork.") {
            appendEligible(m, section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        }
        appendEligible(ctx.homePath("Library/Caches/com.kingsoft.wpsoffice.mac"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/org.mozilla.thunderbird"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/com.apple.mail"), section: .cloudAndOffice, targetKind: .cloudAndOfficeCache, ctx: ctx, into: &out)

        return out
    }

    // MARK: - Section 5: Developer tools (`vendor/mole-runtime/lib/clean/dev.sh:6519-6570`)

    private static func enumerateDeveloperTools(ctx: FastCleanEnumerationContext) -> [FastCleanCandidate] {
        var out: [FastCleanCandidate] = []
        let proc = ctx.processSnapshot

        // 5.1 npm / pnpm / corepack / bun / tnpm / Yarn v1 (`dev.sh:662-723`)
        for sub in ["_cacache", "_logs", "_prebuilds"] {
            appendVisibleChildren(of: ctx.homePath(".npm/" + sub), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        for metaDir in globVisibleChildren(in: ctx.homePath("Library/Caches/pnpm"), prefix: "metadata") {
            appendVisibleChildren(of: metaDir, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        // Bun cache (`dev.sh:619-624`): Mole calls safe_clean on `~/.bun/install/cache/*` when `bun` is NOT in PATH.
        if !ctx.isExecutableInPath("bun") && !proc.isBunRunning {
            appendVisibleChildren(of: ctx.homePath(".bun/install/cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        appendVisibleChildren(of: ctx.homePath(".tnpm/_cacache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".tnpm/_logs"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/Yarn"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)

        // 5.2 Python (`dev.sh:949-980`)
        appendVisibleChildren(of: ctx.homePath(".pyenv/cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".cache/poetry"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/pypoetry/artifacts"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/pypoetry/cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        if !ctx.isExecutableInPath("uv") && !proc.isExactProcessRunning(["uv", "uvx"]) {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/uv"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        appendVisibleChildren(of: ctx.homePath(".cache/ruff"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".cache/mypy"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".pytest_cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)

        // 5.3 mise (`dev.sh:1281-1303`)
        if !ctx.isExecutableInPath("mise") {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/mise"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }

        // 5.4 Rust (`dev.sh:1474-1496`)
        let cargoHome = resolveToolHome(ctx.environment["CARGO_HOME"], fallback: ctx.homePath(".cargo"))
        let rustupHome = resolveToolHome(ctx.environment["RUSTUP_HOME"], fallback: ctx.homePath(".rustup"))
        if !proc.isRustBuildRunning {
            appendVisibleChildren(of: cargoHome + "/registry/cache", section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        appendVisibleChildren(of: rustupHome + "/downloads", section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)

        // 5.5 Ruby & Perl (`dev.sh:1498-1510`)
        appendVisibleChildren(of: ctx.homePath(".rbenv/cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".gem/specs"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        for rubyVer in listVisibleDirectories(of: ctx.homePath(".gem/ruby")) {
            for gem in globVisibleChildren(in: rubyVer + "/cache", suffix: ".gem") {
                appendEligible(gem, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
            }
        }
        appendVisibleChildren(of: ctx.homePath(".bundle/cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".cpan/build"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)

        // 5.6 Docker & Cloud (`dev.sh:1727-1769`)
        appendVisibleChildren(of: ctx.homePath(".docker/buildx/cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendEligible(ctx.homePath(".kube/cache/discovery"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendEligible(ctx.homePath(".kube/cache/http"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".local/share/containers/storage/tmp"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".config/gcloud/logs"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".azure/logs"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)

        // 5.7 Shell (`dev.sh:6447-6463`)
        for omzEntry in listVisibleChildren(of: ctx.homePath(".oh-my-zsh/cache")) {
            if (omzEntry as NSString).lastPathComponent == "completions" { continue }
            appendEligible(omzEntry, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        appendVisibleChildren(of: ctx.homePath(".cache/pre-commit"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)

        // 5.8 Frontend (`dev.sh:1771-1783`)
        for rel in [
            ".cache/typescript", ".cache/electron", ".cache/node-gyp", ".node-gyp",
            ".turbo/cache", ".vite/cache", ".cache/vite", ".cache/webpack",
            ".parcel-cache", ".cache/eslint", ".cache/prettier",
        ] {
            appendVisibleChildren(of: ctx.homePath(rel), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }

        // 5.9 Project caches (`.next/cache/*`, `__pycache__`, `.dart_tool`, sibling `build/`) (`caches.sh:270-1157`)
        // Always FUZZY (`.projectCacheWalk`): locked until authoritative background Mole dry-run lists the path.
        if ctx.enableProjectCacheScan && !Task.isCancelled {
            let projectCacheTargets = scanProjectCaches(ctx: ctx)
            for path in projectCacheTargets {
                appendEligible(path, section: .developerTools, targetKind: .projectCacheWalk, ctx: ctx, into: &out)
            }
        }

        // 5.10 Mobile (`dev.sh:3314-3339`)
        for studioDir in globVisibleChildren(in: ctx.homePath("Library/Caches/Google"), prefix: "AndroidStudio") {
            appendVisibleChildren(of: studioDir, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        appendVisibleChildren(of: ctx.homePath(".android/build-cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".android/cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        if !proc.isXcodeBuildToolingRunning {
            appendVisibleChildren(of: ctx.homePath("Library/Developer/Xcode/UserData/IB Support"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        appendVisibleChildren(of: ctx.homePath(".cache/swift-package-manager"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/org.swift.swiftpm"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        for expoSub in [
            "expo-go", "android-apk-cache", "ios-simulator-app-cache",
            "native-modules-cache", "schema-cache", "template-cache", "versions-cache",
        ] {
            appendVisibleChildren(of: ctx.homePath(".expo/" + expoSub), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }

        // 5.11 JVM / Gradle (`dev.sh:3342-3465`)
        let gradleRoot = ctx.homePath(".gradle")
        if isPhysicalNonSymlinkDirectory(gradleRoot) && !proc.isGradleDaemonRunning {
            for buildCache in globVisibleChildren(in: gradleRoot + "/caches", prefix: "build-cache-") {
                if isExistingDirectory(buildCache) {
                    appendVisibleChildren(of: buildCache, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
                }
            }
            for sub in ["notifications", "daemon", "workers"] {
                let subDir = gradleRoot + "/" + sub
                if isPhysicalNonSymlinkDirectory(subDir) {
                    appendVisibleChildren(of: subDir, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
                }
            }
        }
        appendVisibleChildren(of: ctx.homePath("Library/Logs/JetBrains"), section: .developerTools, targetKind: .userAppLog, ctx: ctx, into: &out)

        // 5.12 Other langs & Clang ModuleCache (`dev.sh:915-946, 4515-4532`)
        appendVisibleChildren(of: ctx.homePath(".composer/cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/composer"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".cache/bazel"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".cache/zig"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        if !proc.isClangToolingRunning, let darwinCache = ctx.darwinUserCacheDirectory {
            let clangRoot = darwinCache + "/clang"
            if isPhysicalNonSymlinkDirectory(clangRoot) {
                for child in listAllChildren(of: clangRoot) where !isSymlink(child) {
                    appendEligible(child, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
                }
            }
        }

        // 5.13 CI/CD, Database, API tools, Network (`dev.sh:4533-4661, 6465-6470`)
        for rel in [
            ".cache/terraform", ".grafana/cache", ".cache/gitlab-runner",
            ".github/cache", ".circleci/cache", ".sonar/cache",
            "Library/Caches/com.sequel-ace.sequel-ace",
            "Library/Caches/com.eggerapps.Sequel-Pro",
            "Library/Caches/redis-desktop-manager",
            "Library/Caches/com.postmanlabs.mac",
            "Library/Caches/com.konghq.insomnia",
            "Library/Caches/com.tinyapp.TablePlus",
            "Library/Caches/com.getpaw.Paw",
            "Library/Caches/com.charlesproxy.charles",
            "Library/Caches/com.proxyman.NSProxy",
            ".cache/curl", ".cache/wget",
            "Library/Caches/curl", "Library/Caches/wget",
        ] {
            appendVisibleChildren(of: ctx.homePath(rel), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        for m in globVisibleChildren(in: ctx.homePath("Library/Caches"), prefix: "com.navicat.") {
            appendEligible(m, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        for m in globVisibleChildren(in: ctx.homePath("Library/Caches"), prefix: "com.dbeaver.") {
            appendEligible(m, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        appendEligible(ctx.homePath("Library/Caches/com.redis.RedisInsight"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)

        // 5.14 Dev misc (`dev.sh:6340-6445`)
        for m in globVisibleChildren(in: ctx.homePath("Library/Caches"), prefix: "com.unity3d.") {
            appendVisibleChildren(of: m, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        for rel in [
            "Library/Caches/com.mongodb.compass",
            "Library/Caches/com.github.GitHubDesktop",
            "Library/Caches/SentryCrash",
            "Library/Caches/KSCrash",
            "Library/Caches/com.crashlytics.data",
            ".cache/prisma",
            ".cache/opencode",
            "Library/Application Support/com.wondershare.Installer",
        ] {
            let kind: FastCleanTargetKind = rel.hasPrefix("Library/Application Support/")
                ? .appSupportExplicitCache
                : .developerToolFixedCache
            appendVisibleChildren(of: ctx.homePath(rel), section: .developerTools, targetKind: kind, ctx: ctx, into: &out)
        }

        // Electron dev apps: check running process BEFORE enumerating/sizing (eliminates Filo 15.2s waste!).
        let electronDevApps: [(owner: String, base: String, subdirs: [String])] = [
            ("Antigravity", "Library/Application Support/Antigravity", ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache"]),
            ("Filo", "Library/Application Support/Filo/production", ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache"]),
            ("Claude", "Library/Application Support/Claude", ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "sentry"]),
            ("Qoder", "Library/Application Support/Qoder", ["Cache", "CachedData", "CachedExtensionVSIXs", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "logs"]),
        ]
        for app in electronDevApps {
            let baseDir = ctx.homePath(app.base)
            guard isExistingDirectory(baseDir) else { continue }
            guard !proc.isNamedAppRunning(app.owner) else { continue }
            for sub in app.subdirs {
                appendVisibleChildren(of: baseDir + "/" + sub, section: .developerTools, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
            }
        }

        // T3 Code preview browser caches (`dev.sh:6054-6101`)
        if !proc.isT3CodeRunning {
            for profile in ["t3code-v2", "T3 Code (Alpha)"] {
                let profileDir = ctx.homePath("Library/Application Support/" + profile)
                let partitionsDir = profileDir + "/Partitions"
                guard isPhysicalNonSymlinkDirectory(partitionsDir) else { continue }
                for part in globVisibleChildren(in: partitionsDir, prefix: "t3code-preview-") {
                    for leaf in ["Cache", "Code Cache"] {
                        let leafDir = part + "/" + leaf
                        if isPhysicalNonSymlinkDirectory(leafDir) {
                            appendVisibleChildren(of: leafDir, section: .developerTools, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
                        }
                    }
                }
            }
        }

        // Cursor Agent logs (> 7 days) (`dev.sh:6419-6433`)
        let cursorAgentDir = ctx.homePath(".local/share/cursor-agent")
        for file in findRegularFilesOlderThan(days: 7, in: cursorAgentDir, maxDepth: 5, nameGlob: "*.log", now: ctx.now) {
            appendEligible(file, section: .developerTools, targetKind: .ageBasedHeuristicFile, ctx: ctx, into: &out)
        }
        let cursorWorkerDir = ctx.homePath("Library/Application Support/Cursor/User/globalStorage/anysphere.cursor-agent-worker")
        for file in findRegularFilesOlderThan(days: 7, in: cursorWorkerDir, maxDepth: 5, nameGlob: "cursor-agent-worker-*.log", now: ctx.now) {
            appendEligible(file, section: .developerTools, targetKind: .ageBasedHeuristicFile, ctx: ctx, into: &out)
        }

        // Elixir & OCaml (`dev.sh:6473-6483`)
        appendVisibleChildren(of: ctx.homePath(".hex/cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".opam/download-cache"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)

        // 5.15 Xcode & CoreSimulator (`app_caches.sh:215-537`)
        if !proc.isCoreSimulatorProcessRunning && !isAnySimulatorBooted(ctx: ctx) {
            appendVisibleChildren(of: ctx.homePath("Library/Developer/CoreSimulator/Caches"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
            for devDir in listVisibleDirectories(of: ctx.homePath("Library/Developer/CoreSimulator/Devices")) {
                appendVisibleChildren(of: devDir + "/data/tmp", section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
            }
            appendVisibleChildren(of: ctx.homePath("Library/Logs/CoreSimulator"), section: .developerTools, targetKind: .userAppLog, ctx: ctx, into: &out)
        }

        if !proc.isXcodeBuildToolingRunning {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/com.apple.dt.Xcode"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
            appendVisibleChildren(of: ctx.homePath("Library/Developer/Xcode/Products"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
            let ddDir = ctx.homePath("Library/Developer/Xcode/DerivedData")
            for proj in listVisibleDirectories(of: ddDir) {
                appendEligible(proj, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
            }
        }

        // 5.16 Code editors (`app_caches.sh:622-681`)
        if !proc.isNamedAppRunning("Visual Studio Code") {
            let vscode = ctx.homePath("Library/Application Support/Code")
            for sub in ["logs", "Cache", "CachedExtensionVSIXs", "CachedData"] {
                appendVisibleChildren(of: vscode + "/" + sub, section: .developerTools, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
            }
            for ws in listVisibleDirectories(of: vscode + "/WebStorage") {
                appendVisibleChildren(of: ws + "/CacheStorage", section: .developerTools, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
            }
        }
        for sub in globVisibleChildren(in: ctx.homePath("Library/Caches"), prefix: "com.sublimetext.") {
            appendVisibleChildren(of: sub, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }
        appendVisibleChildren(of: ctx.homePath("Library/Caches/Zed"), section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        if !proc.isNamedAppRunning("Zed") {
            appendVisibleChildren(of: ctx.homePath("Library/Application Support/Zed/node/cache"), section: .developerTools, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
            for nodeVer in globVisibleChildren(in: ctx.homePath("Library/Application Support/Zed/node"), prefix: "node-v") {
                appendVisibleChildren(of: nodeVer + "/cache", section: .developerTools, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
            }
        }
        appendVisibleChildren(of: ctx.homePath("Library/Logs/Zed"), section: .developerTools, targetKind: .userAppLog, ctx: ctx, into: &out)

        // Obsolete VS Code / Cursor extensions (`.obsolete` JSON) (`app_caches.sh:589-613`)
        for extRootRel in [".vscode/extensions", ".vscode-insiders/extensions", ".cursor/extensions"] {
            let extRoot = ctx.homePath(extRootRel)
            for staleDir in obsoleteExtensionDirs(in: extRoot) {
                appendEligible(staleDir, section: .developerTools, targetKind: .obsoleteIDEExtension, ctx: ctx, into: &out)
            }
        }

        if isExistingDirectory(ctx.homePath("Library/Application Support/CodeBuddy CN"))
            && !proc.isNamedAppRunning("CodeBuddy CN")
        {
            let cb = ctx.homePath("Library/Application Support/CodeBuddy CN")
            for sub in ["Cache", "CachedData", "CachedExtensionVSIXs", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "logs"] {
                appendVisibleChildren(of: cb + "/" + sub, section: .developerTools, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
            }
        }
        if isExistingDirectory(ctx.homePath("Library/Application Support/Cursor"))
            && !proc.isNamedAppRunning("Cursor")
        {
            let cursor = ctx.homePath("Library/Application Support/Cursor")
            for sub in ["Cache", "CachedData", "CachedExtensionVSIXs", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache", "logs"] {
                appendVisibleChildren(of: cursor + "/" + sub, section: .developerTools, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
            }
            for ws in listVisibleDirectories(of: cursor + "/WebStorage") {
                appendVisibleChildren(of: ws + "/CacheStorage", section: .developerTools, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
            }
        }

        // 5.17 Homebrew downloads only (`dev.sh:6561`; skip `.incomplete` active fetches per `file_ops.sh:297`)
        for dl in listVisibleChildren(of: ctx.homePath("Library/Caches/Homebrew/downloads")) {
            if dl.hasSuffix(".incomplete") && !ctx.processSnapshot.hasCompleteOpenHandleVisibility {
                continue
            }
            appendEligible(dl, section: .developerTools, targetKind: .developerToolFixedCache, ctx: ctx, into: &out)
        }

        return out
    }

    // MARK: - Section 6: Apps & utilities (`vendor/mole-runtime/lib/clean/app_caches.sh:2383-2410`)

    private static func enumerateAppsAndUtilities(ctx: FastCleanEnumerationContext) -> [FastCleanCandidate] {
        var out: [FastCleanCandidate] = []
        let proc = ctx.processSnapshot

        // Communication apps (`app_caches.sh:1171-1210`)
        let guardedAppSupportCaches: [(owner: String, paths: [String])] = [
            ("Discord", ["Library/Application Support/discord/Cache"]),
            ("Legcord", ["Library/Application Support/legcord/Cache"]),
            ("Vesktop", ["Library/Application Support/vesktop/sessionData/Cache", "Library/Application Support/vesktop/sessionData/Code Cache"]),
            ("Slack", ["Library/Application Support/Slack/Cache"]),
            ("Microsoft Teams", [
                "Library/Application Support/Microsoft/Teams/Cache",
                "Library/Application Support/Microsoft/Teams/Application Cache",
                "Library/Application Support/Microsoft/Teams/Code Cache",
                "Library/Application Support/Microsoft/Teams/GPUCache",
                "Library/Application Support/Microsoft/Teams/logs",
                "Library/Application Support/Microsoft/Teams/tmp",
            ]),
            ("mihomo-party", [
                "Library/Application Support/mihomo-party/Cache",
                "Library/Application Support/mihomo-party/Code Cache",
                "Library/Application Support/mihomo-party/GPUCache",
                "Library/Application Support/mihomo-party/DawnGraphiteCache",
                "Library/Application Support/mihomo-party/DawnWebGPUCache",
                "Library/Application Support/mihomo-party/logs",
            ]),
        ]
        for app in guardedAppSupportCaches {
            guard !proc.isNamedAppRunning(app.owner) else { continue }
            for rel in app.paths {
                appendVisibleChildren(of: ctx.homePath(rel), section: .appsAndUtilities, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
            }
        }

        // Standard cache subtrees across communication/AI/design/video/productivity/media/gaming/shell/utils
        let childSweepDirs = [
            // Communication & DingTalk & AI
            "Library/Caches/us.zoom.xos",
            "Library/Caches/com.tencent.xinWeChat",
            "Library/Caches/ru.keepcoder.Telegram",
            "Library/Caches/com.microsoft.teams2",
            "Library/Caches/net.whatsapp.WhatsApp",
            "Library/Caches/com.skype.skype",
            "Library/Caches/com.tencent.meeting",
            "Library/Caches/com.tencent.WeWorkMac",
            "Library/Caches/com.tencent.qq",
            "Library/Caches/dd.work.exclusive4aliding",
            "Library/Caches/com.alibaba.AliLang.osx",
            "Library/Application Support/iDingTalk/log",
            "Library/Application Support/iDingTalk/holmeslogs",
            "Library/Caches/com.openai.chat",
            "Library/Caches/com.anthropic.claudefordesktop",
            "Library/Logs/Claude",
            "Library/Caches/com.lmstudio.lmstudio",
            // Design & Video & 3D
            "Library/Caches/com.bohemiancoding.sketch3",
            "Library/Application Support/com.bohemiancoding.sketch3/cache",
            "Library/Caches/net.telestream.screenflow10",
            "Library/Caches/com.apple.FinalCut",
            "Library/Caches/com.blackmagic-design.DaVinciResolve",
            "Movies/CacheClip",
            "Library/Caches/org.blenderfoundation.blender",
            "Library/Caches/com.maxon.cinema4d",
            // Productivity
            "Library/Caches/com.tw93.MiaoYan",
            "Library/Caches/com.klee.desktop",
            "Library/Caches/klee_desktop",
            "Library/Caches/com.orabrowser.app",
            "Library/Caches/com.filo.client",
            "Library/Caches/com.flomoapp.mac",
            "Library/Application Support/Quark/Cache/videoCache",
            "Library/Containers/com.ranchero.NetNewsWire-Evergreen/Data/Library/Caches",
            "Library/Containers/com.ideasoncanvas.mindnode/Data/Library/Caches",
            ".cache/kaku",
            "Library/Application Support/spacedrive/thumbnails",
            "Library/Containers/is.follow/Data/Library/Application Support/Folo/Cache/Cache_Data",
            // Media & Video players
            "Library/Caches/com.apple.TV",
            "Library/Caches/com.tencent.QQMusic",
            "Library/Caches/com.tencent.QQMusicMac",
            "Library/Containers/com.tencent.QQMusicMac/Data/Library/Caches",
            "Library/Caches/com.kugou.mac",
            "Library/Caches/com.kuwo.mac",
            "Library/Caches/tv.danmaku.bili",
            "Library/Containers/com.wuziqi.SenPlayer/Data/tmp/videoCache",
            "Library/Application Support/stremio/stremio-server/stremio-cache",
            // Download managers & Gaming
            "Library/Caches/com.charlessoft.pacifist",
            "Library/Caches/com.valvesoftware.steam",
            "Library/Application Support/Steam/htmlcache",
            "Library/Application Support/Steam/appcache",
            "Library/Application Support/Steam/depotcache",
            "Library/Application Support/Steam/steamapps/shadercache",
            "Library/Application Support/Steam/logs",
            "Library/Caches/com.epicgames.EpicGamesLauncher",
            "Library/Caches/com.blizzard.Battle.net",
            "Library/Application Support/Battle.net/Cache",
            "Library/Caches/com.gog.galaxy",
            "Library/Application Support/minecraft/logs",
            "Library/Application Support/minecraft/crash-reports",
            "Library/Application Support/minecraft/webcache",
            "Library/Application Support/minecraft/webcache2",
            ".lunarclient/game-cache",
            ".lunarclient/launcher-cache",
            ".lunarclient/logs",
            "Library/Caches/net.pcsx2.PCSX2",
            "Library/Application Support/PCSX2/cache",
            "Library/Logs/PCSX2",
            "Library/Caches/net.rpcs3.rpcs3",
            "Library/Application Support/rpcs3/logs",
            // Shell utils (`app_caches.sh:2281-2292`)
            ".cacher/logs",
            ".kite/logs",
            "Library/Caches/dev.warp.Warp-Stable",
            "Library/Caches/SentryCrash/Warp",
            "Library/Caches/com.mitchellh.ghostty",
            // System utils, Notes, Launchers (`app_caches.sh:2294-2334`)
            "Library/Caches/com.runjuu.Input-Source-Pro",
            "Library/Caches/macos-wakatime.WakaTime",
            "Library/Application Support/WeType/com.onevcat.Kingfisher.ImageCache.WeType",
            "Library/Application Support/WeType/DictUpdate",
            "Library/Caches/ws.stash.app.mac",
            "Library/Caches/notion.id",
            "Library/Caches/md.obsidian",
            "Library/Caches/com.runningwithcrayons.Alfred",
            "Library/Caches/cx.c3.theunarchiver",
        ]
        for rel in childSweepDirs {
            let kind: FastCleanTargetKind
            if rel.hasPrefix("Library/Application Support/") {
                kind = .appSupportExplicitCache
            } else if rel.hasPrefix("Library/Containers/") {
                kind = .sandboxedContainerCache
            } else if rel.hasPrefix("Library/Logs/") {
                kind = .userAppLog
            } else {
                kind = .appUtilityExplicitCache
            }
            appendVisibleChildren(of: ctx.homePath(rel), section: .appsAndUtilities, targetKind: kind, ctx: ctx, into: &out)
        }

        // Prefix-globbed app caches
        let prefixGlobs = [
            "com.feishu.", "com.adobe.PremierePro.", "com.sketchup.",
            "com.douyu.", "com.huya.", "smart.stremio", "com.folx.",
            "com.ea.", "com.riotgames.", "com.logseq.", "com.bear-writer.",
            "com.evernote.", "com.yinxiang.", "com.teamviewer.", "com.anydesk.",
            "com.todesk.", "com.sunlogin.",
        ]
        for prefix in prefixGlobs {
            for dir in globVisibleChildren(in: ctx.homePath("Library/Caches"), prefix: prefix) {
                appendVisibleChildren(of: dir, section: .appsAndUtilities, targetKind: .appUtilityExplicitCache, ctx: ctx, into: &out)
            }
        }

        // Whole-directory / direct-file targets (`app_caches.sh:2095-2292`)
        let wholeTargets = [
            "Library/Caches/com.apple.Music",
            "Library/Caches/com.apple.podcasts",
            "Library/Containers/com.apple.podcasts/Data/tmp/StreamedMedia",
            "Library/Caches/tv.plex.player.desktop",
            "Library/Caches/com.netease.163music",
            "Library/Caches/com.colliderli.iina",
            "Library/Caches/org.videolan.vlc",
            "Library/Caches/io.mpv",
            "Library/Caches/com.iqiyi.player",
            "Library/Caches/com.tencent.tenvideo",
            "Library/Caches/net.xmac.aria2gui",
            "Library/Caches/org.m0k.transmission",
            "Library/Caches/com.qbittorrent.qBittorrent",
            "Library/Caches/com.youdao.YoudaoDict",
            "Library/Caches/com.bob-build.Bob",
            "Library/Caches/com.reincubate.camo",
            "Library/Caches/com.xnipapp.xnip",
            "Library/Caches/com.readdle.smartemail-Mac",
            "Library/Caches/com.todoist.mac.Todoist",
            ".lesshst",
            ".viminfo.tmp",
            ".wget-hsts",
            "Library/Logs/warp.log",
        ]
        for rel in wholeTargets {
            let kind: FastCleanTargetKind
            if rel.hasPrefix("Library/Containers/") {
                kind = .sandboxedContainerCache
            } else if rel.hasPrefix("Library/Logs/") {
                kind = .userAppLog
            } else {
                kind = .appUtilityExplicitCache
            }
            appendEligible(ctx.homePath(rel), section: .appsAndUtilities, targetKind: kind, ctx: ctx, into: &out)
        }

        for prefix in ["com.downie.Downie-", "com.eudic.", "com.cleanshot.", "com.airmail.", "com.any.do."] {
            for match in globVisibleChildren(in: ctx.homePath("Library/Caches"), prefix: prefix) {
                appendEligible(match, section: .appsAndUtilities, targetKind: .appUtilityExplicitCache, ctx: ctx, into: &out)
            }
        }

        // Shell completion dotfiles `~/.zcompdump*` (`app_caches.sh:2282`)
        for zcomp in globAllChildren(in: ctx.homeDirectory, prefix: ".zcompdump") {
            appendEligible(zcomp, section: .appsAndUtilities, targetKind: .appUtilityExplicitCache, ctx: ctx, into: &out)
        }

        // Feishu disk caches (`app_caches.sh:1191-1195`)
        if !proc.isFeishuOrLarkRunning {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/LarkShell"), section: .appsAndUtilities, targetKind: .appUtilityExplicitCache, ctx: ctx, into: &out)
            appendVisibleChildren(of: ctx.homePath("Library/Containers/com.bytedance.macos.feishu/Data/Library/Caches"), section: .appsAndUtilities, targetKind: .sandboxedContainerCache, ctx: ctx, into: &out)
        }

        // Figma Desktop caches (`app_caches.sh:1263-1298`)
        if !proc.isNamedAppRunning("Figma") {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/com.figma.Desktop"), section: .appsAndUtilities, targetKind: .appUtilityExplicitCache, ctx: ctx, into: &out)
            appendVisibleChildren(of: ctx.homePath("Library/Caches/com.figma.agent"), section: .appsAndUtilities, targetKind: .appUtilityExplicitCache, ctx: ctx, into: &out)
            let figmaRoot = ctx.homePath("Library/Application Support/Figma/DesktopProfile")
            if isPhysicalNonSymlinkDirectory(figmaRoot) {
                for profile in listVisibleDirectories(of: figmaRoot) where !isSymlink(profile) {
                    for leaf in ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache"] {
                        let leafDir = profile + "/" + leaf
                        if isPhysicalNonSymlinkDirectory(leafDir) {
                            appendVisibleChildren(of: leafDir, section: .appsAndUtilities, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
                        }
                    }
                }
            }
        }

        // Update package leftovers (>3 days old) (`app_caches.sh:2368-2380`)
        let threeDaysSec: TimeInterval = 259_200
        for rel in [
            "Library/Application Support/LarkShell/update/update_downloading",
            "Library/Application Support/LarkInternational/update/update_downloading",
        ] {
            for stale in collectStaleRegularFiles(in: ctx.homePath(rel), minAgeSeconds: threeDaysSec, extensions: ["zip", "dmg", "pkg"], now: ctx.now) {
                appendEligible(stale, section: .appsAndUtilities, targetKind: .ageBasedHeuristicFile, ctx: ctx, into: &out)
            }
        }
        for rel in [
            "Library/Application Support/Citro Labs/EgoUpdater/crx_cache",
            "Library/Application Support/Tabbit/TabbitUpdater/crx_cache",
        ] {
            for stale in collectStaleRegularFiles(in: ctx.homePath(rel), minAgeSeconds: threeDaysSec, extensions: nil, now: ctx.now) {
                appendEligible(stale, section: .appsAndUtilities, targetKind: .ageBasedHeuristicFile, ctx: ctx, into: &out)
            }
        }

        return out
    }

    // MARK: - Section 7: Virtualization (`vendor/mole-runtime/lib/clean/user.sh:2700-2709`)

    private static func enumerateVirtualization(ctx: FastCleanEnumerationContext) -> [FastCleanCandidate] {
        var out: [FastCleanCandidate] = []
        appendEligible(ctx.homePath("Library/Caches/com.vmware.fusion"), section: .virtualization, targetKind: .virtualizationCache, ctx: ctx, into: &out)
        for m in globVisibleChildren(in: ctx.homePath("Library/Caches"), prefix: "com.parallels.") {
            appendEligible(m, section: .virtualization, targetKind: .virtualizationCache, ctx: ctx, into: &out)
        }
        if !ctx.processSnapshot.isExactProcessRunning(["UTM"]) {
            appendVisibleChildren(of: ctx.homePath("Library/Caches/com.utmapp.UTM"), section: .virtualization, targetKind: .virtualizationCache, ctx: ctx, into: &out)
            appendVisibleChildren(of: ctx.homePath("Library/Containers/com.utmapp.UTM/Data/Library/Caches"), section: .virtualization, targetKind: .sandboxedContainerCache, ctx: ctx, into: &out)
            appendVisibleChildren(of: ctx.homePath("Library/Containers/com.utmapp.UTM/Data/tmp"), section: .virtualization, targetKind: .sandboxedContainerCache, ctx: ctx, into: &out)
        }
        appendEligible(ctx.homePath("VirtualBox VMs/.cache"), section: .virtualization, targetKind: .virtualizationCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath("Library/Caches/lima/download/by-url-sha256"), section: .virtualization, targetKind: .virtualizationCache, ctx: ctx, into: &out)
        appendVisibleChildren(of: ctx.homePath(".vagrant.d/tmp"), section: .virtualization, targetKind: .virtualizationCache, ctx: ctx, into: &out)
        return out
    }

    // MARK: - Section 8: Application Support (`vendor/mole-runtime/lib/clean/user.sh:2787-3053`)

    private static func enumerateApplicationSupport(ctx: FastCleanEnumerationContext) -> [FastCleanCandidate] {
        var out: [FastCleanCandidate] = []
        let appSupportRoot = ctx.homePath("Library/Application Support")
        guard isExistingDirectory(appSupportRoot) else { return out }

        let regenerableMarkers = [
            "Code Cache", "GPUCache", "DawnCache", "GrShaderCache",
            "GraphiteDawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "Crashpad",
        ]

        // Generic heuristic walk over arbitrary Application Support subfolders -> always FUZZY (`.appSupportHeuristicWalk`).
        for appDir in listVisibleDirectories(of: appSupportRoot) {
            let appName = (appDir as NSString).lastPathComponent
            if ctx.protection.isPathWhitelisted(appDir)
                || ctx.protection.shouldProtectPath(appDir)
                || ctx.protection.shouldProtectData(appName)
                || ctx.protection.shouldProtectData(appName.lowercased())
                || ctx.protection.isCriticalSystemComponent(appName)
            {
                continue
            }
            if ctx.processSnapshot.isSingletonLockInUse(at: appDir) {
                continue
            }

            var candidateDirs = [
                appDir + "/Code Cache",
                appDir + "/GPUCache",
                appDir + "/DawnCache",
                appDir + "/GrShaderCache",
                appDir + "/GraphiteDawnCache",
                appDir + "/DawnGraphiteCache",
                appDir + "/DawnWebGPUCache",
                appDir + "/Crashpad/completed",
            ]
            let hasMarker = regenerableMarkers.contains { fileOrSymlinkExists(appDir + "/" + $0) }
            if hasMarker {
                candidateDirs.append(appDir + "/Cache")
                candidateDirs.append(appDir + "/CachedData")
            }

            for candidate in candidateDirs {
                guard isExistingDirectory(candidate) else { continue }
                if ctx.protection.shouldProtectPath(candidate) || ctx.protection.isPathWhitelisted(candidate) {
                    continue
                }
                let children = listAllChildren(of: candidate)
                if children.count > 100 {
                    // Mirrors `user.sh:2879-2899`: >100 items -> bulk entry with unknown size.
                    appendEligible(candidate, section: .applicationSupport, targetKind: .appSupportHeuristicWalk, ctx: ctx, skipSizing: true, into: &out)
                    continue
                }
                for item in children {
                    appendEligible(item, section: .applicationSupport, targetKind: .appSupportHeuristicWalk, ctx: ctx, into: &out)
                }
            }
        }

        // Explicit Group Container logs allowlist (`user.sh:2964-3053`)
        let contentDelivery = ctx.homePath("Library/Group Containers/group.com.apple.contentdelivery")
        for sub in ["Logs", "Library/Logs"] {
            let candidate = contentDelivery + "/" + sub
            guard isExistingDirectory(candidate) else { continue }
            let children = listAllChildren(of: candidate)
            if children.count > 100 {
                appendEligible(candidate, section: .applicationSupport, targetKind: .appSupportHeuristicWalk, ctx: ctx, skipSizing: true, into: &out)
            } else {
                for item in children {
                    appendEligible(item, section: .applicationSupport, targetKind: .appSupportExplicitCache, ctx: ctx, into: &out)
                }
            }
        }

        return out
    }

    // MARK: - Section 10: Apple Silicon updates (`vendor/mole-runtime/lib/clean/user.sh:4218-4227`)

    private static func enumerateAppleSiliconUpdates(ctx: FastCleanEnumerationContext) -> [FastCleanCandidate] {
        guard ctx.isAppleSilicon else { return [] }
        var out: [FastCleanCandidate] = []
        appendEligible("/Library/Apple/usr/share/rosetta/rosetta_update_bundle", section: .appleSiliconUpdates, targetKind: .appleSiliconUpdate, ctx: ctx, into: &out)
        appendEligible(ctx.homePath("Library/Caches/com.apple.rosetta.update"), section: .appleSiliconUpdates, targetKind: .appleSiliconUpdate, ctx: ctx, into: &out)
        appendEligible(ctx.homePath("Library/Caches/com.apple.amp.mediasevicesd"), section: .appleSiliconUpdates, targetKind: .appleSiliconUpdate, ctx: ctx, into: &out)
        return out
    }

    // MARK: - Section 11: Device backups & firmware (`vendor/mole-runtime/lib/clean/user.sh:3108-3150`)

    private static func enumerateDeviceFirmware(ctx: FastCleanEnumerationContext) -> [FastCleanCandidate] {
        // Mirrors `_cached_device_firmware_delete_guard` (`user.sh:3095-3100`):
        // requires complete open-handle visibility (`_mole_paths_have_open_handle`).
        guard ctx.processSnapshot.hasCompleteOpenHandleVisibility else {
            return []
        }
        var out: [FastCleanCandidate] = []
        let dirs = [
            ctx.homePath("Library/iTunes/iPhone Software Updates"),
            ctx.homePath("Library/iTunes/iPad Software Updates"),
            ctx.homePath("Library/iTunes/iPod Software Updates"),
            ctx.homePath("Library/iTunes/Apple TV Software Updates"),
        ]
        for dir in dirs where isPhysicalNonSymlinkDirectory(dir) {
            for file in listVisibleChildren(of: dir) where file.hasSuffix(".ipsw") && isRegularNonSymlinkFile(file) {
                appendEligible(file, section: .deviceBackupsAndFirmware, targetKind: .deviceFirmware, ctx: ctx, into: &out)
            }
        }
        return out
    }

    // MARK: - Project Cache Scanner (`vendor/mole-runtime/lib/clean/caches.sh:270-1157`)

    private static let prunedProjectDirNames: Set<String> = [
        "Library", ".Trash", "node_modules", ".tmp", ".git", ".svn", ".hg",
        ".venv", "venv", ".pnpm-store", ".fvm", "DerivedData", "Pods",
        "miniconda3", "anaconda3", "miniforge3", "mambaforge", "site-packages",
        "target", ".build", ".gradle", "Index.noindex", "_cacache",
    ]

    private static let excludedHomeTopLevelDirs: Set<String> = [
        "Library", "Applications", "Movies", "Music", "Pictures", "Public",
    ]

    private static func scanProjectCaches(ctx: FastCleanEnumerationContext) -> [String] {
        let totalBudgetNs = UInt64(max(1.0, ctx.projectCacheScanTimeout) * 1_000_000_000)
        let globalDeadlineNs = DispatchTime.now().uptimeNanoseconds &+ totalBudgetNs

        let roots = discoverProjectRoots(ctx: ctx, deadlineNs: globalDeadlineNs)
        guard !roots.isEmpty else { return [] }

        let cloudStorageRoot = ctx.homePath("Library/CloudStorage")
        let walkableRoots = roots.filter { $0 != cloudStorageRoot }
        guard !walkableRoots.isEmpty else { return [] }

        // True work-stealing parallel directory queue across all cores:
        // depth <= 4 subdirectories are pushed back to the shared queue so huge single-child
        // roots like ~/Dropbox/source_code or ~/dev_tools/flutter fan out across all 8 workers.
        struct WalkItem: Sendable {
            let path: String
            let depth: Int
            let rootDev: UInt64
            let checkDataless: Bool
        }

        final class SharedWalkQueue: @unchecked Sendable {
            private let cond = NSCondition()
            private var queue: [WalkItem] = []
            private var activeWorkers = 0
            private var stopped = false
            private var foundCandidates: [String] = []

            init(initial: [WalkItem]) {
                self.queue = initial
            }

            func pop(deadlineNs: UInt64) -> WalkItem? {
                cond.lock()
                defer { cond.unlock() }
                while queue.isEmpty {
                    if stopped || activeWorkers == 0 || Task.isCancelled || DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                        stopped = true
                        cond.broadcast()
                        return nil
                    }
                    cond.wait(until: Date().addingTimeInterval(0.05))
                }
                if stopped || Task.isCancelled || DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                    stopped = true
                    cond.broadcast()
                    return nil
                }
                activeWorkers += 1
                return queue.removeLast()
            }

            func finishItem(newSharedItems: [WalkItem], newCandidates: [String]) {
                cond.lock()
                if !newSharedItems.isEmpty {
                    queue.append(contentsOf: newSharedItems)
                }
                if !newCandidates.isEmpty {
                    foundCandidates.append(contentsOf: newCandidates)
                }
                activeWorkers -= 1
                if !newSharedItems.isEmpty || (queue.isEmpty && activeWorkers == 0) {
                    cond.broadcast()
                }
                cond.unlock()
            }

            func allFound() -> [String] {
                cond.lock()
                defer { cond.unlock() }
                return foundCandidates
            }
        }

        var initialItems: [WalkItem] = []
        let cloudSyncHints: Set<String> = ["Dropbox", "Documents", "Desktop", "MEGAsync", "OneDrive", "Google Drive", "CloudStorage"]
        for root in walkableRoots {
            guard case .success(let rootStat) = MacOSBulkDirReader.lstatEntry(at: root),
                  rootStat.kind == .directory,
                  !rootStat.isDataless
            else {
                continue
            }
            let base = (root as NSString).lastPathComponent
            let checkDataless = cloudSyncHints.contains(base) || root.contains("CloudStorage") || root.contains("Mobile Documents")
            initialItems.append(WalkItem(path: root, depth: 0, rootDev: rootStat.device, checkDataless: checkDataless))
        }
        guard !initialItems.isEmpty else { return [] }

        let workQueue = SharedWalkQueue(initial: initialItems)
        let mountPoints = FastCleanSizer.currentMountPointPaths()
        let workerCount = 12

        DispatchQueue.concurrentPerform(iterations: workerCount) { _ in
            while let item = workQueue.pop(deadlineNs: globalDeadlineNs) {
                var sharedPush: [WalkItem] = []
                var localFound: [String] = []
                var localStack: [(String, Int)] = [(item.path, item.depth)]
                var visited = 0

                while let (dirPath, depth) = localStack.popLast() {
                    visited += 1
                    if (visited & 31) == 0 {
                        if Task.isCancelled || DispatchTime.now().uptimeNanoseconds >= globalDeadlineNs {
                            break
                        }
                    }
                    guard depth < 9 else { continue }
                    let subdirs = listSubdirectoriesViaReaddir(
                        at: dirPath,
                        checkDataless: item.checkDataless
                    )
                    for name in subdirs {
                        if prunedProjectDirNames.contains(name) || name.hasPrefix(".build-") {
                            continue
                        }
                        let childPath = dirPath + "/" + name
                        if mountPoints.contains(childPath) {
                            continue
                        }
                        if name == "__pycache__" {
                            if pycacheHasBytecode(childPath) {
                                localFound.append(childPath)
                            }
                            continue
                        }
                        if name == ".dart_tool" {
                            localFound.append(childPath)
                            let siblingBuild = dirPath + "/build"
                            if isPhysicalNonSymlinkDirectory(siblingBuild) {
                                localFound.append(siblingBuild)
                            }
                            continue
                        }
                        if name == ".next" {
                            let nextCache = childPath + "/cache"
                            if isPhysicalNonSymlinkDirectory(nextCache) {
                                localFound.append(contentsOf: listVisibleNonDatalessChildren(of: nextCache))
                            }
                            continue
                        }
                        let nextDepth = depth + 1
                        if nextDepth < 9 {
                            if nextDepth <= 2 {
                                sharedPush.append(WalkItem(path: childPath, depth: nextDepth, rootDev: item.rootDev, checkDataless: item.checkDataless))
                            } else {
                                localStack.append((childPath, nextDepth))
                            }
                        }
                    }
                }
                workQueue.finishItem(newSharedItems: sharedPush, newCandidates: localFound)
            }
        }

        let candidatePaths = workQueue.allFound()
        guard !candidatePaths.isEmpty else { return [] }

        // Deduplicate preserving deterministic sorted order (`caches.sh:989`)
        let uniqueCandidates = Array(Set(candidatePaths)).sorted()

        // Filter out any candidate that holds a nested `.git` repo or is tracked by Git (`caches.sh:584-860`).
        return filterUntrackedProjectCaches(uniqueCandidates, deadlineNs: globalDeadlineNs)
    }

    private static func discoverProjectRoots(
        ctx: FastCleanEnumerationContext,
        deadlineNs: UInt64
    ) -> [String] {
        var rawRoots: [String] = []
        for path in ctx.protection.rules.defaultProjectSearchPaths where isExistingDirectory(path) {
            rawRoots.append(path)
        }
        // `~/.config/mole/purge_paths` (`caches.sh:280-282`)
        let purgePathsFile = ctx.homePath(".config/mole/purge_paths")
        if let content = try? String(contentsOfFile: purgePathsFile, encoding: .utf8) {
            for line in content.components(separatedBy: "\n") {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
                let expanded = MoleProtectionRules.expandShellVars(trimmed, home: ctx.homeDirectory)
                if isExistingDirectory(expanded) {
                    rawRoots.append(expanded)
                }
            }
        }

        // Top-level `$HOME/*/` containing project indicators within depth 5 (`caches.sh:297-331`) — parallelized.
        // Skip directories already included via defaultProjectSearchPaths / purge_paths.
        let alreadyIncluded = Set(rawRoots)
        let indicatorSet = Set(ctx.protection.rules.projectIndicators)
        let topDirs = listVisibleDirectories(of: ctx.homeDirectory).filter { dir in
            if alreadyIncluded.contains(dir) { return false }
            let base = (dir as NSString).lastPathComponent
            return !base.hasPrefix(".") && !excludedHomeTopLevelDirs.contains(base)
        }
        if !topDirs.isEmpty {
            let discoveryDeadline = min(
                deadlineNs,
                DispatchTime.now().uptimeNanoseconds &+ UInt64(2.0 * 1_000_000_000)
            )
            final class MatchedRoots: @unchecked Sendable {
                private let lock = NSLock()
                var items: [String] = []
                func append(_ path: String) {
                    lock.lock(); items.append(path); lock.unlock()
                }
            }
            let matched = MatchedRoots()
            DispatchQueue.concurrentPerform(iterations: topDirs.count) { idx in
                let dir = topDirs[idx]
                let buffer = BulkDirBuffer()
                if directoryHasProjectIndicator(
                    dir,
                    indicators: indicatorSet,
                    maxDepth: 5,
                    buffer: buffer,
                    deadlineNs: discoveryDeadline
                ) {
                    matched.append(dir)
                }
            }
            rawRoots.append(contentsOf: matched.items.sorted())
        }

        // Deduplicate by (device, inode) (`caches.sh:350-359`)
        struct DevIno: Hashable { let dev: UInt64; let ino: UInt64 }
        var seen = Set<DevIno>()
        var unique: [String] = []
        for r in rawRoots {
            var st = Darwin.stat()
            guard stat(r, &st) == 0 else { continue }
            let key = DevIno(dev: UInt64(bitPattern: Int64(st.st_dev)), ino: UInt64(st.st_ino))
            if seen.insert(key).inserted {
                unique.append(r)
            }
        }
        return unique
    }

    private static func directoryHasProjectIndicator(
        _ root: String,
        indicators: Set<String>,
        maxDepth: Int,
        buffer: BulkDirBuffer,
        deadlineNs: UInt64
    ) -> Bool {
        _ = buffer
        var stack: [(String, Int)] = [(root, 0)]
        var count = 0
        while let (dir, depth) = stack.popLast() {
            count += 1
            if (count & 31) == 0 && (Task.isCancelled || DispatchTime.now().uptimeNanoseconds >= deadlineNs) {
                return false
            }
            if count > 4000 { return false }
            guard let dp = Darwin.opendir(dir) else { continue }
            defer { Darwin.closedir(dp) }
            while let ent = Darwin.readdir(dp) {
                let namlen = Int(ent.pointee.d_namlen)
                let dtype = ent.pointee.d_type
                let name = withUnsafePointer(to: ent.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: namlen + 1) { cStr in
                        String(
                            decoding: UnsafeBufferPointer(
                                start: UnsafeRawPointer(cStr).assumingMemoryBound(to: UInt8.self),
                                count: namlen
                            ),
                            as: UTF8.self
                        )
                    }
                }
                if name == "." || name == ".." { continue }
                if indicators.contains(name) {
                    return true
                }
                if dtype == DT_DIR && depth + 1 < maxDepth && !prunedProjectDirNames.contains(name) {
                    stack.append((dir + "/" + name, depth + 1))
                }
            }
        }
        return false
    }

    private static func pycacheHasBytecode(_ dir: String) -> Bool {
        guard case .success(let listing) = MacOSBulkDirReader.readDirectory(at: dir) else {
            return false
        }
        return listing.entries.contains { entry in
            entry.name.hasSuffix(".pyc") || entry.name.hasSuffix(".pyo")
        }
    }

    /// Mirrors `project_cache_build_git_index` + `_project_cache_holds_nested_repo` (`caches.sh:584-840`):
    /// batches `git -C <repo> ls-files -z -- <specs...>` ONCE per enclosing Git repo,
    /// failing closed (keeping/skipping candidate) if Git tracks any file or if Git fails.
    private static func filterUntrackedProjectCaches(
        _ candidates: [String],
        deadlineNs: UInt64
    ) -> [String] {
        // 1. Parallel nested `.git` check across candidates.
        final class FlaggedIndexSet: @unchecked Sendable {
            private let lock = NSLock()
            private var flagged = Set<Int>()

            func mark(_ idx: Int) {
                lock.lock()
                flagged.insert(idx)
                lock.unlock()
            }

            func snapshot() -> Set<Int> {
                lock.lock()
                defer { lock.unlock() }
                return flagged
            }
        }
        let flaggedNested = FlaggedIndexSet()

        DispatchQueue.concurrentPerform(iterations: candidates.count) { idx in
            let cand = candidates[idx]
            if isSymlink(cand) {
                flaggedNested.mark(idx)
            } else if isExistingDirectory(cand) && directoryContainsNestedGitRepo(cand) {
                flaggedNested.mark(idx)
            }
        }
        let nestedGitIndices = flaggedNested.snapshot()

        // 2. Group remaining candidates by enclosing git repo root (or nil if outside any repo).
        var byRepo: [String: [(original: String, relSpec: String)]] = [:]
        var nonRepoCandidates: [String] = []
        var repoCache: [String: String?] = [:]

        for (idx, cand) in candidates.enumerated() {
            if nestedGitIndices.contains(idx) { continue }
            guard let physical = canonicalPhysicalPath(cand) else { continue }
            if let repo = findEnclosingGitRepo(for: physical, cache: &repoCache) {
                if repo == physical { continue }
                guard physical.hasPrefix(repo + "/") else { continue }
                let relSpec = String(physical.dropFirst(repo.count + 1))
                byRepo[repo, default: []].append((cand, relSpec))
            } else {
                nonRepoCandidates.append(cand)
            }
        }

        final class SafePathCollector: @unchecked Sendable {
            private let lock = NSLock()
            var paths = Set<String>()
            init(_ initial: [String]) { paths = Set(initial) }
            func insert(_ p: String) {
                lock.lock(); paths.insert(p); lock.unlock()
            }
        }
        let safeCollector = SafePathCollector(nonRepoCandidates)

        // 3. Run batched `git -C <repo> ls-files -z` across repos in parallel.
        let repoPairs = Array(byRepo)
        if !repoPairs.isEmpty {
            DispatchQueue.concurrentPerform(iterations: repoPairs.count) { idx in
                if Task.isCancelled || DispatchTime.now().uptimeNanoseconds >= deadlineNs {
                    return
                }
                let (repo, items) = repoPairs[idx]
                guard let trackedRelPaths = runGitLsFiles(repo: repo, specs: items.map(\.relSpec)) else {
                    return // Git query failed -> fail closed
                }
                for item in items {
                    let prefix = item.relSpec + "/"
                    let isTracked = trackedRelPaths.contains { tracked in
                        tracked == item.relSpec || tracked.hasPrefix(prefix)
                    }
                    if !isTracked {
                        safeCollector.insert(item.original)
                    }
                }
            }
        }

        let safeSet = safeCollector.paths
        return candidates.filter { safeSet.contains($0) }
    }

    private static func findEnclosingGitRepo(for physicalPath: String, cache: inout [String: String?]) -> String? {
        var current = (physicalPath as NSString).deletingLastPathComponent
        var visited: [String] = []
        while current.count > 1 {
            if let cached = cache[current] {
                for v in visited { cache[v] = cached }
                return cached
            }
            visited.append(current)
            let dotGit = current + "/.git"
            var st = Darwin.stat()
            if Darwin.lstat(dotGit, &st) == 0 {
                for v in visited { cache[v] = current }
                return current
            }
            let next = (current as NSString).deletingLastPathComponent
            if next == current { break }
            current = next
        }
        for v in visited { cache[v] = nil }
        return nil
    }

    private static func directoryContainsNestedGitRepo(_ dir: String) -> Bool {
        var stack: [String] = [dir]
        while let current = stack.popLast() {
            let fd = current.withCString { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW) }
            if fd < 0 { continue }
            var gitSt = Darwin.stat()
            if Darwin.fstatat(fd, ".git", &gitSt, AT_SYMLINK_NOFOLLOW) == 0 {
                Darwin.close(fd)
                return true
            }
            guard let dp = Darwin.fdopendir(fd) else {
                Darwin.close(fd)
                continue
            }
            defer { Darwin.closedir(dp) }
            while let ent = Darwin.readdir(dp) {
                let dtype = ent.pointee.d_type
                guard dtype == DT_DIR || dtype == DT_UNKNOWN else { continue }
                let namlen = Int(ent.pointee.d_namlen)
                let name = withUnsafePointer(to: ent.pointee.d_name) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: namlen + 1) { cStr in
                        String(
                            decoding: UnsafeBufferPointer(
                                start: UnsafeRawPointer(cStr).assumingMemoryBound(to: UInt8.self),
                                count: namlen
                            ),
                            as: UTF8.self
                        )
                    }
                }
                if name == "." || name == ".." { continue }
                if name == ".git" { return true }
                if dtype == DT_DIR {
                    stack.append(current + "/" + name)
                }
            }
        }
        return false
    }

    /// Ultra-fast directory-only reader using `opendir` + `readdir` (`d_type == DT_DIR`).
    /// Never loads regular-file inodes (unlike `getattrlistbulk` with `ATTR_CMN_FLAGS`),
    /// making 180k-directory project trees ~10x faster to walk while checking `SF_DATALESS`
    /// via `fstatat` for cloud-synced roots (`Dropbox`, `Documents`, `Desktop`, `CloudStorage`).
    private static func listSubdirectoriesViaReaddir(
        at dirPath: String,
        checkDataless: Bool
    ) -> [String] {
        let fd = dirPath.withCString { Darwin.open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW) }
        if fd < 0 { return [] }
        guard let dp = Darwin.fdopendir(fd) else {
            Darwin.close(fd)
            return []
        }
        defer { Darwin.closedir(dp) }

        let dirFD = Darwin.dirfd(dp)
        let sfDatalessFlag: UInt32 = 0x4000_0000
        var subdirs: [String] = []

        while let ent = Darwin.readdir(dp) {
            let dtype = ent.pointee.d_type
            guard dtype == DT_DIR || dtype == DT_UNKNOWN else { continue }
            let namlen = Int(ent.pointee.d_namlen)
            let maybeName: String? = withUnsafePointer(to: ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: namlen + 1) { cStr in
                    let bytes = UnsafeBufferPointer(
                        start: UnsafeRawPointer(cStr).assumingMemoryBound(to: UInt8.self),
                        count: namlen
                    )
                    if (namlen == 1 && bytes[0] == 0x2E)
                        || (namlen == 2 && bytes[0] == 0x2E && bytes[1] == 0x2E)
                    {
                        return nil
                    }
                    if dtype == DT_UNKNOWN || checkDataless {
                        var st = Darwin.stat()
                        guard Darwin.fstatat(dirFD, cStr, &st, AT_SYMLINK_NOFOLLOW) == 0,
                              (st.st_mode & S_IFMT) == S_IFDIR,
                              (st.st_flags & sfDatalessFlag) == 0
                        else {
                            return nil
                        }
                    }
                    return String(decoding: bytes, as: UTF8.self)
                }
            }
            if let name = maybeName {
                subdirs.append(name)
            }
        }
        return subdirs
    }

    private static func runGitLsFiles(repo: String, specs: [String]) -> [String]? {
        guard !specs.isEmpty else { return [] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", repo, "ls-files", "-z", "--"] + specs
        process.standardInput = FileHandle.nullDevice
        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }

        let deadline = Date().addingTimeInterval(3.0)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            return nil
        }
        let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else {
            return nil
        }
        if data.isEmpty { return [] }
        return data.split(separator: 0).compactMap { String(data: Data($0), encoding: .utf8) }
    }

    private static let knownReverseDNSPrefixes: Set<String> = [
        "com", "org", "net", "io", "dev", "app", "co", "me", "ai", "tv",
        "us", "ru", "cn", "jp", "de", "uk", "ch", "fr", "nl", "eu", "edu",
        "gov", "company", "cloud", "software", "tech", "studio", "tools",
        "design", "works", "one", "pro", "xyz", "info", "biz", "cc", "gg",
        "sh", "so", "to", "is", "cx", "ws", "md", "im", "in", "dd", "kr", "tw",
    ]

    /// Returns `true` when a `~/Library/Caches/<name>` or container folder has a dot-separated name
    /// that is ambiguous under Mole's reverse-DNS corroboration heuristic (`file_ops.sh:485-536`:
    /// needs standard reverse-DNS prefix, >= 3 segments, leaf >= 4 chars, and at least one non-`"com"`
    /// corroborator >= 4 chars). Ambiguous entries are classified `.ambiguousReverseDNSCache` (FUZZY).
    public static func isAmbiguousReverseDNSCacheName(_ name: String) -> Bool {
        guard name.contains(".") else { return false }
        if name.hasPrefix(".") { return true }
        let parts = name.split(separator: ".").map(String.init)
        guard parts.count >= 3,
              let first = parts.first,
              knownReverseDNSPrefixes.contains(first.lowercased()),
              let leaf = parts.last,
              leaf.count >= 4
        else {
            return true
        }
        let corroborators = parts.dropLast().filter { comp in
            comp.count >= 4 && comp.lowercased() != "com"
        }
        return corroborators.isEmpty
    }

    // MARK: - Core Eligibility Gate (Mirrors `_safe_clean_impl` + `record_dry_run_cleanup_target`)

    private static func appendEligible(
        _ rawPath: String,
        section: FastCleanSectionKind,
        targetKind: FastCleanTargetKind,
        ctx: FastCleanEnumerationContext,
        skipSizing: Bool = false,
        isTrashTopLevel: Bool = false,
        into out: inout [FastCleanCandidate]
    ) {
        guard let path = CleanPathValidator.standardizeAbsolute(rawPath) else { return }

        // Must exist (following symlinks for `-e` parity with `bin/clean.sh:1016`)
        var st = Darwin.stat()
        guard stat(path, &st) == 0 else { return }

        // Ownership check (`_mole_user_sink_refuses_on_ownership`): only clean current user's files
        var lst = Darwin.stat()
        if Darwin.lstat(path, &lst) == 0, lst.st_uid != ctx.currentUID {
            return
        }

        // Protection & whitelist checks (`bin/clean.sh:994-1014`)
        if !isTrashTopLevel && ctx.protection.shouldProtectPath(path) {
            return
        }
        if ctx.protection.isPathWhitelisted(path) {
            return
        }
        if ctx.protection.holdsCompiledModelCache(path) {
            return
        }

        // Live reverse-DNS user cache & SQLite gate (`file_ops.sh:946-1060`, `bin/clean.sh:255-278`)
        if shouldRefuseLiveUserCacheOrSQLite(path: path, ctx: ctx) {
            return
        }

        out.append(
            FastCleanCandidate(
                path: path,
                section: section,
                targetKind: targetKind,
                skipSizing: skipSizing,
                isTrashTopLevel: isTrashTopLevel
            )
        )
    }

    /// Mirrors `_mole_should_refuse_live_user_cache_path` (`file_ops.sh:946-1060`)
    /// and `_mole_is_sqlite_database_path` (`bin/clean.sh:266-278`).
    static func shouldRefuseLiveUserCacheOrSQLite(
        path: String,
        ctx: FastCleanEnumerationContext
    ) -> Bool {
        // 1. Direct SQLite file anywhere (`bin/clean.sh:266-278`)
        if MolePathProtectionEngine.isSQLiteDatabasePath(path) {
            if !ctx.processSnapshot.hasCompleteOpenHandleVisibility {
                return true
            }
        }

        // 2. Reverse-DNS user cache scope (`file_ops.sh:206-248`)
        guard let (owner, isContainer) = reverseDNSUserCacheScope(path: path, home: ctx.homeDirectory) else {
            return false
        }

        if ctx.isReverseDNSCacheOwnerRunningCached(owner) {
            return true
        }

        if isContainer {
            // Container caches require complete recursive `lsof` visibility (`file_ops.sh:970-986`).
            if !ctx.processSnapshot.hasCompleteOpenHandleVisibility {
                return true
            }
            return false
        }

        // Standard reverse-DNS cache: check direct regular-file children for SQLite files (`file_ops.sh:998-1057`).
        if isExistingDirectory(path) && !ctx.processSnapshot.hasCompleteOpenHandleVisibility {
            for child in listAllChildren(of: path) {
                if isRegularFile(child) && MolePathProtectionEngine.isSQLiteDatabasePath(child) {
                    return true
                }
            }
        }
        return false
    }

    /// Mirrors `_mole_user_cache_scope` (`vendor/mole-runtime/lib/core/file_ops.sh:206-248`).
    static func reverseDNSUserCacheScope(path: String, home: String) -> (owner: String, isContainer: Bool)? {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        let libraryRoot = home + "/Library"

        let component: String
        let isContainer: Bool
        if trimmed.hasPrefix(libraryRoot + "/Caches/") {
            let rem = String(trimmed.dropFirst((libraryRoot + "/Caches/").count))
            component = rem.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
            isContainer = false
        } else if trimmed.hasPrefix(libraryRoot + "/Containers/") {
            let rem = String(trimmed.dropFirst((libraryRoot + "/Containers/").count))
            let parts = rem.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            component = parts[0]
            let suffix = "/" + parts[1]
            guard suffix == "/Data/Library/Caches" || suffix.hasPrefix("/Data/Library/Caches/") else {
                return nil
            }
            isContainer = true
        } else if trimmed.hasPrefix(libraryRoot + "/Group Containers/") {
            let rem = String(trimmed.dropFirst((libraryRoot + "/Group Containers/").count))
            let parts = rem.split(separator: "/", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            component = parts[0]
            let suffix = "/" + parts[1]
            guard suffix == "/Caches" || suffix.hasPrefix("/Caches/")
                || suffix == "/Library/Caches" || suffix.hasPrefix("/Library/Caches/")
            else {
                return nil
            }
            isContainer = true
        } else {
            return nil
        }

        guard component.contains("."), !component.hasPrefix("."), !component.contains("|") else {
            return nil
        }
        return (component, isContainer)
    }

    // MARK: - Section-Specific Helpers

    /// Mirrors `_clean_user_log_directory` (`vendor/mole-runtime/lib/clean/user.sh:278-319`).
    private static func collectUserLogDirectory(
        _ root: String,
        section: FastCleanSectionKind,
        targetKind: FastCleanTargetKind,
        ctx: FastCleanEnumerationContext,
        into out: inout [FastCleanCandidate]
    ) {
        guard isExistingDirectory(root) else { return }
        // Verify no symlink between root and home (`user.sh:283-286`)
        var ancestor = root
        while ancestor != ctx.homeDirectory {
            guard ancestor.hasPrefix(ctx.homeDirectory + "/"), !isSymlink(ancestor) else {
                return
            }
            let next = (ancestor as NSString).deletingLastPathComponent
            if next == ancestor { return }
            ancestor = next
        }

        let userLogsRoot = ctx.homePath("Library/Logs")
        let reportsDir = root + "/DiagnosticReports"

        for entry in listVisibleChildren(of: root) {
            if root == userLogsRoot && entry == reportsDir {
                if isPhysicalNonSymlinkDirectory(reportsDir) {
                    for report in listVisibleChildren(of: reportsDir) {
                        appendEligible(report, section: section, targetKind: targetKind, ctx: ctx, into: &out)
                    }
                }
                continue
            }
            appendEligible(entry, section: section, targetKind: targetKind, ctx: ctx, into: &out)
        }
    }

    /// Mirrors `mole_deno_cache_root` (`vendor/mole-runtime/lib/core/base.sh:326-344`).
    private static func resolveDenoCacheRoot(ctx: FastCleanEnumerationContext) -> String? {
        let raw = ctx.environment["DENO_DIR"]?.isEmpty == false
            ? ctx.environment["DENO_DIR"]!
            : ctx.homePath("Library/Caches/deno")
        guard raw.hasPrefix("/"),
              !raw.contains("/../"), !raw.hasSuffix("/.."),
              !raw.contains("/./"), !raw.hasSuffix("/."),
              !raw.contains("//")
        else {
            return nil
        }
        let trimmed = raw.hasSuffix("/") && raw.count > 1 ? String(raw.dropLast()) : raw
        let invalidRoots: Set<String> = [
            "", "/", ctx.homeDirectory,
            ctx.homePath("Library"),
            ctx.homePath("Library/Caches"),
            ctx.homePath(".cache"),
        ]
        if invalidRoots.contains(trimmed) { return nil }
        return trimmed
    }

    /// Mirrors `_user_cache_root_held_by_singleton` (`vendor/mole-runtime/lib/clean/user.sh:220-248`).
    private static func isUserCacheRootHeldBySingleton(_ cacheRoot: String, ctx: FastCleanEnumerationContext) -> Bool {
        let caches = ctx.homePath("Library/Caches")
        guard cacheRoot.hasPrefix(caches + "/") else { return false }
        let first = String(cacheRoot.dropFirst(caches.count + 1)).split(separator: "/").first.map(String.init) ?? ""
        // Only plain (non-reverse-DNS) folders (`user.sh:228`)
        guard !first.contains(".") else { return false }

        let support = ctx.homePath("Library/Application Support")
        var level = [cacheRoot]
        for depth in 0...2 {
            var nextLevel: [String] = []
            for folder in level {
                guard isPhysicalNonSymlinkDirectory(folder) else { continue }
                let rel = String(folder.dropFirst(caches.count + 1))
                let mirror = support + "/" + rel
                guard isExistingDirectory(mirror) else { continue }
                if ctx.processSnapshot.isSingletonLockInUse(at: mirror) {
                    return true
                }
                if depth < 2 {
                    nextLevel.append(contentsOf: listVisibleDirectories(of: folder))
                }
            }
            if nextLevel.isEmpty { break }
            level = nextLevel
        }
        return false
    }

    /// Native fast check for booted CoreSimulator devices via `device.plist` (state != 1 shutdown).
    /// Fails closed (returns `true` = treat as active) if any existing `device.plist` is unreadable or booted.
    private static func isAnySimulatorBooted(ctx: FastCleanEnumerationContext) -> Bool {
        if let override = ctx.processSnapshot.hasBootedSimulatorOverride {
            return override
        }
        let devicesDir = ctx.homePath("Library/Developer/CoreSimulator/Devices")
        guard isExistingDirectory(devicesDir) else { return false }
        for devDir in listVisibleDirectories(of: devicesDir) {
            let plistPath = devDir + "/device.plist"
            guard fileOrSymlinkExists(plistPath) else { continue }
            guard let dict = NSDictionary(contentsOfFile: plistPath),
                  let state = dict["state"] as? Int
            else {
                return true // unreadable device.plist -> fail closed
            }
            // CoreSimulator device states: 1 = Shutdown, 3 = Booted, 2 = Shutting Down, 4 = Booting
            if state != 1 {
                return true
            }
        }
        return false
    }

    /// Parses VS Code / Cursor `.obsolete` JSON (`app_caches.sh:555-613`).
    private static func obsoleteExtensionDirs(in extRoot: String) -> [String] {
        let obsoletePath = extRoot + "/.obsolete"
        guard let data = FileManager.default.contents(atPath: obsoletePath),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return []
        }
        var results: [String] = []
        for (key, value) in json {
            guard let boolVal = value as? Bool, boolVal == true else { continue }
            guard !key.isEmpty, key != ".", key != "..", !key.contains("/") else { continue }
            let target = extRoot + "/" + key
            if isExistingDirectory(target) {
                results.append(target)
            }
        }
        return results.sorted()
    }

    private static func resolveToolHome(_ envValue: String?, fallback: String) -> String {
        guard let val = envValue, !val.isEmpty, val.hasPrefix("/"),
              !val.contains("/../"), !val.hasSuffix("/.."), val != "..",
              !val.contains("\n"), !val.contains("\r")
        else {
            return fallback
        }
        return CleanPathValidator.standardizeAbsolute(val) ?? fallback
    }

    // MARK: - Low-Level Filesystem Helpers (No Subprocesses)

    private static func appendVisibleChildren(
        of dir: String,
        section: FastCleanSectionKind,
        targetKind: FastCleanTargetKind,
        ctx: FastCleanEnumerationContext,
        into out: inout [FastCleanCandidate]
    ) {
        for child in listVisibleChildren(of: dir) {
            appendEligible(child, section: section, targetKind: targetKind, ctx: ctx, into: &out)
        }
    }

    private static func listVisibleChildren(of dir: String) -> [String] {
        listAllChildren(of: dir).filter { !((($0 as NSString).lastPathComponent).hasPrefix(".")) }
    }

    private static func listVisibleDirectories(of dir: String) -> [String] {
        listVisibleChildren(of: dir).filter { isExistingDirectory($0) }
    }

    private static func listAllChildren(of dir: String) -> [String] {
        listAllChildrenStrict(of: dir) ?? []
    }

    /// Returns `nil` when the directory cannot be opened (e.g. `EPERM`/`EACCES` on `~/.Trash` without FDA).
    private static func listAllChildrenStrict(of dir: String) -> [String]? {
        guard let dp = Darwin.opendir(dir) else { return nil }
        defer { Darwin.closedir(dp) }
        var results: [String] = []
        while let ent = Darwin.readdir(dp) {
            let namlen = Int(ent.pointee.d_namlen)
            let name = withUnsafePointer(to: ent.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: namlen + 1) { cStr in
                    String(
                        decoding: UnsafeBufferPointer(
                            start: UnsafeRawPointer(cStr).assumingMemoryBound(to: UInt8.self),
                            count: namlen
                        ),
                        as: UTF8.self
                    )
                }
            }
            if name == "." || name == ".." { continue }
            results.append(dir == "/" ? "/\(name)" : "\(dir)/\(name)")
        }
        results.sort()
        return results
    }

    private static func listVisibleNonDatalessChildren(of dir: String) -> [String] {
        guard case .success(let listing) = MacOSBulkDirReader.readDirectory(at: dir) else {
            return []
        }
        return listing.entries
            .filter { !$0.name.hasPrefix(".") && !$0.isDataless }
            .map { dir + "/" + $0.name }
            .sorted()
    }

    private static func globVisibleChildren(in dir: String, prefix: String) -> [String] {
        listVisibleChildren(of: dir).filter { ($0 as NSString).lastPathComponent.hasPrefix(prefix) }
    }

    private static func globVisibleChildren(in dir: String, suffix: String) -> [String] {
        listVisibleChildren(of: dir).filter { ($0 as NSString).lastPathComponent.hasSuffix(suffix) }
    }

    private static func globAllChildren(in dir: String, prefix: String) -> [String] {
        listAllChildren(of: dir).filter { ($0 as NSString).lastPathComponent.hasPrefix(prefix) }
    }

    /// Mirrors `safe_find_delete` (`vendor/mole-runtime/lib/core/file_ops.sh:3558-3600`):
    /// regular non-symlink files matching `nameGlob` within `maxDepth` older than `days` full 24h periods.
    private static func findRegularFilesOlderThan(
        days: Int,
        in baseDir: String,
        maxDepth: Int,
        nameGlob: String,
        now: Date
    ) -> [String] {
        guard isPhysicalNonSymlinkDirectory(baseDir) else { return [] }
        // BSD `find -mtime +N` matches files where floor((now - mtime)/86400) > N => age >= (N + 1) * 86400
        let minAgeSec = TimeInterval((days + 1) * 86_400)
        let cutoff = now.timeIntervalSince1970 - minAgeSec

        var results: [String] = []
        var stack: [(String, Int)] = [(baseDir, 0)]
        let buffer = BulkDirBuffer()

        while let (dir, depth) = stack.popLast() {
            guard depth < maxDepth else { continue }
            guard case .success(let listing) = MacOSBulkDirReader.readDirectory(at: dir, buffer: buffer) else {
                continue
            }
            for entry in listing.entries {
                let child = dir + "/" + entry.name
                switch entry.kind {
                case .file:
                    let mtime = Double(entry.mtimeSec)
                    if days == 0 || (mtime > 0 && mtime <= cutoff) {
                        if nameGlob == "*" || fnmatch(nameGlob, entry.name, 0) == 0 {
                            results.append(child)
                        }
                    }
                case .directory:
                    if !entry.isDataless && depth + 1 < maxDepth {
                        stack.append((child, depth + 1))
                    }
                case .symlink, .other:
                    continue
                }
            }
        }
        results.sort()
        return results
    }

    /// Mirrors `_mole_collect_stale_regular_files` (`vendor/mole-runtime/lib/clean/app_caches.sh:2339-2358`).
    private static func collectStaleRegularFiles(
        in dir: String,
        minAgeSeconds: TimeInterval,
        extensions: Set<String>?,
        now: Date
    ) -> [String] {
        guard isPhysicalNonSymlinkDirectory(dir),
              let phys = canonicalPhysicalPath(dir),
              phys == dir
        else {
            return []
        }
        let nowSec = now.timeIntervalSince1970
        var out: [String] = []
        for entry in listVisibleChildren(of: dir) where isRegularNonSymlinkFile(entry) {
            if let extensions {
                let ext = (entry as NSString).pathExtension.lowercased()
                guard !ext.isEmpty, extensions.contains(ext) else { continue }
            }
            guard let mtime = fileMtimeSeconds(entry), mtime > 0, mtime <= nowSec else { continue }
            if (nowSec - mtime) >= minAgeSeconds {
                out.append(entry)
            }
        }
        return out
    }

    private static func isExistingDirectory(_ path: String) -> Bool {
        var st = Darwin.stat()
        return stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func isPhysicalNonSymlinkDirectory(_ path: String) -> Bool {
        var st = Darwin.stat()
        return Darwin.lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var st = Darwin.stat()
        return stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    private static func isRegularNonSymlinkFile(_ path: String) -> Bool {
        var st = Darwin.stat()
        return Darwin.lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    private static func isSymlink(_ path: String) -> Bool {
        var st = Darwin.stat()
        return Darwin.lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    private static func fileOrSymlinkExists(_ path: String) -> Bool {
        var st = Darwin.stat()
        return Darwin.lstat(path, &st) == 0
    }

    private static func fileMtimeSeconds(_ path: String) -> TimeInterval? {
        var st = Darwin.stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return TimeInterval(st.st_mtimespec.tv_sec)
    }

    private static func canonicalPhysicalPath(_ path: String) -> String? {
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard Darwin.realpath(path, &buf) != nil else { return nil }
        let raw = String(decoding: buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return CleanPathValidator.standardizeAbsolute(raw)
    }
}
