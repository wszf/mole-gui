import MoleCore
import SwiftUI

struct HistoryView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case sessions = "操作会话"
        case deletions = "删除明细"
        var id: String { rawValue }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState
    @State private var selectedTab: Tab = .sessions

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let store = appState.historyStore
        let snap = store.snapshot

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeaderView(
                    title: "清理历史记录",
                    subtitle: "查看 mo history --json 记录的近期扫描、清理会话与具体删除日志"
                ) {
                    Picker("历史视图", selection: $selectedTab) {
                        ForEach(Tab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 190)

                    Button {
                        store.load()
                    } label: {
                        Label(store.isLoading ? "加载中…" : "刷新", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                    .disabled(store.isLoading)
                }

                if let error = store.errorMessage {
                    GlassCard(padding: 14, cornerRadius: 14, accentTint: palette.caution) {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.caution)
                    }
                }

                if let snap {
                    // Summary Cards
                    HStack(spacing: 14) {
                        summaryMetricCard("最近会话数", "\(snap.sessions.count)", symbol: "clock.arrow.circlepath", color: palette.accentEnd, palette: palette)
                        summaryMetricCard("删除记录条数", "\(snap.deletions.count)", symbol: "trash", color: palette.accentCyan, palette: palette)
                        GlassCard(padding: 16, cornerRadius: 16) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("日志文件位置")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(palette.textSecondary)
                                    Text(snap.logs.operations.isEmpty ? "~/Library/Logs/mole" : snap.logs.operations)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                Spacer()
                                if !snap.logs.operations.isEmpty {
                                    Button("打开目录") {
                                        TerminalHandoff.revealInFinder(path: snap.logs.operations)
                                    }
                                    .buttonStyle(SecondaryGlassButtonStyle())
                                }
                            }
                        }
                    }

                    if selectedTab == .sessions {
                        GlassCard(padding: 18, cornerRadius: 18) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("近期操作会话")
                                    .font(.system(size: 15.5, weight: .bold))
                                    .foregroundStyle(palette.textPrimary)
                                Divider().overlay(palette.cardBorder)

                                if snap.sessions.isEmpty {
                                    Text("暂无操作会话记录")
                                        .font(.system(size: 13))
                                        .foregroundStyle(palette.textSecondary)
                                        .padding(.vertical, 20)
                                } else {
                                    VStack(spacing: 8) {
                                        ForEach(snap.sessions) { session in
                                            sessionRow(session: session, palette: palette)
                                        }
                                    }
                                }
                            }
                        }
                    } else {
                        GlassCard(padding: 18, cornerRadius: 18) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("文件删除明细")
                                    .font(.system(size: 15.5, weight: .bold))
                                    .foregroundStyle(palette.textPrimary)
                                Divider().overlay(palette.cardBorder)

                                if snap.deletions.isEmpty {
                                    VStack(spacing: 8) {
                                        Image(systemName: "shield.checkered")
                                            .font(.system(size: 28))
                                            .foregroundStyle(palette.safe)
                                        Text("近期无文件删除记录")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(palette.textPrimary)
                                        Text("预览模式（dry-run）不会产生任何删除记录。")
                                            .font(.system(size: 12.5))
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 24)
                                } else {
                                    VStack(spacing: 7) {
                                        ForEach(snap.deletions) { del in
                                            HStack(spacing: 12) {
                                                Text(del.action.isEmpty ? "removed" : del.action)
                                                    .font(.system(size: 11, weight: .bold))
                                                    .foregroundStyle(palette.accentOrange)
                                                    .padding(.horizontal, 7)
                                                    .padding(.vertical, 3)
                                                    .background(Capsule().fill(palette.accentOrange.opacity(0.14)))
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(del.path)
                                                        .font(.system(size: 12, design: .monospaced))
                                                        .foregroundStyle(palette.textPrimary)
                                                        .lineLimit(1)
                                                        .truncationMode(.middle)
                                                    Text("\(del.timestamp) · \(del.command)")
                                                        .font(.system(size: 11))
                                                        .foregroundStyle(palette.textMuted)
                                                }
                                                Spacer()
                                                Text(del.size)
                                                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                                    .monospacedDigit()
                                                    .foregroundStyle(palette.textPrimary)
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(RoundedRectangle(cornerRadius: 10).fill(palette.bgSubtleSurface.opacity(0.6)))
                                        }
                                    }
                                }
                            }
                        }
                    }
                } else if store.isLoading {
                    GlassCard(padding: 36, cornerRadius: 18) {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("正在读取历史记录…")
                                .font(.system(size: 13.5))
                                .foregroundStyle(palette.textSecondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(26)
        }
    }

    private func summaryMetricCard(_ label: String, _ value: String, symbol: String, color: Color, palette: MolePalette) -> some View {
        GlassCard(padding: 16, cornerRadius: 16) {
            HStack(spacing: 12) {
                SquircleIcon(symbol: symbol, colors: [color, color.opacity(0.7)], size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                    Text(value)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary)
                }
                Spacer()
            }
        }
        .frame(width: 210)
    }

    private func sessionRow(session: HistorySession, palette: MolePalette) -> some View {
        let isDryRun = session.command.contains("dry-run")
        return HStack(spacing: 12) {
            Text(session.command)
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(isDryRun ? palette.accentCyan : palette.accentEnd)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill((isDryRun ? palette.accentCyan : palette.accentEnd).opacity(0.15))
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(session.startedAt)
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(palette.textPrimary)
                Text("操作 \(session.operationCount) · 移除 \(session.actions.removed) · 废纸篓 \(session.actions.trashed) · 跳过 \(session.actions.skipped)")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(palette.textMuted)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(session.size)
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(palette.textPrimary)
                Text("\(session.items) 项")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(palette.textSecondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.bgSubtleSurface.opacity(0.6))
        )
    }
}
