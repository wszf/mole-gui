import Foundation

public struct MoleBinaryInfo: Sendable, Equatable {
    public let path: String
    public let version: String?

    public init(path: String, version: String? = nil) {
        self.path = path
        self.version = version
    }
}

public enum MoleBinaryLocator {
    public static let defaultSearchPATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    public static func locate(preferredPath: String? = nil, fileManager: FileManager = .default) -> String? {
        var candidates: [String] = []
        if let preferredPath, !preferredPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidates.append(preferredPath.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let home = NSHomeDirectory()
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/mo",
            "/usr/local/bin/mo",
            "\(home)/.local/bin/mo",
        ])

        if let envPath = ProcessInfo.processInfo.environment["PATH"] {
            for dir in envPath.split(separator: ":") {
                candidates.append("\(dir)/mo")
            }
        }

        var seen = Set<String>()
        for candidate in candidates {
            guard seen.insert(candidate).inserted else { continue }
            if fileManager.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }
}
