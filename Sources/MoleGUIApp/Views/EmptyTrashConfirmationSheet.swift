import MoleCore
import SwiftUI

/// Explicit destructive confirmation sheet for Empty Trash (Stage p13).
/// Shows current Trash size & item count, red destructive styling, default Cancel button,
/// and unambiguous 「永久删除，无法恢复」 wording.
struct EmptyTrashConfirmationSheet: View {
    @Environment(\.colorScheme) private var colorScheme

    let summary: TrashSummary?
    let isInspecting: Bool
    let isEmptying: Bool
    let onOpenFullDiskAccessSettings: () -> Void
    let onCancel: () -> Void
    let onConfirmEmptyTrash: () -> Void

    private var confirmButtonTitle: String {
        if isEmptying {
            return "正在清空废纸篓…"
        }
        if let bytes = summary?.totalBytes, bytes > 0 {
            let formatted = ByteSizeParser.formatDecimal(bytes)
            return summary?.isApproximate == true ? "清空废纸篓（约 \(formatted)）" : "清空废纸篓（\(formatted)）"
        }
        return "清空废纸篓"
    }

    private var isConfirmDisabled: Bool {
        isInspecting || isEmptying || (summary?.isEmptyKnown == true)
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 15) {
            // Header
            HStack(alignment: .top, spacing: 14) {
                SquircleIcon(
                    symbol: "trash.slash.fill",
                    colors: [Color(hex: 0xC82820), Color(hex: 0xE24C35)],
                    size: 46,
                    iconScale: 0.48
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text("确认清空废纸篓？")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(2)

                    Text("将永久清除系统废纸篓中的全部内容并立即释放磁盘空间")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Prominent Irreversible Warning Banner
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.accentOrange)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text("永久删除，无法恢复")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(palette.accentOrange)
                        .lineLimit(2)

                    Text("清空废纸篓后，废纸篓中的所有文件与应用将被永久抹除，无法通过撤销或访达找回；此前移入废纸篓操作的「撤销」功能也将随之失效。")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(4)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.accentOrange.opacity(colorScheme == .dark ? 0.14 : 0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.accentOrange.opacity(0.38), lineWidth: 1)
                    )
            )

            // Current Trash Metrics Card (Size + Item Count)
            HStack(spacing: 12) {
                trashMetricCard(
                    icon: "externaldrive.badge.minus",
                    label: "当前废纸篓大小",
                    value: isInspecting ? "正在统计…" : (summary?.sizeDisplay ?? "未知"),
                    accent: palette.accentOrange,
                    isLoading: isInspecting,
                    palette: palette
                )

                trashMetricCard(
                    icon: "doc.on.doc.fill",
                    label: "废纸篓项目数",
                    value: isInspecting ? "正在统计…" : (summary?.itemCountDisplay ?? "未知"),
                    accent: palette.accentCyan,
                    isLoading: isInspecting,
                    palette: palette
                )
            }

            // Graceful FDA Notice when ~/.Trash is unreadable
            if let summary, summary.accessDenied {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.review)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("当前未授予「完全磁盘访问权限（FDA）」，无法预先读取 ~/.Trash 内的精确项目数。")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(3)
                        Text("确认后将优先调用系统访达（Finder）安全执行清空废纸篓；你也可前往系统设置授权后再统计详情。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(3)
                        Button {
                            onOpenFullDiskAccessSettings()
                        } label: {
                            Label("打开完全磁盘访问设置", systemImage: "gearshape")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .fixedSize()
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(palette.review.opacity(colorScheme == .dark ? 0.13 : 0.10))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(palette.review.opacity(0.35), lineWidth: 1)
                        )
                )
            } else if let summary, summary.isEmptyKnown {
                HStack(spacing: 9) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(palette.safe)
                    Text("当前系统废纸篓已为空，无需清空。")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                    Spacer(minLength: 0)
                }
                .padding(11)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(palette.safe.opacity(0.13))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(palette.safe.opacity(0.32), lineWidth: 1)
                        )
                )
            }

            Divider().overlay(palette.cardBorder)

            // Action Bar: Default focus is ALWAYS Cancel!
            HStack(alignment: .center, spacing: 12) {
                Text("通过系统访达 / 用户废纸篓执行，绝不使用 sudo\n不涉及外接磁盘 /Volumes")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textMuted)
                    .lineSpacing(2)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 10) {
                    Button("取消") {
                        onCancel()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()

                    Button(confirmButtonTitle) {
                        onConfirmEmptyTrash()
                    }
                    .buttonStyle(DestructiveGradientButtonStyle())
                    .fixedSize()
                    .disabled(isConfirmDisabled)
                }
            }
        }
        .padding(22)
        .frame(width: 560)
        .background(palette.bgCardElevated)
    }

    private func trashMetricCard(
        icon: String,
        label: String,
        value: String,
        accent: Color,
        isLoading: Bool,
        palette: MolePalette
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accent)
                Text(label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }

            HStack(spacing: 8) {
                if isLoading {
                    MoleSpinner(size: 14)
                }
                Text(value)
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.bgSubtleSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                )
        )
    }
}
