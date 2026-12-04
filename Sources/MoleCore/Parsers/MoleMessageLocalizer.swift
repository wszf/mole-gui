import Foundation

/// Pure, unit-tested Chinese localizer for known Mole CLI 1.75.0 text outputs.
/// Raw Mole output is always preserved untouched inside `TerminalLogCard`.
public enum MoleMessageLocalizer {
    public static func localizeWhitelist(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // e.g. "Whitelist: 25 core + 3 custom patterns active"
        if let groups = firstCaptureGroups(
            in: trimmed,
            pattern: #"Whitelist:\s*(\d+)\s*core\s*\+\s*(\d+)\s*custom\s*patterns?\s*active"#
        ), groups.count == 2 {
            return "已启用 \(groups[0]) 条核心 + \(groups[1]) 条自定义白名单保护规则"
        }
        // e.g. "Whitelist: 25 core patterns active"
        if let groups = firstCaptureGroups(
            in: trimmed,
            pattern: #"Whitelist:\s*(\d+)\s*core\s*patterns?\s*active"#
        ), groups.count == 1 {
            return "已启用 \(groups[0]) 条核心白名单保护规则"
        }
        // e.g. "Whitelist: 12 patterns active"
        if let groups = firstCaptureGroups(
            in: trimmed,
            pattern: #"Whitelist:\s*(\d+)\s*patterns?\s*active"#
        ), groups.count == 1 {
            return "已启用 \(groups[0]) 条白名单保护规则"
        }
        if trimmed.lowercased().hasPrefix("whitelist:") {
            let rest = trimmed.dropFirst("whitelist:".count).trimmingCharacters(in: .whitespaces)
            return "已启用白名单保护：\(rest)"
        }
        return trimmed
    }

    private static func firstCaptureGroups(in text: String, pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else {
            return nil
        }
        var results: [String] = []
        for idx in 1..<match.numberOfRanges {
            guard let r = Range(match.range(at: idx), in: text) else { return nil }
            results.append(String(text[r]))
        }
        return results
    }

    public static func localizeCleanNote(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        if lower.contains("system caches need sudo") {
            return "系统级缓存需要管理员权限，MoleGUI 为保障安全默认跳过，仅扫描和清理用户级目录。"
        }
        if lower.contains("trash") && lower.contains("full disk access") {
            return "废纸篓已跳过：需在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中授权后方可扫描。"
        }
        if lower.contains("full disk access") {
            let subject = trimmed.components(separatedBy: "·").first?.trimmingCharacters(in: .whitespaces) ?? "部分受保护目录"
            return "\(localizeCategoryTitle(subject))已跳过：需要授予「完全磁盘访问权限」方可访问。"
        }
        if lower.contains("dry run mode") {
            return "预览模式：仅统计可清理范围，不会删除或修改任何文件。"
        }
        if lower.contains("skipped") && trimmed.contains("·") {
            let parts = trimmed.components(separatedBy: "·").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count >= 2 {
                return "\(localizeCategoryTitle(parts[0]))已跳过（\(parts[1].replacingOccurrences(of: "skipped,", with: "").replacingOccurrences(of: "skipped", with: "").trimmingCharacters(in: .whitespaces))）"
            }
        }
        return trimmed
    }

    public static func localizeSectionTitle(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "user essentials": return "用户基础缓存与日志"
        case "app caches": return "应用缓存"
        case "browsers": return "浏览器缓存"
        case "cloud & office": return "云盘与办公软件"
        case "developer tools": return "开发者工具缓存"
        case "system caches": return "系统缓存"
        case "trash": return "废纸篓"
        default: return raw
        }
    }

    public static func localizeCategoryTitle(_ raw: String) -> String {
        let key = raw.trimmingCharacters(in: .whitespaces)
        let map: [String: String] = [
            "User app cache": "用户应用缓存",
            "User app logs": "用户应用日志",
            "Trash": "废纸篓",
            "Crash reporter data": "崩溃报告诊断数据",
            "Siri suggestions cache": "Siri 建议缓存",
            "Messages sticker cache": "信息贴纸缓存",
            "Messages preview attachment cache": "信息附件预览缓存",
            "Media analysis cache": "媒体分析缓存",
            "Media analysis temp files": "媒体分析临时文件",
            "Geod temp files": "定位服务临时文件",
            "macOS Help system cache": "macOS 帮助系统缓存",
            "Maps geo tile cache": "地图瓦片缓存",
            "Apple Python cache": "Apple Python 缓存",
            "Sandboxed app caches": "沙盒应用缓存",
            "Group Containers logs/caches": "应用组容器日志与缓存",
            "Handoff clipboard cache": "接力剪贴板缓存",
            "npm cache": "npm 缓存",
            "npm cache directory": "npm 缓存目录",
            "npm logs": "npm 日志",
            "pnpm cache": "pnpm 缓存",
            "Corepack cache": "Corepack 缓存",
            "bun cache": "bun 缓存",
            "Yarn v1 cache": "Yarn v1 缓存",
            "pip cache": "pip 缓存",
            "uv cache": "uv 缓存",
            "Go module cache": "Go 模块缓存",
            "Go build cache": "Go 构建缓存",
            "Homebrew cache": "Homebrew 下载缓存",
            "Xcode DerivedData": "Xcode 构建缓存",
        ]
        return map[key] ?? key
    }

    public static func localizeHealthMessage(_ raw: String?) -> String {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "系统运行正常"
        }
        return raw
            .replacingOccurrences(of: "Disk Almost Full", with: "磁盘空间告急")
            .replacingOccurrences(of: "Disk Space Low", with: "磁盘可用空间偏低")
            .replacingOccurrences(of: "Restart Recommended", with: "建议适时重启系统")
            .replacingOccurrences(of: "High Memory Usage", with: "内存占用偏高")
            .replacingOccurrences(of: "High CPU Usage", with: "CPU 负载偏高")
            .replacingOccurrences(of: "Good:", with: "良好：")
            .replacingOccurrences(of: "Fair:", with: "一般：")
            .replacingOccurrences(of: "Poor:", with: "需关注：")
            .replacingOccurrences(of: "Excellent", with: "状态极佳")
    }

    public static func localizeBatteryStatus(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "ac", "ac power", "charged": return "外接电源"
        case "charging": return "充电中"
        case "discharging", "battery": return "电池供电"
        default: return raw
        }
    }

    public static func localizeBatteryHealth(_ raw: String) -> String {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "good", "normal": return "良好"
        case "fair": return "一般"
        case "poor", "service recommended": return "建议维修"
        default: return raw
        }
    }

    public static func localizeOptimizeSection(_ raw: String) -> String {
        let map: [String: String] = [
            "Finder Cache Refresh": "访达缓存刷新",
            "App State Cleanup": "应用状态清理",
            "Broken Config Repair": "损坏配置修复",
            "Network Cache Refresh": "网络缓存刷新",
            "Database Optimization": "数据库优化",
            "Prevent Finder .DS_Store": "阻止生成 .DS_Store",
            "Legacy Overrides": "遗留系统覆盖检查",
            "Network Stack Refresh": "网络栈刷新",
            "Permission Repair": "目录权限检查",
            "Spotlight Optimization": "聚焦搜索索引优化",
            "Spotlight Orphan Rules": "聚焦孤立规则清理",
            "Periodic Maintenance": "系统定期维护",
            "Shared File Lists": "共享文件列表",
            "Disk Health": "磁盘健康检查",
            "Login Items": "登录项检查",
            "Quarantine Database Cleanup": "隔离数据库清理",
            "Launch Agents Cleanup": "启动代理清理",
            "Notifications": "通知中心维护",
            "Usage Data": "使用数据健康",
        ]
        return map[raw.trimmingCharacters(in: .whitespaces)] ?? raw
    }
}
