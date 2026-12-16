import CryptoKit
import Darwin
import Foundation

// MARK: - Versioned Preview Cache Entry

public struct CleanPreviewCacheEntry: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let scannedAt: Date
    public let moleRuntimeVersion: String
    public let whitelistHash: String
    public let homeDirectory: String
    public let snapshot: CleanSnapshot

    public init(
        schemaVersion: Int = CleanPreviewCacheStore.currentSchemaVersion,
        scannedAt: Date,
        moleRuntimeVersion: String,
        whitelistHash: String,
        homeDirectory: String,
        snapshot: CleanSnapshot
    ) {
        self.schemaVersion = schemaVersion
        self.scannedAt = scannedAt
        self.moleRuntimeVersion = moleRuntimeVersion
        self.whitelistHash = whitelistHash
        self.homeDirectory = homeDirectory
        self.snapshot = snapshot
    }
}

public enum CleanPreviewCacheLoadResult: Sendable, Equatable {
    case hit(CleanPreviewCacheEntry)
    case miss
    case invalidated(reason: String)
}

// MARK: - Clean Preview Cache Store (Application Support/MoleGUI)

/// Persists the last completed fast clean preview snapshot in `~/Library/Application Support/MoleGUI`
/// using a versioned JSON envelope validated against Mole runtime version, user whitelist hash,
/// and home directory. Cached snapshots are ALWAYS presented as stale and non-executable until
/// refreshed and verified.
public struct CleanPreviewCacheStore: Sendable {
    public static let currentSchemaVersion: Int = 1
    public static let missingWhitelistFingerprint = "missing"

    public let cacheFileURL: URL

    public init(cacheFileURL: URL? = nil) {
        self.cacheFileURL = cacheFileURL ?? Self.defaultCacheURL()
    }

    public static func defaultCacheURL(homeDirectory: String = NSHomeDirectory()) -> URL {
        if let overridePath = ProcessInfo.processInfo.environment["MOLEGUI_CLEAN_CACHE_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !overridePath.isEmpty {
            let norm = CleanPathValidator.standardizeAbsolute(overridePath) ?? overridePath
            let scratchPrefix = (CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory) + "/Scratch/"
            let tmpPrefix = CleanPathValidator.standardizeAbsolute(NSTemporaryDirectory()) ?? "/tmp"
            if norm.hasPrefix(scratchPrefix) || norm.hasPrefix(tmpPrefix) || norm.hasPrefix("/tmp/") || norm.hasPrefix("/private/tmp/") {
                return URL(fileURLWithPath: norm)
            }
        }
        let normHome = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory
        return URL(fileURLWithPath: normHome, isDirectory: true)
            .appendingPathComponent("Library/Application Support/MoleGUI", isDirectory: true)
            .appendingPathComponent("clean-preview-cache-v1.json")
    }

    /// Computes a deterministic SHA-256 fingerprint for `~/.config/mole/whitelist`.
    /// - Returns `"missing"` when the file genuinely does not exist (`ENOENT`).
    /// - Returns `"sha256:<hex>"` when readable.
    /// - Returns `nil` when the file exists (including broken symlink or directory) but cannot be read (fail-closed).
    public static func whitelistFingerprint(at whitelistURL: URL) -> String? {
        var st = Darwin.stat()
        if Darwin.lstat(whitelistURL.path, &st) != 0 {
            if errno == ENOENT {
                return missingWhitelistFingerprint
            }
            return nil
        }
        guard let data = try? Data(contentsOf: whitelistURL) else {
            return nil
        }
        let digest = SHA256.hash(data: data)
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "sha256:\(hex)"
    }

    /// Loads the persisted snapshot ONLY if schema version, Mole runtime version, whitelist fingerprint,
    /// and home directory all match. Invalidated or corrupt caches are removed automatically.
    public func loadIfValid(
        expectedRuntimeVersion: String,
        expectedWhitelistHash: String?,
        expectedHomeDirectory: String
    ) -> CleanPreviewCacheLoadResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: cacheFileURL.path) else {
            return .miss
        }
        guard let expectedWhitelistHash else {
            clear()
            return .invalidated(reason: "白名单不可读，已失效缓存")
        }
        guard let data = try? Data(contentsOf: cacheFileURL) else {
            clear()
            return .invalidated(reason: "缓存文件不可读")
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let entry = try? decoder.decode(CleanPreviewCacheEntry.self, from: data) else {
            clear()
            return .invalidated(reason: "缓存格式损坏或不兼容")
        }

        if entry.schemaVersion != Self.currentSchemaVersion {
            clear()
            return .invalidated(reason: "缓存格式版本已升级（v\(entry.schemaVersion) -> v\(Self.currentSchemaVersion)）")
        }
        if entry.moleRuntimeVersion != expectedRuntimeVersion {
            clear()
            return .invalidated(reason: "Mole 运行时版本已变更（\(entry.moleRuntimeVersion) -> \(expectedRuntimeVersion)）")
        }
        if entry.whitelistHash != expectedWhitelistHash {
            clear()
            return .invalidated(reason: "Mole 白名单已变更")
        }
        let normExpectedHome = CleanPathValidator.standardizeAbsolute(expectedHomeDirectory) ?? expectedHomeDirectory
        let normCachedHome = CleanPathValidator.standardizeAbsolute(entry.homeDirectory) ?? entry.homeDirectory
        if normCachedHome != normExpectedHome {
            clear()
            return .invalidated(reason: "用户主目录不匹配")
        }
        if entry.snapshot.isEmpty {
            return .miss
        }
        return .hit(entry)
    }

    /// Atomically persists a completed fast-scan snapshot with its version & whitelist metadata.
    public func save(
        snapshot: CleanSnapshot,
        moleRuntimeVersion: String,
        whitelistHash: String,
        homeDirectory: String
    ) throws {
        let dir = cacheFileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let normHome = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory
        let entry = CleanPreviewCacheEntry(
            schemaVersion: Self.currentSchemaVersion,
            scannedAt: snapshot.scannedAt,
            moleRuntimeVersion: moleRuntimeVersion,
            whitelistHash: whitelistHash,
            homeDirectory: normHome,
            snapshot: snapshot
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(entry)
        try data.write(to: cacheFileURL, options: .atomic)
    }

    public func clear() {
        try? FileManager.default.removeItem(at: cacheFileURL)
    }
}
