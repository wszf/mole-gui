import Foundation

/// Canonical sidebar column widths for MoleGUI's `NavigationSplitView`.
///
/// `navigationSplitViewColumnWidth` is sometimes ignored on macOS (especially with a hidden
/// title bar / removed sidebar toggle), and AppKit may restore a previously dragged
/// `NSSplitView Subview Frames` value that is far below the designed width. These helpers
/// clamp that persisted state and back the live split-view guard.
public enum SidebarColumnMetrics: Sendable {
    public static let minWidth: Double = 212
    public static let idealWidth: Double = 226
    public static let maxWidth: Double = 256
    public static let defaultTitlebarHeight: Double = 32
    public static let minTitlebarClearance: Double = 28
    public static let headerGapBelowTitlebar: Double = 10

    /// Computes top padding for the sidebar logo header so it always sits cleanly below
    /// the native macOS traffic lights (`close` / `miniaturize` / `zoom`), whether or not
    /// SwiftUI has already inset the sidebar column by the window's top safe area.
    public static func sidebarHeaderTopPadding(
        windowTitlebarHeight: Double,
        appliedTopSafeArea: Double
    ) -> Double {
        let effectiveTitlebar: Double = (windowTitlebarHeight.isFinite && windowTitlebarHeight > 0)
            ? max(minTitlebarClearance, windowTitlebarHeight)
            : defaultTitlebarHeight
        let safeInset: Double = (appliedTopSafeArea.isFinite && appliedTopSafeArea > 0)
            ? appliedTopSafeArea
            : 0
        let uncoveredTitlebar = max(0, effectiveTitlebar - safeInset)
        return uncoveredTitlebar + headerGapBelowTitlebar
    }

    public static func clampedWidth(_ width: Double) -> Double {
        guard width.isFinite else { return idealWidth }
        if width < minWidth { return minWidth }
        if width > maxWidth { return maxWidth }
        return width
    }

    /// Keys written by SwiftUI's `NavigationSplitView` for the leading column.
    public static func isSidebarSplitViewDefaultsKey(_ key: String) -> Bool {
        key.hasPrefix("NSSplitView Subview Frames") && key.contains("SidebarNavigationSplitView")
    }

    /// Parses a single AppKit frame entry: `"x, y, w, h, NO, NO"`.
    public static func parseFrameEntry(_ raw: String) -> (x: Double, y: Double, width: Double, height: Double, flags: [String])? {
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 4,
              let x = Double(parts[0]),
              let y = Double(parts[1]),
              let w = Double(parts[2]),
              let h = Double(parts[3])
        else { return nil }
        return (x, y, w, h, Array(parts.dropFirst(4)))
    }

    public static func formatFrameEntry(x: Double, y: Double, width: Double, height: Double, flags: [String]) -> String {
        var fields = [
            String(format: "%.6f", x),
            String(format: "%.6f", y),
            String(format: "%.6f", width),
            String(format: "%.6f", height),
        ]
        fields.append(contentsOf: flags)
        return fields.joined(separator: ", ")
    }

    /// Rewrites the **first** (sidebar) frame when its width is outside `[min, max]`.
    /// Returns `nil` when the array should be left unchanged (missing / unparsable / already valid).
    public static func sanitizedSplitViewFrames(_ frames: [String]) -> [String]? {
        guard let first = frames.first, let parsed = parseFrameEntry(first) else { return nil }
        let clamped = clampedWidth(parsed.width)
        guard abs(clamped - parsed.width) > 0.5 else { return nil }
        var result = frames
        result[0] = formatFrameEntry(
            x: parsed.x,
            y: parsed.y,
            width: clamped,
            height: parsed.height,
            flags: parsed.flags
        )
        return result
    }

    /// Walks a single persistent domain (by default the app's `Bundle.main` domain) and clamps
    /// any persisted sidebar column that is too narrow or too wide. Never iterates the global
    /// search list, so tests can pass an isolated suite without touching the real app defaults.
    @discardableResult
    public static func sanitizePersistedFrames(
        in defaults: UserDefaults = .standard,
        persistentDomain name: String? = Bundle.main.bundleIdentifier
    ) -> Int {
        guard let name, let domain = defaults.persistentDomain(forName: name) else { return 0 }
        var changed = 0
        var next = domain
        for (key, value) in domain {
            guard isSidebarSplitViewDefaultsKey(key) else { continue }
            guard let frames = value as? [String] else {
                next.removeValue(forKey: key)
                changed += 1
                continue
            }
            if let rewritten = sanitizedSplitViewFrames(frames) {
                next[key] = rewritten
                changed += 1
            }
        }
        if changed > 0 {
            defaults.setPersistentDomain(next, forName: name)
        }
        return changed
    }
}
