import AppKit
import Darwin
import Foundation

// MARK: - Process Table Snapshot Models

public struct CleanProcessEntry: Sendable, Equatable, Hashable {
    public let pid: Int32
    public let ppid: Int32
    public let processName: String
    public let executablePath: String
    public let commandLine: String
    public let bundleIdentifier: String?

    let executablePathLower: String
    let commandLineLower: String
    let combinedLower: String
    let executablePathLowerUTF8: [UInt8]
    let commandLineLowerUTF8: [UInt8]
    let combinedLowerUTF8: [UInt8]

    public init(
        pid: Int32,
        ppid: Int32 = 0,
        processName: String,
        executablePath: String = "",
        commandLine: String = "",
        bundleIdentifier: String? = nil
    ) {
        self.pid = pid
        self.ppid = ppid
        self.processName = processName
        self.executablePath = executablePath
        let effectiveCmd = commandLine.isEmpty ? (executablePath.isEmpty ? processName : executablePath) : commandLine
        self.commandLine = effectiveCmd
        self.bundleIdentifier = bundleIdentifier
        let exeLower = executablePath.lowercased()
        let cmdLower = effectiveCmd.lowercased()
        let combLower = exeLower.isEmpty ? cmdLower : (cmdLower + " " + exeLower)
        self.executablePathLower = exeLower
        self.commandLineLower = cmdLower
        self.combinedLower = combLower
        self.executablePathLowerUTF8 = Array(exeLower.utf8)
        self.commandLineLowerUTF8 = Array(cmdLower.utf8)
        self.combinedLowerUTF8 = Array(combLower.utf8)
    }
}

/// Immutable one-shot snapshot of running processes taken at scan start.
/// Replaces Mole's 184+ per-item `pgrep` / `ps` subprocesses with O(N) in-memory queries.
public struct CleanProcessSnapshot: Sendable, Equatable {
    public let entries: [CleanProcessEntry]
    public let runningBundleIdentifiers: Set<String>
    public let runningPIDs: Set<Int32>
    /// True only when the current process can conclusively inspect open file handles across all users
    /// (mirrors `_mole_complete_lsof_mode` in `vendor/mole-runtime/lib/core/file_ops.sh:706-768`).
    /// Unprivileged users set this to `false` so Container/SQLite/Firmware paths fail closed just like Mole 1.75.0.
    public let hasCompleteOpenHandleVisibility: Bool
    /// Optional injectable override for booted iOS/visionOS Simulator state (for deterministic tests).
    public let hasBootedSimulatorOverride: Bool?

    private let exactProcessNames: Set<String>
    private let exactProcessNamesLower: Set<String>

    public init(
        entries: [CleanProcessEntry],
        runningBundleIdentifiers: Set<String> = [],
        hasCompleteOpenHandleVisibility: Bool = false,
        hasBootedSimulatorOverride: Bool? = nil
    ) {
        self.entries = entries
        var bundleIDs = Set(runningBundleIdentifiers.map { $0.lowercased() })
        var pids = Set<Int32>()
        var exactNames = Set<String>()
        var exactNamesLower = Set<String>()
        for entry in entries {
            pids.insert(entry.pid)
            if !entry.processName.isEmpty {
                exactNames.insert(entry.processName)
                exactNamesLower.insert(entry.processName.lowercased())
            }
            if !entry.executablePath.isEmpty {
                let base = (entry.executablePath as NSString).lastPathComponent
                if !base.isEmpty {
                    exactNames.insert(base)
                    exactNamesLower.insert(base.lowercased())
                }
            }
            if let bid = entry.bundleIdentifier, !bid.isEmpty {
                bundleIDs.insert(bid.lowercased())
            }
        }
        self.runningBundleIdentifiers = bundleIDs
        self.runningPIDs = pids
        self.exactProcessNames = exactNames
        self.exactProcessNamesLower = exactNamesLower
        self.hasCompleteOpenHandleVisibility = hasCompleteOpenHandleVisibility
        self.hasBootedSimulatorOverride = hasBootedSimulatorOverride
    }

    // MARK: - Process Queries (mirroring Mole's `pgrep -x`, `pgrep -f`, and `file_ops.sh`)

    /// Replaces `pgrep -x <name>` (case-sensitive exact process/binary name match).
    public func isExactProcessRunning(_ names: [String]) -> Bool {
        for name in names where exactProcessNames.contains(name) {
            return true
        }
        return false
    }

    /// Replaces `pgrep -f <substring>` for literal substring patterns.
    public func matchesCommandLineSubstring(_ substring: String, caseInsensitive: Bool = false) -> Bool {
        if caseInsensitive {
            let needle = Array(substring.lowercased().utf8)
            return entries.contains {
                Self.containsUTF8Bytes(needle, in: $0.commandLineLowerUTF8)
                    || Self.containsUTF8Bytes(needle, in: $0.executablePathLowerUTF8)
            }
        }
        let needle = Array(substring.utf8)
        return entries.contains { entry in
            entry.commandLine.utf8.withContiguousStorageIfAvailable { buf in
                Self.memmemFound(needle: needle, in: buf)
            } ?? entry.commandLine.contains(substring)
            || entry.executablePath.utf8.withContiguousStorageIfAvailable { buf in
                Self.memmemFound(needle: needle, in: buf)
            } ?? entry.executablePath.contains(substring)
        }
    }

    /// Replaces `pgrep -f <regex>` for regular expression command-line patterns.
    public func matchesCommandLineRegex(_ pattern: String, caseInsensitive: Bool = false) -> Bool {
        let options: NSRegularExpression.Options = caseInsensitive ? [.caseInsensitive] : []
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return true // fail closed on invalid regex
        }
        for entry in entries {
            let cmd = entry.commandLine
            let range = NSRange(cmd.startIndex..<cmd.endIndex, in: cmd)
            if regex.firstMatch(in: cmd, options: [], range: range) != nil {
                return true
            }
            let exe = entry.executablePath
            if !exe.isEmpty && exe != cmd {
                let exeRange = NSRange(exe.startIndex..<exe.endIndex, in: exe)
                if regex.firstMatch(in: exe, options: [], range: exeRange) != nil {
                    return true
                }
            }
        }
        return false
    }

    /// Mirrors `_mole_named_app_cache_running` (`vendor/mole-runtime/lib/core/base.sh:1967-1970`):
    /// `mole_pgrep_any -x "$owner" -f "/${owner}[.]app/"`
    public func isNamedAppRunning(_ owner: String) -> Bool {
        if exactProcessNames.contains(owner) {
            return true
        }
        let appMarker = "/\(owner).app/"
        return matchesCommandLineSubstring(appMarker)
    }

    /// Mirrors `xcode_build_tooling_process_state` (`vendor/mole-runtime/lib/core/app_protection.sh:62-65`).
    public var isXcodeBuildToolingRunning: Bool {
        isExactProcessRunning(["Xcode", "xcodebuild", "xctest", "XCTRunner", "XCBBuildService", "swift-frontend"])
    }

    /// Mirrors `_coresimulator_cache_process_running` (`vendor/mole-runtime/lib/clean/dev.sh:1983-2011`).
    public var isCoreSimulatorProcessRunning: Bool {
        isExactProcessRunning(["Xcode", "Simulator", "xcodebuild", "xctest", "XCTRunner", "simctl"])
    }

    /// Mirrors `clang_module_cache_process_state` (`vendor/mole-runtime/lib/clean/dev.sh:903-913`).
    public var isClangToolingRunning: Bool {
        isXcodeBuildToolingRunning
            || isExactProcessRunning(["clang", "clangd", "swiftc", "sourcekit-lsp", "SourceKitService"])
    }

    /// Mirrors `rust_build_process_state` (`vendor/mole-runtime/lib/clean/dev.sh:1327-1334`).
    public var isRustBuildRunning: Bool {
        isExactProcessRunning(["cargo", "rustc", "rustdoc", "clippy-driver", "cargo-nextest"])
    }

    /// Mirrors `bun_process_state` (`vendor/mole-runtime/lib/clean/dev.sh:185-188`).
    public var isBunRunning: Bool {
        isExactProcessRunning(["bun", "bunx"])
    }

    /// Mirrors `gradle_daemon_running` (`vendor/mole-runtime/lib/clean/dev.sh:449-453`).
    public var isGradleDaemonRunning: Bool {
        matchesCommandLineSubstring("org.gradle.launcher.daemon")
            || matchesCommandLineSubstring("GradleDaemon")
    }

    /// Mirrors `is_google_chrome_running` (`vendor/mole-runtime/lib/clean/user.sh:850-855`).
    public var isGoogleChromeRunning: Bool {
        isExactProcessRunning(["Google Chrome", "Google Chrome Helper"])
            || matchesCommandLineSubstring("/Google Chrome.app/")
    }

    /// Mirrors `feishu_or_lark_running` (`vendor/mole-runtime/lib/clean/app_caches.sh:696-701`).
    public var isFeishuOrLarkRunning: Bool {
        isExactProcessRunning(["Feishu", "Lark"])
            || matchesCommandLineSubstring("/Feishu.app/")
            || matchesCommandLineSubstring("/Lark.app/")
    }

    /// Mirrors `t3code_desktop_process_state` (`vendor/mole-runtime/lib/clean/dev.sh:6044-6046`).
    public var isT3CodeRunning: Bool {
        matchesCommandLineRegex("/T3 Code[^/]*\\.app/")
    }

    /// Mirrors `app_support_dir_in_use` (`vendor/mole-runtime/lib/core/file_ops.sh:910-921`):
    /// checks `<dir>/SingletonLock` symlink `<host>-<pid>` against live processes.
    public func isSingletonLockInUse(at directory: String) -> Bool {
        let lockPath = (directory as NSString).appendingPathComponent("SingletonLock")
        var st = Darwin.stat()
        guard Darwin.lstat(lockPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFLNK else {
            return false
        }
        var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let len = Darwin.readlink(lockPath, &buf, Int(PATH_MAX))
        guard len > 0 else {
            return true // unreadable lock fails closed (`file_ops.sh:914`)
        }
        let target = String(decoding: buf.prefix(len).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard let dashIdx = target.lastIndex(of: "-") else {
            return true
        }
        let pidStr = String(target[target.index(after: dashIdx)...])
        guard let pid = Int32(pidStr), pid > 0 else {
            return true
        }
        if runningPIDs.contains(pid) {
            return true
        }
        // Fallback live-process check for PIDs not captured in snapshot (e.g. another user).
        if Darwin.kill(pid, 0) == 0 || errno == EPERM {
            return true
        }
        return false
    }

    /// Mirrors `_mole_user_cache_owner_process_state` (`vendor/mole-runtime/lib/core/file_ops.sh:459-540`).
    /// Returns `true` if a running process appears to own reverse-DNS cache identifier `owner`.
    public func isReverseDNSCacheOwnerRunning(
        _ owner: String,
        bundleIDForAppPath: (String) -> String? = LiveCleanProcessSnapshotProvider.bundleIDForAppBundle
    ) -> Bool {
        guard !owner.isEmpty else { return true }
        let ownerLower = owner.lowercased()

        // Fast check: NSWorkspace running bundle IDs (exact match).
        if runningBundleIdentifiers.contains(ownerLower) {
            return true
        }

        // Shape 1: full reverse-DNS id appears as a case-insensitive substring in any process line.
        let ownerUTF8 = Array(ownerLower.utf8)
        for entry in entries {
            if Self.containsUTF8Bytes(ownerUTF8, in: entry.combinedLowerUTF8) {
                return true
            }
        }

        // Shape 2 (`file_ops.sh:485-536`): last DNS label >= 4 chars as a delimited token
        // AND another non-"com" label >= 4 chars on the same line, excluding lines owned by another app bundle.
        let parts = owner.split(separator: ".").map(String.init)
        guard parts.count >= 2, let leaf = parts.last, leaf.count >= 4 else {
            return false
        }
        let corroborators = parts.dropLast().filter { comp in
            comp.count >= 4 && comp.lowercased() != "com"
        }
        guard !corroborators.isEmpty else {
            return false
        }

        let leafLower = leaf.lowercased()
        let leafUTF8 = Array(leafLower.utf8)
        let corroboratorsUTF8 = corroborators.map { Array($0.lowercased().utf8) }

        for entry in entries {
            let hay = entry.combinedLowerUTF8
            guard Self.containsDelimitedUTF8Token(leafUTF8, in: hay) else { continue }
            guard corroboratorsUTF8.contains(where: { Self.containsDelimitedUTF8Token($0, in: hay) }) else {
                continue
            }
            if processEntryBelongsToOtherApp(
                entry,
                ownerLower: ownerLower,
                leafLower: leafLower,
                bundleIDForAppPath: bundleIDForAppPath
            ) {
                continue
            }
            return true
        }

        return false
    }

    /// Mirrors `_mole_process_line_belongs_to_other_app` (`vendor/mole-runtime/lib/core/file_ops.sh:582-634`).
    private func processEntryBelongsToOtherApp(
        _ entry: CleanProcessEntry,
        ownerLower: String,
        leafLower: String,
        bundleIDForAppPath: (String) -> String?
    ) -> Bool {
        let exe = entry.executablePath
        guard exe.hasPrefix("/Applications/") || exe.contains("/Applications/") else {
            return false
        }
        // Extract enclosing `.app` bundle path.
        guard let appRange = exe.range(of: ".app/") else {
            return false
        }
        let appBundlePath = String(exe[..<appRange.upperBound].dropLast())
        let bundleID: String
        if let known = entry.bundleIdentifier, !known.isEmpty {
            bundleID = known.lowercased()
        } else if let resolved = bundleIDForAppPath(appBundlePath), !resolved.isEmpty {
            bundleID = resolved.lowercased()
        } else {
            return false // unreadable bundle ID -> fail closed (may belong to owner)
        }

        if bundleID == ownerLower
            || bundleID.hasPrefix(ownerLower + ".")
            || ownerLower.hasPrefix(bundleID + ".")
        {
            return false
        }
        let exeBase = (exe as NSString).lastPathComponent.lowercased()
        if exeBase == leafLower {
            return false
        }
        if entry.commandLine.lowercased().contains("/" + leafLower + " ")
            || entry.commandLine.lowercased().hasSuffix("/" + leafLower)
        {
            return false
        }
        return true
    }

    private static func memmemFound(needle: [UInt8], in haystack: UnsafeBufferPointer<UInt8>) -> Bool {
        guard !needle.isEmpty, let hayBase = haystack.baseAddress, haystack.count >= needle.count else {
            return false
        }
        return needle.withUnsafeBufferPointer { nBuf in
            guard let nBase = nBuf.baseAddress else { return false }
            return Darwin.memmem(hayBase, haystack.count, nBase, needle.count) != nil
        }
    }

    private static func containsUTF8Bytes(_ needle: [UInt8], in haystack: [UInt8]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        return haystack.withUnsafeBufferPointer { hBuf in
            memmemFound(needle: needle, in: hBuf)
        }
    }

    @inline(__always)
    private static func isASCIIAlphaNumByte(_ b: UInt8) -> Bool {
        (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122)
    }

    private static func containsDelimitedUTF8Token(_ needle: [UInt8], in haystack: [UInt8]) -> Bool {
        let nLen = needle.count
        let hLen = haystack.count
        guard nLen > 0, hLen >= nLen else { return false }
        return haystack.withUnsafeBufferPointer { hBuf in
            guard let hBase = hBuf.baseAddress else { return false }
            return needle.withUnsafeBufferPointer { nBuf in
                guard let nBase = nBuf.baseAddress else { return false }
                var offset = 0
                while offset + nLen <= hLen {
                    guard let found = Darwin.memmem(hBase.advanced(by: offset), hLen - offset, nBase, nLen) else {
                        return false
                    }
                    let matchOffset = hBase.distance(to: found.assumingMemoryBound(to: UInt8.self))
                    let leftOK = matchOffset == 0 || !isASCIIAlphaNumByte(hBase[matchOffset - 1])
                    let rightIdx = matchOffset + nLen
                    let rightOK = rightIdx >= hLen || !isASCIIAlphaNumByte(hBase[rightIdx])
                    if leftOK && rightOK {
                        return true
                    }
                    offset = matchOffset + 1
                }
                return false
            }
        }
    }
}

private extension Character {
    var isASCIIAlphaNumeric: Bool {
        guard let ascii = asciiValue else { return false }
        return (ascii >= 48 && ascii <= 57) // 0-9
            || (ascii >= 65 && ascii <= 90) // A-Z
            || (ascii >= 97 && ascii <= 122) // a-z
    }
}

// MARK: - Process Snapshot Provider Protocol & Live Implementation

public protocol CleanProcessSnapshotProviding: Sendable {
    func captureSnapshot() -> CleanProcessSnapshot
}

public struct StaticCleanProcessSnapshotProvider: CleanProcessSnapshotProviding {
    public let snapshot: CleanProcessSnapshot

    public init(snapshot: CleanProcessSnapshot) {
        self.snapshot = snapshot
    }

    public func captureSnapshot() -> CleanProcessSnapshot {
        snapshot
    }
}

/// Captures a one-shot process table natively using Darwin `proc_listallpids` + `proc_pidpath`
/// + `sysctl(KERN_PROCARGS2)` + `NSWorkspace.shared.runningApplications` (0 subprocesses, ~10 ms).
public struct LiveCleanProcessSnapshotProvider: CleanProcessSnapshotProviding {
    public init() {}

    public func captureSnapshot() -> CleanProcessSnapshot {
        let selfPID = getpid()

        // 1. Collect NSWorkspace running applications (gives bundle IDs + executable URLs).
        var workspaceBundleByPID: [Int32: String] = [:]
        var workspaceExeByPID: [Int32: String] = [:]
        var runningBundleIDs = Set<String>()
        for app in NSWorkspace.shared.runningApplications {
            let pid = app.processIdentifier
            if let bid = app.bundleIdentifier, !bid.isEmpty {
                let lower = bid.lowercased()
                runningBundleIDs.insert(lower)
                workspaceBundleByPID[pid] = bid
            }
            if let exePath = app.executableURL?.path, !exePath.isEmpty {
                workspaceExeByPID[pid] = exePath
            }
        }

        // 2. Enumerate all PIDs via `proc_listallpids` (Darwin libproc).
        // NOTE: Unlike `proc_listpids` (which returns byte count), `proc_listallpids`
        // returns the NUMBER OF PIDS directly.
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else {
            return CleanProcessSnapshot(
                entries: [],
                runningBundleIdentifiers: runningBundleIDs,
                hasCompleteOpenHandleVisibility: geteuid() == 0
            )
        }
        let pidCapacity = Int(estimatedCount) + 256
        var pids = [pid_t](repeating: 0, count: pidCapacity)
        let actualCount = proc_listallpids(&pids, Int32(pidCapacity * MemoryLayout<pid_t>.stride))
        let pidCount = actualCount > 0 ? min(Int(actualCount), pidCapacity) : 0

        // First pass: build ppid map so we can exclude self, ancestors, and descendants
        // (mirrors `_mole_load_process_table` `vendor/mole-runtime/lib/core/file_ops.sh:391-405`).
        var ppidByPID: [Int32: Int32] = [:]
        var nameByPID: [Int32: String] = [:]
        ppidByPID.reserveCapacity(pidCount)
        for i in 0..<pidCount {
            let pid = pids[i]
            guard pid > 0 else { continue }
            var bsdInfo = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            if proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &bsdInfo, size) == size {
                ppidByPID[pid] = Int32(bsdInfo.pbsi_ppid)
                let comm = withUnsafePointer(to: bsdInfo.pbsi_comm) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXCOMLEN)) { cStr in
                        String(cString: cStr)
                    }
                }
                nameByPID[pid] = comm
            }
        }

        var excludedPIDs = Set<Int32>()
        var cursor: Int32? = selfPID
        var guardDepth = 0
        while let p = cursor, p > 1, !excludedPIDs.contains(p), guardDepth < 64 {
            excludedPIDs.insert(p)
            cursor = ppidByPID[p]
            guardDepth += 1
        }
        // Exclude descendants of selfPID too.
        for pid in ppidByPID.keys {
            var cur = pid
            var depth = 0
            while cur > 1 && depth < 64 {
                if cur == selfPID {
                    excludedPIDs.insert(pid)
                    break
                }
                guard let next = ppidByPID[cur], next != cur else { break }
                cur = next
                depth += 1
            }
        }

        let ignoredBaseNames: Set<String> = ["du", "find", "mdfind", "ps", "grep", "stat", "ls", "rm"]
        var entries: [CleanProcessEntry] = []
        entries.reserveCapacity(pidCount)

        var pathBuf = [CChar](repeating: 0, count: 4096) // PROC_PIDPATHINFO_MAXSIZE
        for i in 0..<pidCount {
            let pid = pids[i]
            guard pid > 0, !excludedPIDs.contains(pid) else { continue }

            let exePath: String
            let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
            if pathLen > 0 {
                exePath = String(decoding: pathBuf.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            } else {
                exePath = workspaceExeByPID[pid] ?? ""
            }

            let procName: String
            if !exePath.isEmpty {
                procName = (exePath as NSString).lastPathComponent
            } else {
                procName = nameByPID[pid] ?? ""
            }
            if ignoredBaseNames.contains(procName) { continue }

            let cmdLine = Self.readProcessCommandLine(pid: pid) ?? (exePath.isEmpty ? procName : exePath)
            let lowerCmd = cmdLine.lowercased()
            if lowerCmd.contains("com.tw93.mole") { continue }

            entries.append(
                CleanProcessEntry(
                    pid: pid,
                    ppid: ppidByPID[pid] ?? 0,
                    processName: procName,
                    executablePath: exePath,
                    commandLine: cmdLine,
                    bundleIdentifier: workspaceBundleByPID[pid]
                )
            )
        }

        return CleanProcessSnapshot(
            entries: entries,
            runningBundleIdentifiers: runningBundleIDs,
            hasCompleteOpenHandleVisibility: geteuid() == 0
        )
    }

    /// Reads `argv` for `pid` via `sysctl([CTL_KERN, KERN_PROCARGS2, pid])`.
    /// Returns `nil` when inaccessible (e.g. another user's root daemon without privilege),
    /// in which case callers fall back to `executablePath` / `processName`.
    private static func readProcessCommandLine(pid: Int32) -> String? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: Int = 0
        guard Darwin.sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else {
            return nil
        }
        let cappedSize = min(size, 65_536)
        var buffer = [UInt8](repeating: 0, count: cappedSize)
        var actualSize = cappedSize
        guard Darwin.sysctl(&mib, 3, &buffer, &actualSize, nil, 0) == 0,
              actualSize > MemoryLayout<Int32>.size
        else {
            return nil
        }

        let argc = buffer.withUnsafeBytes { raw in
            raw.loadUnaligned(as: Int32.self)
        }
        guard argc > 0, argc < 4096 else { return nil }

        // Layout of KERN_PROCARGS2: [int32 argc][exec_path\0][NUL padding...][argv[0]\0][argv[1]\0]...
        var cursor = MemoryLayout<Int32>.size
        // Skip exec_path
        while cursor < actualSize && buffer[cursor] != 0 {
            cursor += 1
        }
        // Skip trailing NUL padding
        while cursor < actualSize && buffer[cursor] == 0 {
            cursor += 1
        }

        var args: [String] = []
        args.reserveCapacity(min(Int(argc), 32))
        var remaining = Int(argc)
        while cursor < actualSize && remaining > 0 {
            let start = cursor
            while cursor < actualSize && buffer[cursor] != 0 {
                cursor += 1
            }
            if cursor > start {
                let s = String(decoding: buffer[start..<cursor], as: UTF8.self)
                args.append(s)
            }
            cursor += 1
            remaining -= 1
            if args.count >= 64 { break }
        }

        guard !args.isEmpty else { return nil }
        return args.joined(separator: " ")
    }

    public static func bundleIDForAppBundle(_ appPath: String) -> String? {
        let plistPath = (appPath as NSString).appendingPathComponent("Contents/Info.plist")
        guard let dict = NSDictionary(contentsOfFile: plistPath),
              let bid = dict["CFBundleIdentifier"] as? String,
              !bid.isEmpty
        else {
            return nil
        }
        return bid
    }
}
