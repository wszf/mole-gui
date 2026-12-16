import MoleCore
import SwiftUI

struct OverviewView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState

    private let quickColumns = [
        GridItem(.adaptive(minimum: 225, maximum: 320), spacing: 14),
    ]

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let status = appState.statusStore.snapshot
        let disk = status?.primaryDisk
        let cleanReport = appState.cleanStore.report

        MoleScrollContainer {
            VStack(alignment: .leading, spacing: 20) {
                PageHeaderView(
                    title: "存储与健康概览",
                    subtitle: "实时掌握 Mac 磁盘占用、可安全清理空间与系统健康评分"
                ) {
                    if appState.cleanStore.isScanning {
                        Button {
                            appState.cleanStore.cancel()
                        } label: {
                            Label("停止扫描", systemImage: "stop.fill")
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                    }
                    Button {
                        Task { await appState.statusStore.refreshOnce() }
                        appState.cleanStore.startDryRunScan()
                    } label: {
                        Label(
                            appState.cleanStore.isScanning ? "扫描中…" : "重新扫描",
                            systemImage: "arrow.clockwise"
                        )
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                    .disabled(appState.cleanStore.isScanning)
                }

                // MARK: - Stage p21: Non-blocking Full Disk Access Onboarding Banner
                if appState.fullDiskAccessState.shouldShowOverviewBanner {
                    fullDiskAccessBanner(palette: palette)
                }

                // MARK: - Hero Section (DESIGN.md 4.1)
                HStack(alignment: .top, spacing: 18) {
                    // Left: Big Gradient Disk Ring Card
                    GlassCard(padding: 26, cornerRadius: 20) {
                        VStack(spacing: 16) {
                            GradientDiskRing(
                                usedFraction: (disk?.usedPercent ?? 0) / 100.0,
                                freeBytes: disk?.free ?? 0,
                                totalBytes: disk?.total ?? 0,
                                isScanning: appState.statusStore.isLoading || appState.cleanStore.isScanning,
                                diameter: 262,
                                lineWidth: 24
                            )

                            // Consistent Breakdown Row from the SAME DiskInfo
                            // Only show APFS purgeable when Mole actually reports a non-nil purgeable value > 0
                            HStack(spacing: 18) {
                                diskMetricPill(
                                    label: "已使用",
                                    value: disk.map { ByteSizeParser.formatDecimal($0.used) } ?? "--",
                                    dotColor: (disk?.usedPercent ?? 0) >= 90 ? palette.accentOrange : palette.accentEnd,
                                    palette: palette
                                )
                                if let purgeable = disk?.purgeable, purgeable > 0 {
                                    Divider().frame(height: 24)
                                    diskMetricPill(
                                        label: "可清除(APFS)",
                                        value: ByteSizeParser.formatDecimal(purgeable),
                                        dotColor: palette.accentCyan,
                                        palette: palette
                                    )
                                }
                                Divider().frame(height: 24)
                                diskMetricPill(
                                    label: "废纸篓",
                                    value: status.map { ByteSizeParser.formatDecimal($0.trashSize) } ?? "--",
                                    dotColor: (status?.trashSize ?? 0) > 0 ? palette.accentOrange : palette.textSecondary,
                                    palette: palette
                                )
                            }

                            // Direct Empty Trash action right where Trash size is displayed (Stage p13)
                            HStack(spacing: 8) {
                                Button {
                                    appState.requestEmptyTrashConfirmation()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "trash.slash")
                                            .font(.system(size: 11.5, weight: .semibold))
                                        Text(appState.isEmptyingTrash ? "正在清空废纸篓…" : "清空废纸篓…")
                                            .font(.system(size: 12, weight: .semibold))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle((status?.trashSize ?? 0) > 0 ? palette.accentOrange : palette.textSecondary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(
                                                (status?.trashSize ?? 0) > 0
                                                    ? palette.accentOrange.opacity(colorScheme == .dark ? 0.14 : 0.10)
                                                    : palette.bgSubtleSurface
                                            )
                                            .overlay(
                                                Capsule(style: .continuous)
                                                    .strokeBorder(
                                                        (status?.trashSize ?? 0) > 0
                                                            ? palette.accentOrange.opacity(0.35)
                                                            : palette.cardBorder,
                                                        lineWidth: 1
                                                    )
                                            )
                                    )
                                }
                                .buttonStyle(.plain)
                                .disabled(appState.isEmptyingTrash)
                                .help("查看当前废纸篓内容并在确认后永久清空")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .frame(minWidth: 360, maxWidth: 420)

                    // Right: Cleanable Summary Card + Health Score Card
                    VStack(spacing: 16) {
                        // Cleanable Highlight Card
                        GlassCard(padding: 22, cornerRadius: 20, accentTint: palette.accentCyan) {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            Image(systemName: "sparkles")
                                                .foregroundStyle(palette.accentCyan)
                                            Text(
                                                appState.cleanStore.isShowingStaleCache
                                                    ? "预计可清理空间（上次缓存 · 刷新中）"
                                                    : "预计可清理空间（预览）"
                                            )
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(palette.textSecondary)
                                        }

                                        if appState.cleanStore.isScanning && cleanReport == nil {
                                            HStack(spacing: 10) {
                                                MoleSpinner(size: 18)
                                                Text("正在快速并行扫描…")
                                                    .font(.system(size: 20, weight: .bold, design: .rounded))
                                                    .foregroundStyle(palette.textPrimary)
                                            }
                                            .padding(.vertical, 6)
                                        } else {
                                            let bytes = cleanReport?.measuredTotalBytes ?? 0
                                            let hasMore = cleanReport?.hasUnmeasuredItems ?? false
                                            Text(cleanReport == nil ? "等待扫描" : ByteSizeParser.formatDecimal(bytes, includePlus: hasMore))
                                                .font(.system(size: 42, weight: .bold, design: .rounded))
                                                .monospacedDigit()
                                                .foregroundStyle(palette.textPrimary)
                                        }
                                    }
                                    Spacer()
                                    SafetyBadge(level: .safe)
                                }

                                if appState.cleanStore.isScanning {
                                    FlowingProgressBar()
                                }

                                HStack(spacing: 12) {
                                    if let cleanReport {
                                        let suffix: String = {
                                            if appState.cleanStore.isShowingStaleCache {
                                                return " · 正在后台刷新"
                                            }
                                            if appState.cleanStore.isScanning {
                                                return " · 扫描中"
                                            }
                                            if appState.cleanStore.isVerifyingWithMole {
                                                return " · Mole 核验中"
                                            }
                                            return ""
                                        }()
                                        Text("已发现 \(cleanReport.totalCategoryCount) 个分类 · \(cleanReport.totalItemCount) 个条目\(suffix)")
                                            .font(.system(size: 12.5))
                                            .monospacedDigit()
                                            .foregroundStyle(palette.textSecondary)
                                    } else {
                                        Text("仅运行只读预览扫描，不会删除任何文件")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    Spacer()
                                    Button {
                                        appState.selectedPage = .clean
                                    } label: {
                                        Label("查看可清理项", systemImage: "arrow.right")
                                    }
                                    .buttonStyle(PrimaryGradientButtonStyle())
                                }
                            }
                        }

                        // System Health Score Card
                        GlassCard(padding: 20, cornerRadius: 20) {
                            HStack(spacing: 18) {
                                let score = status?.healthScore ?? 0
                                let scoreColor: Color = score >= 80 ? palette.safe : (score >= 60 ? palette.review : palette.caution)

                                ZStack {
                                    Circle()
                                        .stroke(scoreColor.opacity(0.18), lineWidth: 8)
                                    Circle()
                                        .trim(from: 0, to: CGFloat(min(max(score, 0), 100)) / 100.0)
                                        .stroke(scoreColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                                        .rotationEffect(.degrees(-90))
                                    VStack(spacing: 0) {
                                        Text(status != nil ? "\(score)" : "--")
                                            .font(.system(size: 24, weight: .bold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(palette.textPrimary)
                                        Text("健康分")
                                            .font(.system(size: 10, weight: .medium))
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                }
                                .frame(width: 78, height: 78)

                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("系统健康状态")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(palette.textPrimary)
                                        Spacer()
                                        if let last = appState.cleanStore.lastScanDate ?? appState.statusStore.lastUpdated {
                                            Text("上次扫描：\(last.formatted(date: .omitted, time: .shortened))")
                                                .font(.system(size: 11.5))
                                                .monospacedDigit()
                                                .foregroundStyle(palette.textMuted)
                                        }
                                    }

                                    Text(localizedHealthSummary(status?.healthScoreMsg))
                                        .font(.system(size: 13))
                                        .foregroundStyle(palette.textSecondary)
                                        .lineLimit(2)

                                    HStack(spacing: 14) {
                                        if let status {
                                            Label("CPU \(String(format: "%.0f%%", status.cpu.usage))", systemImage: "cpu")
                                            Label("内存 \(String(format: "%.0f%%", status.memory.usedPercent))", systemImage: "memorychip")
                                            Label("运行 \(status.uptime)", systemImage: "clock")
                                        }
                                    }
                                    .font(.system(size: 11.5, weight: .medium))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.textMuted)
                                }
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                // MARK: - Quick Clean & Module Cards Grid
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("快速清理与专项工具")
                            .font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Text("所有卡片均先进入只读预览")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textMuted)
                    }

                    LazyVGrid(columns: quickColumns, spacing: 14) {
                        quickCard(
                            title: "用户缓存与日志",
                            subtitle: sectionSubtitle(matching: "User essentials", report: cleanReport),
                            sizeText: sectionSize(matching: "User essentials", report: cleanReport),
                            symbol: "folder.badge.gearshape",
                            colors: [Color(hex: 0x2B7BFF), Color(hex: 0x3DD6F5)],
                            risk: .safe,
                            target: .clean
                        )
                        quickCard(
                            title: "应用缓存",
                            subtitle: sectionSubtitle(matching: "App caches", report: cleanReport),
                            sizeText: sectionSize(matching: "App caches", report: cleanReport),
                            symbol: "app.badge.checkmark.fill",
                            colors: [Color(hex: 0x5654E8), Color(hex: 0x8F7BFF)],
                            risk: .safe,
                            target: .clean
                        )
                        quickCard(
                            title: "开发者工具缓存",
                            subtitle: sectionSubtitle(matching: "Developer tools", report: cleanReport),
                            sizeText: sectionSize(matching: "Developer tools", report: cleanReport),
                            symbol: "hammer.circle.fill",
                            colors: [Color(hex: 0x16A394), Color(hex: 0x3DD6F5)],
                            risk: .safe,
                            target: .clean
                        )
                        quickCard(
                            title: "项目构建产物",
                            subtitle: appState.purgeStore.report.map { "\($0.items.count) 个构建目录" } ?? "扫描 build / node_modules",
                            sizeText: appState.purgeStore.report.map { ByteSizeParser.formatDecimal($0.totalMeasuredBytes) } ?? "进入预览",
                            symbol: "hammer.fill",
                            colors: [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)],
                            risk: .review,
                            target: .purge
                        )
                        quickCard(
                            title: "遗留安装包",
                            subtitle: appState.installerStore.report.map { "\($0.items.count) 个安装包文件" } ?? "扫描 .dmg / .pkg / .zip",
                            sizeText: appState.installerStore.report.map { ByteSizeParser.formatDecimal($0.totalBytes) } ?? "进入预览",
                            symbol: "shippingbox.fill",
                            colors: [Color(hex: 0x0EA5E9), Color(hex: 0x38BDF8)],
                            risk: .safe,
                            target: .installer
                        )
                        quickCard(
                            title: "磁盘空间分析",
                            subtitle: "矩形树图下钻大目录",
                            sizeText: appState.analyzeStore.snapshot.map { ByteSizeParser.formatDecimal($0.totalSize) } ?? "打开树图",
                            symbol: "square.grid.2x2.fill",
                            colors: [Color(hex: 0x7A49F8), Color(hex: 0xC855D8)],
                            risk: .safe,
                            target: .analyze
                        )
                        quickCard(
                            title: "系统维护优化",
                            subtitle: appState.optimizeStore.report.map { "\($0.wouldApplyCount) 项可执行优化" } ?? "刷新缩略图、图标与服务",
                            sizeText: appState.optimizeStore.report.map { "\($0.wouldApplyCount) 项" } ?? "检查状态",
                            symbol: "bolt.shield.fill",
                            colors: [Color(hex: 0x22B573), Color(hex: 0x38D9A9)],
                            risk: .safe,
                            target: .optimize
                        )
                        quickCard(
                            title: "卸载应用",
                            subtitle: appState.uninstallStore.apps.isEmpty ? "查看已安装应用与残留" : "共 \(appState.uninstallStore.apps.count) 款已安装应用",
                            sizeText: appState.uninstallStore.apps.isEmpty ? "浏览应用" : "\(appState.uninstallStore.apps.count) 款",
                            symbol: "square.stack.3d.up.slash",
                            colors: [Color(hex: 0xE24C35), Color(hex: 0xFF8A4C)],
                            risk: .review,
                            target: .uninstall
                        )
                    }
                }
            }
            .padding(26)
        }
    }

    private func diskMetricPill(label: String, value: String, dotColor: Color, palette: MolePalette) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(dotColor).frame(width: 6, height: 6)
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
            }
            Text(value)
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.textPrimary)
        }
    }

    private func quickCard(
        title: String,
        subtitle: String,
        sizeText: String,
        symbol: String,
        colors: [Color],
        risk: RiskLevel,
        target: NavigationPage
    ) -> some View {
        let palette = MolePalette(colorScheme: colorScheme)
        return Button {
            appState.selectedPage = target
        } label: {
            GlassCard(padding: 16, cornerRadius: 16, interactive: true) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        SquircleIcon(symbol: symbol, colors: colors, size: 34, iconScale: 0.46)
                        Spacer()
                        SafetyBadge(level: risk)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                        Text(subtitle)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }

                    HStack {
                        Text(sizeText)
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.accentCyan)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textMuted)
                    }
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func sectionSize(matching key: String, report: CleanPreviewReport?) -> String {
        guard let report else { return appState.cleanStore.isScanning ? "扫描中…" : "待扫描" }
        guard let sec = report.sections.first(where: { $0.title.localizedCaseInsensitiveContains(key) }) else {
            return appState.cleanStore.isScanning ? "扫描中…" : "0 B"
        }
        if sec.totalBytes > 0 {
            return ByteSizeParser.formatDecimal(sec.totalBytes, includePlus: sec.items.contains(where: \.wouldCleanOnly))
        }
        if appState.cleanStore.isScanning && sec.items.isEmpty && !sec.nothingToClean {
            return "扫描中…"
        }
        return sec.items.isEmpty ? "无需清理" : "\(sec.items.count) 项"
    }

    private func sectionSubtitle(matching key: String, report: CleanPreviewReport?) -> String {
        guard let report else { return "预览可清理缓存" }
        guard let sec = report.sections.first(where: { $0.title.localizedCaseInsensitiveContains(key) }) else {
            return appState.cleanStore.isScanning ? "正在扫描该分类…" : "暂无可清理项"
        }
        if appState.cleanStore.isScanning && sec.items.isEmpty && !sec.nothingToClean {
            return "正在扫描该分类…"
        }
        if sec.nothingToClean || sec.items.isEmpty {
            return "状态干净，无需清理"
        }
        return "\(sec.items.count) 个子分类 · \(sec.totalItemCount) 项"
    }

    private func localizedHealthSummary(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else {
            return "点击右上角「重新扫描」获取最新磁盘与健康评估。"
        }
        return MoleMessageLocalizer.localizeHealthMessage(raw)
    }

    // MARK: - Stage p21: Full Disk Access Banner

    private func fullDiskAccessBanner(palette: MolePalette) -> some View {
        let fda = appState.fullDiskAccessState
        let orangeColor = colorScheme == .dark ? Color(hex: 0xFF9838) : Color(hex: 0xD96B12)

        return GlassCard(padding: 18, cornerRadius: 18, accentTint: orangeColor) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    SquircleIcon(
                        symbol: "lock.shield.fill",
                        colors: [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)],
                        size: 36,
                        iconScale: 0.48
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("授予完全磁盘访问权限，扫描更完整")
                                .font(.system(size: 14.5, weight: .bold))
                                .foregroundStyle(palette.textPrimary)

                            Text(fda.needsReauthorizationHint ? "需重新授权" : "未授权")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(orangeColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(orangeColor.opacity(0.16)))
                                .fixedSize()
                        }

                        Text("没有权限时 Mole 扫描 ~/Library 里受保护的目录会漏掉一部分，清理预估偏小")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    Button {
                        appState.dismissFullDiskAccessBanner()
                    } label: {
                        Text("稍后")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(palette.bgSubtleSurface)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(palette.cardBorder, lineWidth: 1)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }

                if fda.needsReauthorizationHint {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(orangeColor)
                            .padding(.top, 1)
                        Text("更新后需要重新授权：系统按应用签名记录授权，应用更新后可能失效。请在列表里关闭再重新打开 MoleGUI（或删除后重新添加）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(orangeColor.opacity(colorScheme == .dark ? 0.13 : 0.10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(orangeColor.opacity(0.32), lineWidth: 1)
                            )
                    )
                }

                HStack(spacing: 10) {
                    Button {
                        appState.openFullDiskAccessSettings()
                    } label: {
                        Label("打开“完全磁盘访问权限”设置", systemImage: "gearshape.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                    .fixedSize()

                    Button {
                        appState.revealAppInFinder()
                    } label: {
                        Label("在访达中显示 App", systemImage: "folder")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()

                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
