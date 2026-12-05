import Foundation

/// Pure, testable SmartDelete discovery analyzer.
/// Given a `.app` bundle (or a Trash directory snapshot) that the user already moved to Trash,
/// inspects its metadata and scans for remaining related Library files (excluding the `.app` itself).
///
/// Safety guarantees:
/// - Opt-in setting defaults to OFF (`MoleGUI.smartDeleteEnabled = false`).
/// - Never automatically deletes or trashes leftovers; only produces read-only candidates
///   for the user to review and explicitly confirm.
public struct SmartDeleteAnalyzer: Sendable {
    private let scanner: RelatedFileScanning

    public init(scanner: RelatedFileScanning = LocalRelatedFileScanner()) {
        self.scanner = scanner
    }

    /// Scans a single `.app` bundle that was moved to Trash and returns a candidate if leftovers exist.
    public func analyzeTrashedApp(at trashedAppURL: URL) async -> SmartDeleteCandidate? {
        guard trashedAppURL.pathExtension.lowercased() == "app" else { return nil }
        guard let report = await scanner.scanLeftoversForTrashedApp(at: trashedAppURL) else {
            return nil
        }
        guard !report.relatedFiles.isEmpty else {
            return nil
        }
        return SmartDeleteCandidate(trashedAppPath: trashedAppURL.path, report: report)
    }

    /// Scans a directory representing a Trash folder (e.g. a synthetic test Trash folder)
    /// and returns candidates for any `.app` bundles that still have leftover files.
    public func analyzeTrashDirectory(at trashDirectoryURL: URL) async -> [SmartDeleteCandidate] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: trashDirectoryURL.path) else {
            return []
        }

        var candidates: [SmartDeleteCandidate] = []
        for entry in entries where entry.lowercased().hasSuffix(".app") {
            let appURL = trashDirectoryURL.appendingPathComponent(entry)
            if let candidate = await analyzeTrashedApp(at: appURL) {
                candidates.append(candidate)
            }
        }
        return candidates.sorted { $0.leftoverBytes > $1.leftoverBytes }
    }
}
