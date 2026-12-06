import AppKit
import MoleCore
import SwiftUI

/// Self-contained post-cleanup celebration / result card for selective cleanup (p7).
/// Supports Trash mode ("已移到废纸篓，清空废纸篓后才会释放空间", Reveal in Trash, Undo),
/// permanent deletion mode, and expandable skipped/failed details.
struct CleanSelectionResultCard: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let result: CleanSelectionResult
    let restoreResult: TrashRestoreResult?
    let isRestoring: Bool
    let isBackgroundRescanning: Bool
    let onRevealInTrash: () -> Void
    let onUndoRestore: () -> Void
    var onEmptyTrash: (() -> Void)? = nil
    let onRescan: () -> Void

    @State private var celebrateScale: CGFloat = 0.90
    @State private var showDetails = false

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let accentTint = result.failed.isEmpty ? palette.safe : palette.review

        GlassCard(padding: 20, cornerRadius: 20, accentTint: accentTint) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 18) {
                    SquircleIcon(
                        symbol: result.mode == .moveToTrash ? "trash.fill" : "checkmark.seal.fill",
                        colors: result.failed.isEmpty
                            ? [Color(hex: 0x22B573), Color(hex: 0x3DD6F5)]
                            : [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)],
                        size: 54,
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
                            Text(headerTitle)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle((result.failed.isEmpty && !result.wasCancelled) ? palette.safe : palette.review)
                            if result.mode == .permanentDelete {
                                Text("永久删除 · 不进废纸篓 · 不可撤销")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(palette.accentOrange)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(palette.accentOrange.opacity(0.15)))
                            }
                            if result.wasCancelled {
                                Text("已取消 · 其余项目已保留")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(palette.review)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(palette.review.opacity(0.16)))
                            }
                            if isBackgroundRescanning {
                                HStack(spacing: 5) {
                                    MoleSpinner(size: 11)
                                    Text("正在后台刷新列表…")
                                        .font(.system(size: 11))
                                        .foregroundStyle(palette.textMuted)
                                }
                            }
                        }

                        Text(heroText)
                            .font(.system(size: 32, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)

                        HStack(spacing: 14) {
                            Text("已处理 \(result.movedCount) 项")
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

                    Spacer()
                }

                // Trash space-release note
                if result.mode == .moveToTrash {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.accentCyan)
                        Text("已移到废纸篓，清空废纸篓后才会释放空间")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(palette.accentCyan.opacity(colorScheme == .dark ? 0.14 : 0.10))
                    )
                }

                // Single-line action row (never wraps button labels)
                HStack(spacing: 10) {
                    if result.mode == .moveToTrash {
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
                            Label(isRestoring ? "正在放回…" : "撤销（从废纸篓放回）", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .fixedSize()
                        .disabled(isRestoring)
                    }

                    if result.mode == .moveToTrash && restoreResult == nil && result.movedCount > 0, let onEmptyTrash {
                        Button {
                            onEmptyTrash()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "trash.slash")
                                    .font(.system(size: 11.5, weight: .semibold))
                                Text("清空废纸篓…")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(palette.accentOrange)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7.5)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(palette.accentOrange.opacity(colorScheme == .dark ? 0.14 : 0.10))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(palette.accentOrange.opacity(0.38), lineWidth: 1)
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                        .fixedSize()
                    }

                    Button {
                        onRescan()
                    } label: {
                        Label("重新扫描", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()

                    Spacer()
                }

                // Restore status banner
                if let restore = restoreResult {
                    HStack(spacing: 8) {
                        Image(systemName: restore.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(restore.failures.isEmpty ? palette.safe : palette.review)
                        Text(
                            restore.failures.isEmpty
                                ? "已成功从废纸篓放回 \(restore.restoredPaths.count) 项至原路径。"
                                : "已放回 \(restore.restoredPaths.count) 项，另有 \(restore.failures.count) 项未能自动放回。"
                        )
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill((restore.failures.isEmpty ? palette.safe : palette.review).opacity(0.14))
                    )
                }

                // Expandable skipped & failed details
                if !result.skipped.isEmpty || !result.failed.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Button {
                            showDetails.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: showDetails ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10.5, weight: .bold))
                                Text("查看跳过与失败明细（共 \(result.skipped.count + result.failed.count) 项）")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .foregroundStyle(palette.textSecondary)
                        }
                        .buttonStyle(.plain)

                        if showDetails {
                            VStack(alignment: .leading, spacing: 4) {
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

    private var headerTitle: String {
        if result.wasCancelled {
            return "已取消 · 已处理 \(result.movedCount) 项"
        }
        switch result.mode {
        case .moveToTrash:
            return "所选项目已移至废纸篓"
        case .permanentDelete:
            return "逐项清理完成"
        }
    }

    private var heroText: String {
        switch result.mode {
        case .moveToTrash:
            return "已移入废纸篓 \(result.movedBytesText)"
        case .permanentDelete:
            return "已释放 \(result.movedBytesText)"
        }
    }
}
