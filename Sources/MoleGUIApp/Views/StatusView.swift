import MoleCore
import SwiftUI

struct StatusView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState
    @State private var autoRefresh = true

    private let gridColumns = [
        GridItem(.flexible(), spacing: 16),
        GridItem(.flexible(), spacing: 16),
    ]

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let store = appState.statusStore
        let snap = store.snapshot

        MoleScrollContainer {
            VStack(alignment: .leading, spacing: 18) {
                PageHeaderView(
                    title: "系统状态监控",
                    subtitle: "实时读取 mo status --json 的硬件健康、CPU 核心负载、内存、磁盘、网络与电池指标"
                ) {
                    MoleToggleChip(title: "自动刷新 (3s)", isOn: $autoRefresh)

                    Button {
                        Task { await store.refreshOnce() }
                    } label: {
                        Label(store.isLoading ? "刷新中…" : "立即刷新", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                    .disabled(store.isLoading)
                }

                if let error = store.errorMessage {
                    GlassCard(padding: 14, cornerRadius: 14, accentTint: palette.caution) {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.caution)
                    }
                }

                if let snap {
                    // Top Health & System Summary Banner
                    GlassCard(padding: 20, cornerRadius: 20, accentTint: palette.accentEnd) {
                        HStack(spacing: 22) {
                            let score = snap.healthScore
                            let scoreColor = score >= 80 ? palette.safe : (score >= 60 ? palette.review : palette.caution)
                            ZStack {
                                Circle().stroke(scoreColor.opacity(0.18), lineWidth: 9)
                                Circle()
                                    .trim(from: 0, to: CGFloat(min(max(score, 0), 100)) / 100.0)
                                    .stroke(scoreColor, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                VStack(spacing: 0) {
                                    Text("\(score)")
                                        .font(.system(size: 26, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.textPrimary)
                                    Text("健康分")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(palette.textSecondary)
                                }
                            }
                            .frame(width: 82, height: 82)

                            VStack(alignment: .leading, spacing: 6) {
                                Text(snap.host.isEmpty ? "本机 Mac" : snap.host)
                                    .font(.system(size: 18, weight: .bold, design: .rounded))
                                    .foregroundStyle(palette.textPrimary)
                                Text(localizedHealthMsg(snap.healthScoreMsg))
                                    .font(.system(size: 13))
                                    .foregroundStyle(palette.textSecondary)
                                HStack(spacing: 16) {
                                    Label(snap.hardware.osVersion.isEmpty ? snap.platform : snap.hardware.osVersion, systemImage: "desktopcomputer")
                                    Label("已运行 \(snap.uptime)", systemImage: "clock")
                                    Label("\(snap.procs) 进程", systemImage: "cpu.fill")
                                    if let gpu = snap.gpu.first, !gpu.name.isEmpty {
                                        Label("\(gpu.name) (\(gpu.coreCount)核 GPU)", systemImage: "sparkles")
                                    }
                                }
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(palette.textMuted)
                            }
                            Spacer()
                        }
                    }

                    // 2-Column Telemetry Cards
                    LazyVGrid(columns: gridColumns, spacing: 16) {
                        cpuCard(snap: snap, palette: palette)
                        memoryCard(snap: snap, palette: palette)
                        diskCard(snap: snap, palette: palette)
                        networkCard(snap: snap, palette: palette)
                        batteryThermalCard(snap: snap, palette: palette)
                        topProcessesCard(snap: snap, palette: palette)
                    }
                } else {
                    GlassCard(padding: 36, cornerRadius: 18) {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("正在采集系统状态快照…")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(26)
        }
        .onAppear {
            if autoRefresh {
                appState.statusStore.startLivePolling(intervalSeconds: 3.0)
            }
        }
        .onDisappear {
            appState.statusStore.stopLivePolling()
        }
        .onChange(of: autoRefresh) { _, enabled in
            if enabled {
                appState.statusStore.startLivePolling(intervalSeconds: 3.0)
            } else {
                appState.statusStore.stopLivePolling()
            }
        }
    }

    // MARK: - CPU Card with Per-Core Mini Bars

    private func cpuCard(snap: StatusSnapshot, palette: MolePalette) -> some View {
        GlassCard(padding: 18, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SquircleIcon(symbol: "cpu", colors: [Color(hex: 0x373AAA), Color(hex: 0x3DD6F5)], size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("处理器 CPU")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        Text("\(snap.cpu.coreCount) 核心（\(snap.cpu.pCoreCount)P + \(snap.cpu.eCoreCount)E）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Text(String(format: "%.1f%%", snap.cpu.usage))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(snap.cpu.usage > 85 ? palette.accentOrange : palette.accentCyan)
                }

                // Per-Core Mini Vertical Bars
                VStack(alignment: .leading, spacing: 6) {
                    Text("单核实时负载")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.textMuted)

                    HStack(alignment: .bottom, spacing: 5) {
                        ForEach(Array(snap.cpu.perCore.enumerated()), id: \.offset) { idx, pct in
                            let safePct = pct.isFinite ? pct : 0
                            let clamped = min(max(safePct / 100.0, 0.04), 1.0)
                            let isHigh = safePct >= 80
                            VStack(spacing: 3) {
                                GeometryReader { g in
                                    let h = (g.size.height.isFinite && g.size.height > 0) ? g.size.height : 0
                                    VStack {
                                        Spacer(minLength: 0)
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(
                                                LinearGradient(
                                                    colors: isHigh
                                                        ? [palette.accentOrange, Color(hex: 0xFFB020)]
                                                        : [palette.accentCyan, palette.accentEnd],
                                                    startPoint: .top,
                                                    endPoint: .bottom
                                                )
                                            )
                                            .frame(height: min(h, max(h > 0 ? 4 : 0, h * clamped)))
                                    }
                                }
                                .frame(height: 68)
                                .background(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .fill(palette.bgSubtleSurface)
                                )

                                Text("\(idx + 1)")
                                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(palette.textMuted)
                            }
                        }
                    }
                }

                HStack {
                    Text(String(format: "负载均值：%.2f · %.2f · %.2f", snap.cpu.load1, snap.cpu.load5, snap.cpu.load15))
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                }
            }
        }
    }

    // MARK: - Memory Card

    private func memoryCard(snap: StatusSnapshot, palette: MolePalette) -> some View {
        let mem = snap.memory
        let pct = min(max(mem.usedPercent / 100.0, 0), 1)
        return GlassCard(padding: 18, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SquircleIcon(symbol: "memorychip", colors: [Color(hex: 0x7A49F8), Color(hex: 0xC855D8)], size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("内存 Memory")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        Text("总容量 \(ByteSizeParser.formatDecimal(mem.total))")
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Text(String(format: "%.1f%%", mem.usedPercent))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(mem.usedPercent > 85 ? palette.accentOrange : palette.textPrimary)
                }

                FlowingProgressBar(progress: pct)

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    metricTile("已使用", ByteSizeParser.formatDecimal(mem.used), palette: palette)
                    metricTile("可用内存", ByteSizeParser.formatDecimal(mem.available), palette: palette)
                    metricTile("文件缓存", ByteSizeParser.formatDecimal(mem.cached), palette: palette)
                    metricTile("交换空间 Swap", ByteSizeParser.formatDecimal(mem.swapUsed), palette: palette)
                }
            }
        }
    }

    // MARK: - Disk Card

    private func diskCard(snap: StatusSnapshot, palette: MolePalette) -> some View {
        GlassCard(padding: 18, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SquircleIcon(symbol: "internaldrive.fill", colors: [Color(hex: 0x2B7BFF), Color(hex: 0x3DD6F5)], size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("磁盘与存储")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        Text(String(format: "I/O 读 %.1f MB/s · 写 %.1f MB/s", snap.diskIO.readRate, snap.diskIO.writeRate))
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                }

                ForEach(snap.disks) { disk in
                    let pct = min(max(disk.usedPercent / 100.0, 0), 1)
                    let isCrit = pct >= 0.90
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(disk.mount == "/" ? "系统卷 (\(disk.fstype.uppercased()))" : disk.mount)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                            if disk.isReadOnlyExternal {
                                Text("外接·只读")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(palette.review)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(palette.review.opacity(0.16)))
                            }
                            Spacer()
                            Text("\(ByteSizeParser.formatDecimal(disk.free)) 可用 / \(ByteSizeParser.formatDecimal(disk.total))")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(isCrit ? palette.accentOrange : palette.textSecondary)
                        }

                        GeometryReader { g in
                            let w = (g.size.width.isFinite && g.size.width > 0) ? g.size.width : 0
                            let safePct = pct.isFinite ? min(max(pct, 0), 1) : 0
                            ZStack(alignment: .leading) {
                                Capsule().fill(palette.bgSubtleSurface)
                                Capsule()
                                    .fill(
                                        isCrit
                                            ? LinearGradient(colors: [Color(hex: 0xFF8A2B), palette.accentOrange], startPoint: .leading, endPoint: .trailing)
                                            : LinearGradient(colors: [palette.accentStart, palette.accentCyan], startPoint: .leading, endPoint: .trailing)
                                    )
                                    .frame(width: min(w, max(w > 0 ? 8 : 0, w * safePct)))
                            }
                        }
                        .frame(height: 8)

                        HStack(spacing: 12) {
                            Text("已用 \(String(format: "%.1f%%", disk.usedPercent))")
                            Text("可清除 \(ByteSizeParser.formatDecimal(disk.purgeable))")
                            if !disk.smartStatus.isEmpty {
                                Text("SMART: \(disk.smartStatus)")
                            }
                        }
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(palette.textMuted)
                    }
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(palette.bgSubtleSurface.opacity(0.65))
                    )
                }
            }
        }
    }

    // MARK: - Network Card

    private func networkCard(snap: StatusSnapshot, palette: MolePalette) -> some View {
        GlassCard(padding: 18, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SquircleIcon(symbol: "network", colors: [Color(hex: 0x16A394), Color(hex: 0x3DD6F5)], size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("网络接口")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        if let proxy = snap.proxy, proxy.enabled {
                            Text("代理已开启：\(proxy.type) \(proxy.host)")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.accentCyan)
                        } else {
                            Text("实时网卡吞吐量")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    Spacer()
                }

                let activeInterfaces = snap.network.filter { !$0.ip.isEmpty || $0.rxRateMBs > 0 || $0.txRateMBs > 0 }
                let shown = activeInterfaces.isEmpty ? Array(snap.network.prefix(3)) : activeInterfaces
                ForEach(shown) { iface in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(iface.name)
                                .font(.system(size: 13, weight: .bold, design: .monospaced))
                                .foregroundStyle(palette.textPrimary)
                            Text(iface.ip.isEmpty ? "无 IP 地址" : iface.ip)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.textMuted)
                        }
                        Spacer()
                        HStack(spacing: 14) {
                            Label(String(format: "%.2f MB/s", iface.rxRateMBs), systemImage: "arrow.down")
                                .foregroundStyle(palette.accentCyan)
                            Label(String(format: "%.2f MB/s", iface.txRateMBs), systemImage: "arrow.up")
                                .foregroundStyle(palette.accentEnd)
                        }
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(palette.bgSubtleSurface.opacity(0.6))
                    )
                }
            }
        }
    }

    // MARK: - Battery & Thermal Card

    private func batteryThermalCard(snap: StatusSnapshot, palette: MolePalette) -> some View {
        let bat = snap.batteries.first
        let thermal = snap.thermal
        return GlassCard(padding: 18, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SquircleIcon(symbol: "battery.100percent.bolt", colors: [Color(hex: 0x22B573), Color(hex: 0x38D9A9)], size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("电池与功耗")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        Text(bat.map { "状态：\($0.status) · 健康：\($0.health)" } ?? "台式机或无电池信息")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    if let bat {
                        Text("\(Int(bat.percent.rounded()))%")
                            .font(.system(size: 26, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.safe)
                    }
                }

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                    metricTile("循环次数", bat.map { "\($0.cycleCount) 次" } ?? "--", palette: palette)
                    metricTile("最大容量", bat.map { String(format: "%.0f%%", $0.capacity) } ?? "--", palette: palette)
                    metricTile("整机功耗", thermal.map { String(format: "%.1f W", $0.systemPower) } ?? "--", palette: palette)
                    metricTile("电池温度", thermal.map { $0.batteryTemp > 0 ? String(format: "%.1f °C", $0.batteryTemp) : "--" } ?? "--", palette: palette)
                }
            }
        }
    }

    // MARK: - Top Processes Card

    private func topProcessesCard(snap: StatusSnapshot, palette: MolePalette) -> some View {
        GlassCard(padding: 18, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SquircleIcon(symbol: "list.bullet.rectangle.portrait", colors: [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)], size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("高负载进程")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        Text(snap.zombieCount > 0 ? "检测到 \(snap.zombieCount) 个僵尸进程" : "按 CPU 占用排序")
                            .font(.system(size: 11.5))
                            .foregroundStyle(snap.zombieCount > 0 ? palette.review : palette.textSecondary)
                    }
                    Spacer()
                }

                VStack(spacing: 6) {
                    ForEach(snap.topProcesses.prefix(5)) { proc in
                        HStack {
                            Text(proc.name)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            Text("PID \(String(proc.pid))")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(palette.textMuted)
                            Spacer()
                            Text(ByteSizeParser.formatDecimal(proc.memoryBytes))
                                .font(.system(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 68, alignment: .trailing)
                            Text(String(format: "%.1f%%", proc.cpu))
                                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(proc.cpu >= 100 ? palette.accentOrange : palette.accentCyan)
                                .frame(width: 58, alignment: .trailing)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(palette.bgSubtleSurface.opacity(0.6))
                        )
                    }
                }
            }
        }
    }

    private func metricTile(_ label: String, _ value: String, palette: MolePalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(palette.textMuted)
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.textPrimary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.bgSubtleSurface.opacity(0.65))
        )
    }

    private func localizedHealthMsg(_ raw: String) -> String {
        guard !raw.isEmpty else { return "系统运行正常" }
        return raw
            .replacingOccurrences(of: "Disk Almost Full", with: "磁盘空间告急")
            .replacingOccurrences(of: "Restart Recommended", with: "建议适时重启系统")
            .replacingOccurrences(of: "High Memory Usage", with: "内存占用偏高")
            .replacingOccurrences(of: "High CPU Usage", with: "CPU 负载偏高")
            .replacingOccurrences(of: "Good:", with: "良好：")
            .replacingOccurrences(of: "Fair:", with: "一般：")
            .replacingOccurrences(of: "Poor:", with: "需关注：")
            .replacingOccurrences(of: "Excellent", with: "状态极佳")
    }
}
