import Darwin
import Foundation

/// Authorization state for macOS Full Disk Access (完全磁盘访问权限).
public enum FullDiskAccessStatus: String, Sendable, Equatable, CaseIterable {
    case granted
    case denied
    case unknown
}

/// Low-level result of probing a single TCC-protected candidate file (read-only).
public enum FullDiskAccessProbeResult: Sendable, Equatable {
    case readable
    case permissionDenied(Int32)
    case notFound
    case otherError(Int32)
}

/// Detailed diagnostic outcome of a read-only Full Disk Access probe.
public struct FullDiskAccessProbeReport: Sendable, Equatable {
    public let status: FullDiskAccessStatus
    public let matchedCandidatePath: String?
    public let probeResult: FullDiskAccessProbeResult?

    public init(
        status: FullDiskAccessStatus,
        matchedCandidatePath: String?,
        probeResult: FullDiskAccessProbeResult?
    ) {
        self.status = status
        self.matchedCandidatePath = matchedCandidatePath
        self.probeResult = probeResult
    }
}

/// Outcome of a child-process FDA inheritance probe (spawned via `ProcessGroupExecutor`, same as `LiveMoleRunner`).
public struct ChildProcessFDAProbeReport: Sendable, Equatable {
    public let status: FullDiskAccessStatus
    public let exitCode: Int32?
    public let matchedCandidatePath: String?

    public init(status: FullDiskAccessStatus, exitCode: Int32?, matchedCandidatePath: String?) {
        self.status = status
        self.exitCode = exitCode
        self.matchedCandidatePath = matchedCandidatePath
    }
}

public protocol FullDiskAccessChecking: Sendable {
    func status() -> FullDiskAccessStatus
}

/// Pure, side-effect-free Full Disk Access checker.
///
/// macOS provides no public API to query or request Full Disk Access.
/// This checker performs a strictly read-only probe (`open(O_RDONLY)` + read 1 byte + `close`)
/// against well-known TCC-protected files in priority order. It never writes anything,
/// never prints anything, and never touches `/Volumes` or `~/.Trash`.
public struct FullDiskAccessChecker: FullDiskAccessChecking, Sendable {
    public typealias ProbeClosure = @Sendable (String) -> FullDiskAccessProbeResult

    public let candidates: [String]
    private let probe: ProbeClosure

    /// Default TCC-protected probe candidates in priority order.
    public static func defaultCandidates(homeDirectory: String = NSHomeDirectory()) -> [String] {
        let trimmedHome = homeDirectory.hasSuffix("/") && homeDirectory.count > 1
            ? String(homeDirectory.dropLast())
            : homeDirectory
        return [
            "\(trimmedHome)/Library/Application Support/com.apple.TCC/TCC.db",
            "\(trimmedHome)/Library/Safari/Bookmarks.plist",
            "/Library/Application Support/com.apple.TCC/TCC.db",
        ]
    }

    public init(
        candidates: [String] = FullDiskAccessChecker.defaultCandidates(),
        probe: @escaping ProbeClosure = FullDiskAccessChecker.posixReadOneByteProbe(path:)
    ) {
        self.candidates = candidates
        self.probe = probe
    }

    /// Returns the detected Full Disk Access status:
    /// - `EPERM` / `EACCES` ⇒ `.denied`
    /// - successful `open(O_RDONLY)` + 1-byte `read` ⇒ `.granted`
    /// - `ENOENT` ⇒ try next candidate
    /// - all candidates missing (or non-permission error) ⇒ `.unknown` (treat as non-prompting)
    public func status() -> FullDiskAccessStatus {
        probeReport().status
    }

    /// Returns the full probe outcome including which candidate determined the result.
    public func probeReport() -> FullDiskAccessProbeReport {
        for path in candidates {
            let result = probe(path)
            switch result {
            case .readable:
                return FullDiskAccessProbeReport(
                    status: .granted,
                    matchedCandidatePath: path,
                    probeResult: result
                )
            case .permissionDenied:
                return FullDiskAccessProbeReport(
                    status: .denied,
                    matchedCandidatePath: path,
                    probeResult: result
                )
            case .notFound, .otherError:
                continue
            }
        }
        return FullDiskAccessProbeReport(
            status: .unknown,
            matchedCandidatePath: nil,
            probeResult: nil
        )
    }

    /// Default read-only POSIX probe: `open(path, O_RDONLY)` + `read` 1 byte + `close`.
    public static func posixReadOneByteProbe(path: String) -> FullDiskAccessProbeResult {
        let fd = Darwin.open(path, O_RDONLY)
        if fd < 0 {
            let err = errno
            if err == EPERM || err == EACCES {
                return .permissionDenied(err)
            }
            if err == ENOENT || err == ENOTDIR {
                return .notFound
            }
            return .otherError(err)
        }
        defer { _ = Darwin.close(fd) }

        var byte: UInt8 = 0
        while true {
            let n = Darwin.read(fd, &byte, 1)
            if n >= 0 {
                return .readable
            }
            let err = errno
            if err == EINTR {
                continue
            }
            if err == EPERM || err == EACCES {
                return .permissionDenied(err)
            }
            if err == ENOENT {
                return .notFound
            }
            return .otherError(err)
        }
    }

    /// Runs a strictly read-only 1-byte probe in a child process (`/usr/bin/head -c 1 <candidate>`)
    /// through `ProcessGroupExecutor.run` (the exact spawn path used by `LiveMoleRunner`),
    /// allowing DEBUG verification that child processes inherit the app's FDA attribution.
    public static func probeViaChildProcess(
        candidates: [String] = FullDiskAccessChecker.defaultCandidates(),
        headExecutablePath: String = "/usr/bin/head"
    ) async -> ChildProcessFDAProbeReport {
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        env["LANG"] = "C"

        for path in candidates {
            do {
                let res = try await ProcessGroupExecutor.run(
                    executablePath: headExecutablePath,
                    arguments: ["-c", "1", path],
                    environment: env,
                    onOutput: nil
                )
                if res.exitCode == 0 {
                    return ChildProcessFDAProbeReport(
                        status: .granted,
                        exitCode: res.exitCode,
                        matchedCandidatePath: path
                    )
                }
                let errLower = res.stderr.lowercased()
                if errLower.contains("operation not permitted") || errLower.contains("permission denied") {
                    return ChildProcessFDAProbeReport(
                        status: .denied,
                        exitCode: res.exitCode,
                        matchedCandidatePath: path
                    )
                }
                if errLower.contains("no such file or directory") {
                    continue
                }
            } catch {
                continue
            }
        }

        return ChildProcessFDAProbeReport(
            status: .unknown,
            exitCode: nil,
            matchedCandidatePath: nil
        )
    }
}

/// Centralized, testable URL fallback list for opening macOS System Settings → Full Disk Access.
public enum FullDiskAccessSettingsTargets: Sendable {
    public static let settingsPaneURLStrings: [String] = [
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
        "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
    ]

    public static let systemSettingsAppPaths: [String] = [
        "/System/Applications/System Settings.app",
        "/System/Applications/System Preferences.app",
    ]

    public static var settingsPaneURLs: [URL] {
        settingsPaneURLStrings.compactMap(URL.init(string:))
    }

    public static var fallbackAppURLs: [URL] {
        systemSettingsAppPaths.map { URL(fileURLWithPath: $0) }
    }

    /// Ordered open targets: primary Privacy_AllFiles URL, modern extension fallback URL,
    /// then System Settings / System Preferences app bundle itself.
    public static var allCandidateURLs: [URL] {
        settingsPaneURLs + fallbackAppURLs
    }

    /// Tries each candidate URL in order and returns the first URL accepted by `openURL`, or `nil`.
    @discardableResult
    public static func open(
        candidates: [URL] = allCandidateURLs,
        openURL: (URL) -> Bool
    ) -> URL? {
        for url in candidates {
            if openURL(url) {
                return url
            }
        }
        return nil
    }
}
