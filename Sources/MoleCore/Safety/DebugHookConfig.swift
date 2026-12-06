import Foundation

/// Named constants and pure validation helpers for DEBUG preview/verification hooks.
/// Actual flag parsing in `LaunchOptions` is compiled out of Release builds via `#if DEBUG`.
public enum DebugHookConfig: Sendable {
    /// Default wait budget for `-MoleGUIShowConfirm` to wait for a real `mo clean --dry-run`
    /// scan to complete (`cleanStore.isScanning == false`) without ever opening a partial sheet.
    public static let defaultConfirmTimeoutSeconds: TimeInterval = 900.0

    /// Parses `-MoleGUIConfirmTimeout <seconds>` from a launch argument array,
    /// falling back to `defaultConfirmTimeoutSeconds` (900s) when absent or invalid.
    public static func parseConfirmTimeout(arguments: [String]) -> TimeInterval {
        var idx = 0
        while idx < arguments.count {
            if arguments[idx] == "-MoleGUIConfirmTimeout", idx + 1 < arguments.count {
                if let parsed = Double(arguments[idx + 1]), parsed.isFinite, parsed >= 1.0 {
                    return parsed
                }
            }
            idx += 1
        }
        return defaultConfirmTimeoutSeconds
    }

    /// Parses `-MoleGUICleanProgressDelayMS <ms>` from a launch argument array (DEBUG-only visual throttle).
    /// Returns 0 when absent or invalid; clamped to `0...5000`.
    public static func parseCleanProgressDelayMS(arguments: [String]) -> Int {
        var idx = 0
        while idx < arguments.count {
            if arguments[idx] == "-MoleGUICleanProgressDelayMS", idx + 1 < arguments.count {
                if let parsed = Int(arguments[idx + 1]), parsed > 0 {
                    return min(5000, parsed)
                }
            }
            idx += 1
        }
        return 0
    }

    /// Returns true if a fixture directory or filename carries an explicit MoleGUI fixture safety marker.
    public static func hasFixtureSafetyMarker(_ name: String) -> Bool {
        name.contains("molegui-clean-fixture")
            || name.contains("molegui-clean-test")
            || name.contains("MoleGUI-p5-fixtures")
            || name.contains("MoleGUI-p6-fixtures")
            || name.contains("molegui-p8-fixture")
            || name.contains("molegui-p10-fixture")
            || name.contains("molegui-p12-fixture")
            || name.contains("molegui-p13-fixture")
            || name.contains("molegui-p14-fixture")
    }

    /// Validates `-MoleGUISmartDeleteExtraWatchDir <dir>`:
    /// Accepted ONLY when the standardized path is strictly inside `<home>/Scratch/`.
    public static func validatedExtraWatchDirectory(
        _ rawPath: String?,
        homeDirectory: String = NSHomeDirectory()
    ) -> String? {
        guard let rawPath, !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        if rawPath.split(separator: "/").contains("..") {
            return nil
        }
        let normHome = UninstallPathAllowlist.normalize(homeDirectory)
        let scratchRoot = UninstallPathAllowlist.normalize((normHome as NSString).appendingPathComponent("Scratch"))
        let normalized = UninstallPathAllowlist.normalize(rawPath)
        guard normalized.hasPrefix(scratchRoot + "/") else {
            return nil
        }
        return normalized
    }

    /// Guard for `-MoleGUIDebugAutoConfirmDummy`:
    /// Returns `true` ONLY when `paths` is non-empty and EVERY single path is either under
    /// `<home>/Scratch/MoleGUI-p5-fixtures/` / `<home>/Scratch/MoleGUI-p6-fixtures/` / `<home>/Scratch/molegui-p10-fixture/`
    /// OR its basename/bundle identifier explicitly contains `com.wszf.dummy.molegui-p5` / `Dummy P5`,
    /// `com.wszf.dummy.molegui-p6` / `Dummy P6`, or `com.wszf.dummy.molegui-p10` / `molegui-p10-fixture`.
    public static func isAutoConfirmSafeForDummyFixtures(
        paths: [String],
        homeDirectory: String = NSHomeDirectory()
    ) -> Bool {
        guard !paths.isEmpty else { return false }
        let normHome = UninstallPathAllowlist.normalize(homeDirectory)
        let allowedRoots = [
            UninstallPathAllowlist.normalize((normHome as NSString).appendingPathComponent("Scratch/MoleGUI-p5-fixtures")),
            UninstallPathAllowlist.normalize((normHome as NSString).appendingPathComponent("Scratch/MoleGUI-p6-fixtures")),
            UninstallPathAllowlist.normalize((normHome as NSString).appendingPathComponent("Scratch/molegui-p10-fixture")),
            UninstallPathAllowlist.normalize((normHome as NSString).appendingPathComponent("Scratch/molegui-p12-fixture")),
            UninstallPathAllowlist.normalize((normHome as NSString).appendingPathComponent("Scratch/molegui-p13-fixture")),
            UninstallPathAllowlist.normalize((normHome as NSString).appendingPathComponent("Scratch/molegui-p14-fixture")),
        ]
        return paths.allSatisfy { raw in
            let norm = UninstallPathAllowlist.normalize(raw)
            if allowedRoots.contains(where: { norm.hasPrefix($0 + "/") }) {
                return true
            }
            let base = URL(fileURLWithPath: norm).lastPathComponent
            let lowerBase = base.lowercased()
            return lowerBase.contains("com.wszf.dummy.molegui-p5")
                || base.contains("Dummy P5")
                || lowerBase.contains("com.wszf.dummy.molegui-p6")
                || base.contains("Dummy P6")
                || lowerBase.contains("com.wszf.dummy.molegui-p10")
                || lowerBase.contains("molegui-p10-fixture")
                || lowerBase.contains("molegui-p12-fixture")
                || lowerBase.contains("molegui-p13-fixture")
                || lowerBase.contains("molegui-p14-fixture")
        }
    }
}
