import Foundation

public enum MoleBinaryLocator {
    /// Standard PATH provided to child processes spawned by the bundled Mole runtime.
    /// Never used to locate or resolve the `mo` executable itself.
    public static let childProcessPATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    /// Removed preference keys from earlier versions (custom path & runtime selector).
    public static let legacyDefaultsKeys: [String] = [
        "MoleGUI.customMolePath",
        "MoleGUI.moleRuntimePreference",
    ]

    /// Removes deprecated runtime-selection keys from UserDefaults on launch.
    public static func clearLegacyRuntimeDefaults(in userDefaults: UserDefaults = .standard) {
        for key in legacyDefaultsKeys {
            userDefaults.removeObject(forKey: key)
        }
    }

    public static func isExecutableFile(atPath path: String, fileManager: FileManager = .default) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        return fileManager.isExecutableFile(atPath: path)
    }

    /// Resolves the single supported Mole executable: `<preparedBundledDirectory>/mo`,
    /// after verifying all required bundled scripts and helper binaries exist and are executable.
    public static func resolveBundledBinary(
        bundledDirectory: URL?,
        fileManager: FileManager = .default
    ) -> String? {
        guard let bundledDirectory else { return nil }
        guard BundledMoleRuntime.hasExecutableLayout(at: bundledDirectory, fileManager: fileManager) else {
            return nil
        }
        let moPath = bundledDirectory.appendingPathComponent("mo").path
        return isExecutableFile(atPath: moPath, fileManager: fileManager) ? moPath : nil
    }
}
