import MoleCore
import SwiftUI

/// Separate, stronger confirmation sheet for permanently deleting marked Disk Analysis items (Stage p13).
/// Requires an explicit second-step checkbox ("我已了解无法恢复") before enabling the red destructive button,
/// keeps Cancel as the default action, and operates ONLY on validated marked paths via `FileManager.removeItem`.
struct PermanentDeleteConfirmationSheet: View {
    @Environment(\.colorScheme) private var colorScheme

    let items: [MarkedDiskItem]
    let totalBytes: Int64
    let totalDisplay: String
    let homeDirectory: String
    let onCancel: () -> Void
    let onConfirmPermanentDelete: () -> Void

    @State private var acknowledgedIrreversible = false

    private var canConfirm: Bool {
        acknowledgedIrreversible && !items.isEmpty
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 15) {
            // Header
            HStack(alignment: .top, spacing: 14) {
                SquircleIcon(
                    symbol: "exclamationmark.octagon.fill",
                    colors: [Color(hex: 0xB91C1C), Color(hex: 0xE24C35)],
                    size: 46,
                    iconScale: 0.48
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text("确认永久删除所选项目？")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(2)

                    Text("将跳过系统废纸篓，直接永久删除磁盘分析中标记的 \(items.count) 项（共 \(totalDisplay)）")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Prominent Irreversible Warning Banner
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "trash.slash.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.accentOrange)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text("永久删除，无法恢复（不进废纸篓）")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(palette.accentOrange)
                        .lineLimit(2)

                    Text("以下文件与文件夹将直接从磁盘抹除，不会进入系统废纸篓，也无法通过「撤销」或访达找回。请仔细核对下方路径后再决定。")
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
                    .fill(palette.accentOrange.opacity(colorScheme == .dark ? 0.16 : 0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(palette.accentOrange.opacity(0.42), lineWidth: 1)
                    )
            )

            // Operation detail + estimated release
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("将执行的永久删除操作")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Text("预计立即释放：\(totalDisplay)")
                        .font(.system(size: 12.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.accentOrange)
                }

                Text("FileManager.removeItem（共 \(items.count) 项 · 逐项复核路径安全白名单，绝不批量触碰废纸篓或 /Volumes）")
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(hex: 0xE4E9F5))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(hex: 0x09071A))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                            )
                    )
            }

            // Marked paths preview list (up to 8 largest + remaining count)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("待永久删除路径清单（共 \(items.count) 项）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    if items.count > 8 {
                        Text("按体积降序显示前 8 项")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textMuted)
                    }
                }

                let previewItems = Array(items.prefix(8))
                let listHeight = min(192, max(68, CGFloat(previewItems.count) * 42 + (items.count > 8 ? 26 : 14)))
                MoleScrollContainer {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(previewItems) { item in
                            HStack(spacing: 8) {
                                Image(systemName: item.isDir ? "folder.fill" : "doc.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.accentOrange)
                                    .frame(width: 16)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                    Text(item.displayPath(homeDirectory: homeDirectory))
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(palette.textMuted)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer(minLength: 8)

                                Text(item.sizeDisplay)
                                    .font(.system(size: 12, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.textPrimary)
                                    .fixedSize()
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(palette.bgCard.opacity(0.75))
                            )
                        }

                        if items.count > 8 {
                            Text("…以及其余 \(items.count - 8) 项已标记路径")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 6)
                                .padding(.top, 2)
                        }
                    }
                    .padding(8)
                }
                .frame(height: listHeight)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(palette.bgSubtleSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(palette.cardBorder, lineWidth: 1)
                        )
                )
            }

            // Second-step mandatory acknowledgement checkbox (unchecked by default!)
            Button {
                acknowledgedIrreversible.toggle()
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: acknowledgedIrreversible ? "checkmark.square.fill" : "square")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(acknowledgedIrreversible ? palette.accentOrange : palette.textSecondary)
                        .padding(.top, 1)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("我已了解无法恢复（以上 \(items.count) 项将被永久删除，不进废纸篓）")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(acknowledgedIrreversible ? palette.accentOrange : palette.textPrimary)
                            .lineLimit(2)
                        Text(acknowledgedIrreversible ? "已确认风险：点击右下角按钮将立即永久删除所选路径" : "需先勾选此确认项，才可启用右下角「永久删除」按钮")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            acknowledgedIrreversible
                                ? palette.accentOrange.opacity(colorScheme == .dark ? 0.16 : 0.10)
                                : palette.bgSubtleSurface
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(
                                    acknowledgedIrreversible ? palette.accentOrange.opacity(0.55) : palette.cardBorder,
                                    lineWidth: 1
                                )
                        )
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Divider().overlay(palette.cardBorder)

            // Action Bar: Default focus is ALWAYS Cancel!
            HStack(alignment: .center, spacing: 12) {
                Text("不会请求 sudo 管理员权限\n不涉及外接磁盘 /Volumes")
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

                    Button("永久删除 \(totalDisplay)") {
                        guard canConfirm else { return }
                        onConfirmPermanentDelete()
                    }
                    .buttonStyle(DestructiveGradientButtonStyle())
                    .fixedSize()
                    .disabled(!canConfirm)
                }
            }
        }
        .padding(22)
        .frame(width: 600)
        .background(palette.bgCardElevated)
    }
}
