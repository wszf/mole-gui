import Foundation

/// Pure formatting helpers for the Software Update card in Settings.
public enum UpdateSettingsFormatter: Sendable {
    /// Formats `CFBundleShortVersionString` and `CFBundleVersion` for Settings display,
    /// e.g. `"1.1.0（build 42）"`.
    public static func versionDisplay(shortVersion: String?, buildNumber: String?) -> String {
        let cleanedVersion = shortVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanedBuild = buildNumber?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let versionText = cleanedVersion.isEmpty ? "未知版本" : cleanedVersion
        if cleanedBuild.isEmpty {
            return versionText
        }
        return "\(versionText)（build \(cleanedBuild)）"
    }

    /// Formats the last update check timestamp into concise Chinese relative/absolute text,
    /// or `"尚未检查"` when no check has been recorded yet.
    public static func lastCheckDisplay(
        date: Date?,
        now: Date = Date(),
        locale: Locale = Locale(identifier: "zh_CN"),
        timeZone: TimeZone = .current
    ) -> String {
        guard let date else {
            return "尚未检查"
        }

        let elapsed = now.timeIntervalSince(date)
        if elapsed >= 0, elapsed < 60 {
            return "刚刚"
        }

        let timeFormatter = DateFormatter()
        timeFormatter.locale = locale
        timeFormatter.timeZone = timeZone

        if elapsed >= 60, elapsed < 3600 {
            let minutes = Int(elapsed / 60)
            timeFormatter.dateFormat = "HH:mm"
            return "\(minutes) 分钟前（\(timeFormatter.string(from: date))）"
        }

        if elapsed >= 3600, elapsed < 86_400 {
            let hours = Int(elapsed / 3600)
            timeFormatter.dateFormat = "HH:mm"
            return "\(hours) 小时前（\(timeFormatter.string(from: date))）"
        }

        if elapsed >= 86_400, elapsed < 7 * 86_400 {
            let days = Int(elapsed / 86_400)
            timeFormatter.dateFormat = "MM-dd HH:mm"
            return "\(days) 天前（\(timeFormatter.string(from: date))）"
        }

        timeFormatter.dateFormat = "yyyy-MM-dd HH:mm"
        return timeFormatter.string(from: date)
    }
}
