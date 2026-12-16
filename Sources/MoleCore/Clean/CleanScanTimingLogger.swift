import Foundation
import os

/// Lightweight signpost + optional env-gated JSONL timing logger for Clean scan measurements.
/// - Always emits `OSSignposter` intervals/events under `com.wszf.MoleGUI` / `CleanScan`.
/// - Writes newline-delimited JSON records ONLY when `MOLEGUI_CLEAN_TIMING_LOG` is explicitly set
///   in the process environment (zero file I/O overhead in normal runs).
public final class CleanScanTimingLogger: @unchecked Sendable {
    public static let shared = CleanScanTimingLogger()

    private let signposter = OSSignposter(subsystem: "com.wszf.MoleGUI", category: "CleanScan")
    private let processStartUptimeNs: UInt64 = DispatchTime.now().uptimeNanoseconds
    private let lock = NSLock()
    private let logFileURL: URL?
    private var scanStartUptimeNs: UInt64?

    public init(logFilePath: String? = ProcessInfo.processInfo.environment["MOLEGUI_CLEAN_TIMING_LOG"]) {
        if let raw = logFilePath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            self.logFileURL = URL(fileURLWithPath: raw)
        } else {
            self.logFileURL = nil
        }
    }

    public var isFileLoggingEnabled: Bool {
        logFileURL != nil
    }

    public func markScanStarted() {
        lock.withLock {
            scanStartUptimeNs = DispatchTime.now().uptimeNanoseconds
        }
    }

    public func record(
        event: String,
        metadata: [String: String] = [:]
    ) {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let sinceProcessMs = Self.elapsedMs(from: processStartUptimeNs, to: nowNs)
        let sinceScanMs: Double? = lock.withLock {
            scanStartUptimeNs.map { Self.elapsedMs(from: $0, to: nowNs) }
        }

        signposter.emitEvent("CleanScanEvent", "\(event, privacy: .public) process_ms=\(String(format: "%.1f", sinceProcessMs), privacy: .public)")

        guard let logFileURL else { return }

        var payload: [String: Any] = [
            "event": event,
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "since_process_ms": (sinceProcessMs * 10.0).rounded() / 10.0,
        ]
        if let sinceScanMs {
            payload["since_scan_ms"] = (sinceScanMs * 10.0).rounded() / 10.0
        }
        if !metadata.isEmpty {
            payload["meta"] = metadata
        }

        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              var line = String(data: jsonData, encoding: .utf8)
        else {
            return
        }
        line.append("\n")
        let lineData = Data(line.utf8)

        lock.withLock {
            let fm = FileManager.default
            let dir = logFileURL.deletingLastPathComponent()
            if !fm.fileExists(atPath: dir.path) {
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            if fm.fileExists(atPath: logFileURL.path),
               let handle = try? FileHandle(forWritingTo: logFileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: lineData)
            } else {
                try? lineData.write(to: logFileURL, options: .atomic)
            }
        }
    }

    private static func elapsedMs(from startNs: UInt64, to endNs: UInt64) -> Double {
        guard endNs >= startNs else { return 0 }
        return Double(endNs - startNs) / 1_000_000.0
    }
}
