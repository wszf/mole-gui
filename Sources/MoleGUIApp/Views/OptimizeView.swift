import MoleCore
import SwiftUI

struct OptimizeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState
    @State private var showRawLog = false

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let store = appState.optimizeStore

        VStack(spacing: 0) {
            MoleScrollContainer {
                VStack(alignment: .leading, spacing: 18) {
                    PageHeaderView(
                        title: "系统维护与优化",
                        subtitle: "通过 mo optimize --dry-run 诊断缩略图、图标服务、登录项、LaunchAgents 与数据库健康状态"
                    ) {
                        if store.isScanning || store.isExecuting {
                            Button {
                                store.cancel()
                            } label: {
                                Label("取消", systemImage: "xmark")
                            }
                            .buttonStyle(SecondaryGlassButtonStyle())
                        }
                        Button {
                            store.startDryRunScan()
                        } label: {
                            Label(store.isScanning ? "诊断中…" : "重新诊断", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(PrimaryGradientButtonStyle())
                        .disabled(store.isScanning || store.isExecuting)
                    }

                    if let done = store.executionCompleteMessage {
                        GlassCard(padding: 16, cornerRadius: 16, accentTint: palette.safe) {
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.system(size: 22))
                                    .foregroundStyle(palette.safe)
                                Text(done)
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(palette.textPrimary)
                                Spacer()
                            }
                        }
                    } else {
                        PreviewModeBanner(
                            message: "当前为只读诊断预览（mo optimize --dry-run）。确认后将仅执行用户级系统维护任务（自动跳过需 sudo 的底层项目），不删除个人文件。"
                        )
                    }

                    if store.isScanning || store.isExecuting {
                        GlassCard(padding: 16, cornerRadius: 16) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    MoleSpinner(size: 16)
                                    Text(store.isExecuting ? "正在执行系统优化…" : "正在检查系统服务与缓存状态…")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(palette.textPrimary)
                                    Spacer()
                                }
                                FlowingProgressBar()
                            }
                        }
                    }

                    if let report = store.report {
                        // Summary Bar
                        if report.systemSummary != nil || !report.diagnosisLines.isEmpty {
                            GlassCard(padding: 16, cornerRadius: 16, accentTint: palette.accentCyan) {
                                VStack(alignment: .leading, spacing: 8) {
                                    if let sys = report.systemSummary {
                                        Label(MoleMessageLocalizer.localizeOptimizeSystemSummary(sys), systemImage: "desktopcomputer")
                                            .font(.system(size: 13, weight: .semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(palette.textPrimary)
                                    }
                                    ForEach(report.diagnosisLines, id: \.self) { line in
                                        let isWarning = line.localizedCaseInsensitiveContains("bottleneck")
                                            || line.localizedCaseInsensitiveContains("pressure")
                                            || line.localizedCaseInsensitiveContains("detach")
                                        Label(
                                            MoleMessageLocalizer.localizeOptimizeDiagnosis(line),
                                            systemImage: isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
                                        )
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(isWarning ? palette.review : palette.safe)
                                    }
                                    if let sum = report.summaryLine {
                                        Text(MoleMessageLocalizer.localizeOptimizeSummaryLine(sum))
                                            .font(.system(size: 12))
                                            .monospacedDigit()
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        // Tasks List
                        GlassCard(padding: 18, cornerRadius: 18) {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack {
                                    Text("维护检查项（共 \(report.tasks.count) 项）")
                                        .font(.system(size: 15.5, weight: .bold))
                                        .foregroundStyle(palette.textPrimary)
                                    Spacer()
                                    Text("可执行 \(report.wouldApplyCount) 项")
                                        .font(.system(size: 13, weight: .bold))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.accentCyan)
                                }
                                Divider().overlay(palette.cardBorder)

                                VStack(spacing: 8) {
                                    ForEach(report.tasks) { task in
                                        HStack(spacing: 12) {
                                            Image(systemName: iconForState(task.state))
                                                .foregroundStyle(colorForState(task.state, palette: palette))
                                                .frame(width: 18)
                                            VStack(alignment: .leading, spacing: 2) {
                                                let localizedTitle = MoleMessageLocalizer.localizeOptimizeSection(task.section)
                                                HStack(spacing: 6) {
                                                    Text(localizedTitle)
                                                        .font(.system(size: 13, weight: .bold))
                                                        .foregroundStyle(palette.textPrimary)
                                                    if localizedTitle != task.section {
                                                        Text(task.section)
                                                            .font(.system(size: 10.5))
                                                            .foregroundStyle(palette.textMuted)
                                                    }
                                                }
                                                Text(MoleMessageLocalizer.localizeOptimizeDetail(task.detail))
                                                    .font(.system(size: 12))
                                                    .foregroundStyle(palette.textSecondary)
                                                    .fixedSize(horizontal: false, vertical: true)
                                            }
                                            Spacer()
                                            Text(task.state.label)
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(colorForState(task.state, palette: palette))
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(
                                                    Capsule().fill(colorForState(task.state, palette: palette).opacity(0.15))
                                                )
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 9)
                                        .background(
                                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                .fill(palette.bgSubtleSurface.opacity(0.6))
                                        )
                                    }
                                }
                            }
                        }
                    }

                    TerminalLogCard(
                        title: "Mole Optimize 原始输出日志",
                        logText: store.liveLog,
                        isRunning: store.isScanning || store.isExecuting,
                        isExpanded: $showRawLog
                    )
                }
                .padding(26)
            }

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("可执行的优化任务")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                    Text(store.report.map { "\($0.wouldApplyCount) 项" } ?? "--")
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary)
                }
                Spacer()
                Button {
                    guard let req = store.buildConfirmationRequest() else { return }
                    appState.requestConfirmation(req) {
                        showRawLog = true
                        appState.optimizeStore.executeConfirmedOptimize {
                            Task { await appState.statusStore.refreshOnce() }
                        }
                    }
                } label: {
                    Label("执行用户级优化…", systemImage: "bolt.shield.fill")
                }
                .buttonStyle(PrimaryGradientButtonStyle())
                .disabled(store.isScanning || store.isExecuting || (store.report?.wouldApplyCount ?? 0) == 0)
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) { Divider().overlay(palette.cardBorder) }
        }
    }

    private func iconForState(_ state: OptimizeTaskState) -> String {
        switch state {
        case .willApply: return "bolt.circle.fill"
        case .healthy: return "checkmark.circle.fill"
        case .attention: return "exclamationmark.circle.fill"
        case .skippedOrUnavailable: return "minus.circle.fill"
        }
    }

    private func colorForState(_ state: OptimizeTaskState, palette: MolePalette) -> Color {
        switch state {
        case .willApply: return palette.accentCyan
        case .healthy: return palette.safe
        case .attention: return palette.review
        case .skippedOrUnavailable: return palette.textMuted
        }
    }
}
