import MoleCore
import SwiftUI

/// Review sheet listing all items marked for removal during the current Disk Analysis session (Stage p12).
/// Displays full paths, sizes, kind icons, per-item unmark, clear all, combined total,
/// and the primary 「移到废纸篓…」 button leading to the shared `ConfirmationSheetView`.
struct AnalyzeReviewSheet: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var store: AnalyzeStore

    let onClose: () -> Void
    let onRequestMoveToTrash: () -> Void
    let onRequestPermanentDelete: () -> Void

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let items = store.markedItems

        VStack(alignment: .leading, spacing: 14) {
            // Header
            HStack(alignment: .center, spacing: 14) {
                SquircleIcon(
                    symbol: "trash.fill",
                    colors: [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)],
                    size: 44,
                    iconScale: 0.48
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text("待删除审核清单")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                    Text("已标记 \(store.markedCount) 项 · 共 \(store.markedTotalDisplay)（已自动去重合并父子目录）")
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(palette.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(palette.bgSubtleSurface))
                }
                .buttonStyle(.plain)
                .help("关闭")
            }

            // Trash safety banner
            HStack(spacing: 9) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(palette.accentCyan)
                Text("推荐「移到废纸篓」（可随时撤销还原，清空废纸篓后释放空间）；如确认无需保留，也可选择「永久删除…」直接释放磁盘空间。")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(palette.accentCyan.opacity(colorScheme == .dark ? 0.14 : 0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(palette.accentCyan.opacity(0.30), lineWidth: 1)
                    )
            )

            // Marked items list
            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(palette.textMuted)
                    Text("暂无待删除项目")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text("在矩形树图或列表中悬停/选中项目并按空格键即可标记")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 40)
            } else {
                let listHeight = min(310, max(96, CGFloat(items.count) * 72 + 24))
                MoleScrollContainer {
                    VStack(spacing: 8) {
                        ForEach(items) { item in
                            markedItemRow(item: item, palette: palette)
                        }
                    }
                    .padding(10)
                }
                .frame(height: listHeight)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(palette.bgSubtleSurface.opacity(colorScheme == .dark ? 0.65 : 0.85))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(palette.cardBorder, lineWidth: 1)
                        )
                )
            }

            Divider().overlay(palette.cardBorder)

            // Footer summary + actions
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("合计 \(store.markedCount) 项")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                    Text(store.markedTotalDisplay)
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.review)
                }

                if !items.isEmpty {
                    Button {
                        store.clearAllMarks()
                    } label: {
                        Label("清空全部", systemImage: "xmark.bin")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                }

                Spacer(minLength: 8)

                Button("返回") {
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(SecondaryGlassButtonStyle())
                .fixedSize()

                Button {
                    onRequestPermanentDelete()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "trash.slash.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text("永久删除…")
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(items.isEmpty ? palette.textMuted : palette.accentOrange)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(palette.accentOrange.opacity(colorScheme == .dark ? 0.14 : 0.10))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(palette.accentOrange.opacity(0.45), lineWidth: 1)
                            )
                    )
                }
                .buttonStyle(.plain)
                .fixedSize()
                .disabled(items.isEmpty)
                .help("跳过废纸篓永久删除所选路径（需要独立二次确认，无法恢复）")

                Button {
                    onRequestMoveToTrash()
                } label: {
                    Label("移到废纸篓…", systemImage: "trash.fill")
                }
                .buttonStyle(PrimaryGradientButtonStyle())
                .fixedSize()
                .disabled(items.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 680)
        .background(palette.bgCardElevated)
    }

    private func markedItemRow(item: MarkedDiskItem, palette: MolePalette) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(palette.review.opacity(0.18))
                Image(systemName: item.isDir ? "folder.fill" : "doc.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(palette.review)
            }
            .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)

                    Text(item.isDir ? "文件夹" : "文件")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.review)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(palette.review.opacity(0.15)))

                    if item.scanStatus != .complete {
                        Text(item.scanStatus.displayName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(palette.bgCard))
                    }
                }

                Text(item.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(item.path)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(item.sizeDisplay)
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.textPrimary)
                .frame(minWidth: 74, alignment: .trailing)

            Button {
                TerminalHandoff.revealInFinder(path: item.path)
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("在访达中显示")

            Button {
                store.unmark(path: item.path)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(palette.textMuted)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("取消标记")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.bgCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(palette.review.opacity(0.26), lineWidth: 1)
                )
        )
    }
}
