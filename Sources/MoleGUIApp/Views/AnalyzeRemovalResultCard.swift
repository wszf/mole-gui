import MoleCore
import SwiftUI

/// Post-Trash result card for Disk Analysis (p6-style glass celebration + Reveal in Trash + Undo).
struct AnalyzeRemovalResultCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let result: AnalyzeRemovalResult
    let restoreResult: TrashRestoreResult?
    let isRestoring: Bool
    let isRefreshingMap: Bool
    let onRevealInTrash: () -> Void
    let onUndoRestore: () -> Void
    let onDismiss: () -> Void

    @State private var celebrateScale: CGFloat = 0.90
    @State private var showDetails = false

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let accentTint = (result.failed.isEmpty && !result.wasCancelled) ? palette.safe : palette.review

        GlassCard(padding: 20, cornerRadius: 18, accentTint: accentTint) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 16) {
                    SquircleIcon(
                        symbol: "trash.fill",
                        colors: (result.failed.isEmpty && !result.wasCancelled)
                            ? [Color(hex: 0x22B573), Color(hex: 0x3DD6F5)]
                            : [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)],
                        size: 52,
                        iconScale: 0.48
                    )
                    .scaleEffect(reduceMotion ? 1.0 : celebrateScale)
                    .onAppear {
                        guard !reduceMotion else { return }
                        celebrateScale = 0.85
                        withAnimation(.spring(response: 0.5, dampingFraction: 0.62)) {
                            celebrateScale = 1.0
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(result.wasCancelled ? "已取消 · 已移入 \(result.movedCount) 项" : "已移至废纸篓")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle((result.failed.isEmpty && !result.wasCancelled) ? palette.safe : palette.review)

                            Text("可恢复")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(palette.accentCyan)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(palette.accentCyan.opacity(0.15)))

                            if isRefreshingMap {
                                HStack(spacing: 5) {
                                    MoleSpinner(size: 11)
                                    Text("正在刷新当前空间视图…")
                                        .font(.system(size: 11))
                                        .foregroundStyle(palette.textMuted)
                                }
                            }
                        }

                        Text("已移入废纸篓 \(result.movedBytesText)")
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)

                        HStack(spacing: 14) {
                            Text("成功 \(result.movedCount) 项")
                            if !result.skipped.isEmpty {
                                Text("跳过 \(result.skipped.count) 项")
                                    .foregroundStyle(palette.review)
                            }
                            if !result.failed.isEmpty {
                                Text("失败 \(result.failed.count) 项")
                                    .foregroundStyle(palette.caution)
                            }
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                    }

                    Spacer(minLength: 8)
                }

                // Trash space-release explanation
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.accentCyan)
                    Text("已移到废纸篓，清空废纸篓后才会真正释放磁盘空间；当前磁盘分析视图与侧栏空间已自动刷新。")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.accentCyan.opacity(colorScheme == .dark ? 0.14 : 0.10))
                )

                // Action buttons row
                HStack(spacing: 10) {
                    if result.canRevealInTrash {
                        Button {
                            onRevealInTrash()
                        } label: {
                            Label("在废纸篓中显示", systemImage: "trash")
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .fixedSize()
                    }

                    if result.canUndo && restoreResult == nil {
                        Button {
                            onUndoRestore()
                        } label: {
                            Label(isRestoring ? "正在放回…" : "撤销", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .fixedSize()
                        .disabled(isRestoring)
                    }

                    Button {
                        onDismiss()
                    } label: {
                        Label("完成", systemImage: "checkmark")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()

                    Spacer(minLength: 0)
                }

                // Undo restore feedback banner
                if let restore = restoreResult {
                    HStack(spacing: 8) {
                        Image(systemName: restore.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(restore.failures.isEmpty ? palette.safe : palette.review)
                        Text(
                            restore.failures.isEmpty
                                ? "已成功撤销：\(restore.restoredPaths.count) 项已从废纸篓放回原路径。"
                                : "已放回 \(restore.restoredPaths.count) 项，另有 \(restore.failures.count) 项未能放回。"
                        )
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill((restore.failures.isEmpty ? palette.safe : palette.review).opacity(0.14))
                    )
                }

                // Expandable moved / skipped / failed items list
                let detailCount = result.trashRecords.count + result.skipped.count + result.failed.count
                if detailCount > 0 {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            showDetails.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: showDetails ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text("查看本次操作明细（共 \(detailCount) 项）")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(palette.textSecondary)
                        }
                        .buttonStyle(.plain)

                        if showDetails {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(result.trashRecords.prefix(20)) { rec in
                                    HStack(spacing: 8) {
                                        Text("已移入")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(palette.safe)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Capsule().fill(palette.safe.opacity(0.15)))
                                        Text(rec.originalPath)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(palette.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(rec.sizeDisplay)
                                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                }
                                ForEach(result.skipped.prefix(20)) { entry in
                                    HStack(spacing: 8) {
                                        Text("跳过")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(palette.review)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Capsule().fill(palette.review.opacity(0.15)))
                                        Text(entry.displayPath)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(palette.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(entry.reason)
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.textSecondary)
                                            .lineLimit(1)
                                    }
                                }
                                ForEach(result.failed.prefix(20)) { entry in
                                    HStack(spacing: 8) {
                                        Text("失败")
                                            .font(.system(size: 10.5, weight: .semibold))
                                            .foregroundStyle(palette.caution)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Capsule().fill(palette.caution.opacity(0.15)))
                                        Text(entry.displayPath)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(palette.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer()
                                        Text(entry.error)
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.caution)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            .padding(10)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(palette.bgSubtleSurface)
                            )
                        }
                    }
                }
            }
        }
    }
}
