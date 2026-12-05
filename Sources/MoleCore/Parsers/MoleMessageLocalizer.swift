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

    public static func localizeOptimizeSystemSummary(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // e.g. "System  53/128 GB RAM | 852/926 GB Disk | Uptime 23d"
        if let groups = firstCaptureGroups(
            in: trimmed,
            pattern: #"System\s+([^|]+?)\s*RAM\s*\|\s*([^|]+?)\s*Disk\s*\|\s*Uptime\s+(\d+)\s*d"#
        ), groups.count == 3 {
            let ram = groups[0].trimmingCharacters(in: .whitespaces)
            let disk = groups[1].trimmingCharacters(in: .whitespaces)
            let days = groups[2].trimmingCharacters(in: .whitespaces)
            return "系统概况：内存 \(ram) ｜ 磁盘 \(disk) ｜ 已运行 \(days) 天"
        }
        return trimmed
            .replacingOccurrences(of: "System", with: "系统概况")
            .replacingOccurrences(of: "RAM", with: "内存")
            .replacingOccurrences(of: "Disk", with: "磁盘")
            .replacingOccurrences(of: "Uptime", with: "已运行")
    }

    public static func localizeOptimizeDiagnosis(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        if lower == "no sustained high-cpu bottleneck detected" {
            return "未检测到持续高 CPU 占用瓶颈"
        }
        if let groups = firstCaptureGroups(
            in: trimmed,
            pattern: #"Likely bottleneck:\s*(.+?)\s*·\s*~?([0-9.]+)%\s*CPU"#
        ), groups.count == 2 {
            return "检测到潜在性能瓶颈：\(groups[0]) · 约 \(groups[1])% CPU"
        }
        if let groups = firstCaptureGroups(
            in: trimmed,
            pattern: #"Would offer detach for\s+(\d+)\s+mounted image\(s\)"#
        ), groups.count == 1 {
            return "发现 \(groups[0]) 个已挂载磁盘映像（执行优化时可协助推出）"
        }
        if lower.contains("external enterprise agent pressure detected") {
            return "检测到企业级安全代理进程负载偏高（Mole 不会强行终止企业安全进程）"
        }
        if lower.contains("gatekeeper and code-signature assessment activity is elevated") {
            return "系统 Gatekeeper 与代码签名校验活动偏高"
        }
        if lower.contains("metadata indexing or import work is consuming cpu") {
            return "系统元数据索引或导入任务正在占用较高 CPU"
        }
        if lower.contains("only system-managed coresimulator images are mounted") {
            return "当前仅挂载系统管理的 CoreSimulator 映像（仅供参考，不会推出）"
        }
        if let groups = firstCaptureGroups(in: trimmed, pattern: #"Gatekeeper status:\s*(.+)"#), groups.count == 1 {
            return "Gatekeeper 状态：\(groups[0])"
        }
        if lower.contains("mounted image") && lower.contains("assessment overhead") {
            return "以下已挂载磁盘映像会增加系统安全校验开销："
        }
        if lower.contains("review these mounted images") {
            return "建议检查已挂载的磁盘映像，并推出不再使用的映像"
        }
        if lower.contains("additional sustained pressure") {
            return "其他持续负载来源："
        }
        return trimmed
    }

    public static func localizeOptimizeSummaryLine(_ raw: String) -> String {
        let parts = raw
            .components(separatedBy: "|")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return raw }

        let localized = parts.map { part -> String in
            if let g = firstCaptureGroups(in: part, pattern: #"^(\d+)\s+unchanged$"#), g.count == 1 {
                return "\(g[0]) 项无需改动"
            }
            if let g = firstCaptureGroups(in: part, pattern: #"^(\d+)\s+skipped$"#), g.count == 1 {
                return "\(g[0]) 项已跳过"
            }
            if let g = firstCaptureGroups(in: part, pattern: #"^(\d+)\s+unavailable$"#), g.count == 1 {
                return "\(g[0]) 项不可用"
            }
            if let g = firstCaptureGroups(in: part, pattern: #"^(\d+)\s+need attention$"#), g.count == 1 {
                return "\(g[0]) 项需关注"
            }
            if let g = firstCaptureGroups(in: part, pattern: #"^(\d+)\s+failed$"#), g.count == 1 {
                return "\(g[0]) 项检查失败"
            }
            if let g = firstCaptureGroups(in: part, pattern: #"^(\d+)\s+applied$"#), g.count == 1 {
                return "\(g[0]) 项已优化"
            }
            return part
        }
        return localized.joined(separator: " ｜ ")
    }

    public static func localizeOptimizeDetail(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        let exactMap: [String: String] = [
            "QuickLook thumbnails refreshed": "刷新快速查看（QuickLook）缩略图缓存",
            "Icon services cache rebuilt": "重建系统图标服务缓存",
            "App saved states optimized": "清理并优化应用保存状态缓存",
            "All preference files valid": "所有偏好设置文件均完整有效",
            "DNS cache refreshed": "刷新系统 DNS 缓存",
            "No databases found to optimize": "未发现需要优化的数据库",
            "Failed to inspect active apps before database optimization": "优化数据库前检查活跃应用失败（已安全跳过）",
            ".DS_Store prevention enabled on network & USB volumes": "已在网络卷与 USB 卷启用阻止生成 .DS_Store",
            "No legacy App Nap or disk-image overrides found": "未发现遗留的 App Nap 或磁盘映像覆盖配置",
            "Network stack already optimal": "网络协议栈状态良好，无需调整",
            "User directory permissions already optimal": "用户目录权限状态正常",
            "User directory permissions repaired": "修复用户目录权限异常",
            "File access issues resolved": "解决用户文件访问权限问题",
            "Spotlight index already optimal": "聚焦搜索（Spotlight）索引状态良好",
            "Spotlight index verified": "校验聚焦搜索（Spotlight）索引状态",
            "Spotlight search rules already clean": "聚焦搜索规则整洁，无孤立规则",
            "Periodic maintenance skipped (not available on this macOS version)": "定期维护已跳过（当前 macOS 版本已移除该机制）",
            "Shared file lists not readable (check directory permissions and Full Disk Access)": "共享文件列表不可读（请检查目录权限与完全磁盘访问权限）",
            "Disk verify skipped": "已跳过磁盘验证",
            "Failed to inspect login items": "检查登录项失败（权限或系统受限）",
            "Quarantine database already clean": "隔离属性（Quarantine）数据库已整洁",
            "Notification Center database unavailable (no supported path)": "通知中心数据库不可用（无受支持路径）",
            "Skipping sudo-required optimizations: admin access not granted": "已跳过需要管理员权限的系统优化项",
        ]
        if let hit = exactMap[trimmed] {
            return hit
        }

        // Pattern: "Login items all healthy (5 checked)"
        if let g = firstCaptureGroups(in: trimmed, pattern: #"^Login items all healthy\s*\((\d+)\s+checked\)$"#), g.count == 1 {
            return "所有登录项状态正常（已检查 \(g[0]) 项）"
        }
        // Pattern: "Notification Center database is healthy (4KB)"
        if let g = firstCaptureGroups(in: trimmed, pattern: #"^Notification Center database is healthy\s*\(([^)]+)\)$"#), g.count == 1 {
            return "通知中心数据库状态正常（\(g[0])）"
        }
        // Pattern: "Knowledge database is healthy (14.6MB)"
        if let g = firstCaptureGroups(in: trimmed, pattern: #"^Knowledge database is healthy\s*\(([^)]+)\)$"#), g.count == 1 {
            return "系统使用知识库状态正常（\(g[0])）"
        }
        // Pattern: "Launch Agent <name>: program missing at <path>"
        if let g = firstCaptureGroups(in: trimmed, pattern: #"^Launch Agent\s+([^:]+):\s+program missing at\s+(.+)$"#), g.count == 2 {
            return "启动代理 \(g[0])：目标程序已不存在（\(g[1])）"
        }
        // Pattern: "3 Launch Agent(s) point at a missing program · left in ~/Library/LaunchAgents"
        if let g = firstCaptureGroups(in: trimmed, pattern: #"^(\d+)\s+Launch Agent\(s\)\s+point at a missing program\s*·\s*left in\s+(.+)$"#), g.count == 2 {
            return "共有 \(g[0]) 个启动代理指向不存在的程序，已保留于 \(g[1])（请手动核查）"
        }

        return trimmed
    }
}
