import MoleCore
import SwiftUI

/// Shared confirmation sheet for ALL destructive or state-changing Mole commands (DESIGN.md 4.4).
/// Default button is ALWAYS Cancel; confirm button is destructive red; shows exact command & deletion type.
struct ConfirmationSheetView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let request: DestructiveConfirmationRequest
    let onConfirm: () -> Void
    var onConfirmWithPermanentMode: ((Bool) -> Void)? = nil

    @State private var usePermanentDelete = false

    private var effectiveBehavior: DeletionBehavior {
        (request.allowPermanentModeToggle && usePermanentDelete) ? .permanent : request.deletionBehavior
    }

    private var effectiveCommandDisplay: String {
        if request.allowPermanentModeToggle && usePermanentDelete, let permCmd = request.permanentModeCommandDisplay {
            return permCmd
        }
        return request.commandDisplay
    }

    private var effectiveWarningNote: String? {
        if request.allowPermanentModeToggle && usePermanentDelete, let permWarn = request.permanentModeWarningNote {
            return permWarn
        }
        return request.warningNote
    }

    private var effectiveConfirmButtonLabel: String {
        if request.allowPermanentModeToggle && usePermanentDelete, let permLabel = request.permanentModeConfirmLabel {
            return permLabel
        }
        return request.confirmButtonLabel
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 15) {
            // Header
            HStack(alignment: .top, spacing: 14) {
                SquircleIcon(
                    symbol: headerSymbol,
                    colors: headerColors(palette: palette),
                    size: 46,
                    iconScale: 0.48
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text(request.title)
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(request.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Permanent deletion vs Trash notice (full-width multiline wrap, never truncated)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: bannerSymbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(effectiveBehavior.isPermanent ? palette.accentOrange : palette.accentCyan)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(effectiveBehavior.badgeTitle)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(effectiveBehavior.isPermanent ? palette.accentOrange : palette.textPrimary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                    if let warning = effectiveWarningNote {
                        Text(warning)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSecondary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill((effectiveBehavior.isPermanent ? palette.accentOrange : palette.accentCyan).opacity(0.12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder((effectiveBehavior.isPermanent ? palette.accentOrange : palette.accentCyan).opacity(0.32), lineWidth: 1)
                    )
            )

            // Caution items highlight (when user explicitly included caution items)
            if request.cautionItemCount > 0 {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.review)
                    Text("已包含 \(request.cautionItemCount) 项「谨慎」项目（如个人目录构建产物或 Application Support 文件），请确认无需保留。")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(11)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(palette.review.opacity(0.14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(palette.review.opacity(0.38), lineWidth: 1)
                        )
                )
            }

            // Admin authorization notice (only shown when user explicitly checked admin-required items)
            if let adminNotice = request.adminAuthorizationNotice {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.review)
                        .padding(.top, 1)
                    Text(adminNotice)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(palette.review.opacity(0.13))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(palette.review.opacity(0.36), lineWidth: 1)
                        )
                )
            }

            // Command + Estimated Size Summary
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(effectiveBehavior == .trash ? "将执行的安全操作" : "将执行的清理方式")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Text(effectiveBehavior == .trash ? "预计移入废纸篓：\(request.estimatedDisplay)" : "预计释放：\(request.estimatedDisplay)")
                        .font(.system(size: 12.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(palette.accentCyan)
                }

                Text(effectiveCommandDisplay)
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(hex: 0xE4E9F5))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(hex: 0x09071A))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
                            )
                    )
            }

            // Categories involved
            if !request.categories.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("按分类统计（共 \(request.categories.count) 个分类）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)

                    MoleScrollContainer {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(request.categories.prefix(24), id: \.self) { cat in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(palette.accentEnd)
                                        .frame(width: 5, height: 5)
                                    Text(cat)
                                        .font(.system(size: 12))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                }
                            }
                            if request.categories.count > 24 {
                                Text("…以及其余 \(request.categories.count - 24) 项")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: request.largestItemsPreview.isEmpty ? 140 : 114)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(palette.bgSubtleSurface)
                    )
                }
            }

            // Up to 8 largest selected items preview
            if !request.largestItemsPreview.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("体积最大的所选项目（前 \(request.largestItemsPreview.count) 项）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)

                    MoleScrollContainer {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(request.largestItemsPreview.prefix(8), id: \.self) { itemLine in
                                Text(itemLine)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(palette.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 136)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(palette.bgSubtleSurface)
                    )
                }
            }

            // Optional explicit toggle for permanent deletion (default OFF)
            if request.allowPermanentModeToggle {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("永久删除（不可恢复）")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundStyle(usePermanentDelete ? palette.accentOrange : palette.textPrimary)
                        Text(usePermanentDelete ? "已开启：将跳过废纸篓直接永久删除" : "默认关闭：将优先移至废纸篓，可随时撤销放回")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    MoleSwitch(isOn: $usePermanentDelete)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(usePermanentDelete ? palette.accentOrange.opacity(0.12) : palette.bgSubtleSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(usePermanentDelete ? palette.accentOrange.opacity(0.40) : palette.cardBorder, lineWidth: 1)
                        )
                )
            }

            Divider()

            // Action bar: Default focus is ALWAYS Cancel!
            HStack(alignment: .center, spacing: 12) {
                Text(
                    request.adminAuthorizedCount > 0
                        ? "通过系统废纸篓弹窗授权，绝不调用 sudo\n不涉及外接磁盘 /Volumes"
                        : "不会请求 sudo 管理员权限\n不涉及外接磁盘 /Volumes"
                )
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textMuted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 10) {
                    Button("取消") {
                        dismiss()
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()

                    Button(effectiveConfirmButtonLabel) {
                        let permanent = usePermanentDelete
                        dismiss()
                        if let handler = onConfirmWithPermanentMode {
                            handler(permanent)
                        } else {
                            onConfirm()
                        }
                    }
                    .buttonStyle(DestructiveGradientButtonStyle())
                    .fixedSize()
                }
            }
        }
        .padding(22)
        .frame(width: 580)
        .background(palette.bgCardElevated)
    }

    private var headerSymbol: String {
        switch effectiveBehavior {
        case .permanent: return "exclamationmark.triangle.fill"
        case .trash: return "trash.fill"
        case .systemMaintenance: return "bolt.shield.fill"
        }
    }

    private var bannerSymbol: String {
        switch effectiveBehavior {
        case .permanent: return "trash.slash.fill"
        case .trash: return "arrow.uturn.backward.circle.fill"
        case .systemMaintenance: return "info.circle.fill"
        }
    }

    private func headerColors(palette: MolePalette) -> [Color] {
        switch effectiveBehavior {
        case .permanent:
            return [Color(hex: 0xE24C35), Color(hex: 0xFF7849)]
        case .trash:
            return [Color(hex: 0xE24C35), Color(hex: 0xFF8A4C)]
        case .systemMaintenance:
            return [palette.accentStart, palette.accentEnd]
        }
    }
}
