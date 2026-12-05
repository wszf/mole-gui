import MoleCore
import SwiftUI

/// Shared confirmation sheet for ALL destructive or state-changing Mole commands (DESIGN.md 4.4).
/// Default button is ALWAYS Cancel; confirm button is destructive red; shows exact command & deletion type.
struct ConfirmationSheetView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    let request: DestructiveConfirmationRequest
    let onConfirm: () -> Void

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 18) {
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
                    .foregroundStyle(request.deletionBehavior.isPermanent ? palette.accentOrange : palette.accentCyan)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 4) {
                    Text(request.deletionBehavior.badgeTitle)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(request.deletionBehavior.isPermanent ? palette.accentOrange : palette.textPrimary)
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                    if let warning = request.warningNote {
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
                    .fill((request.deletionBehavior.isPermanent ? palette.accentOrange : palette.accentCyan).opacity(0.12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder((request.deletionBehavior.isPermanent ? palette.accentOrange : palette.accentCyan).opacity(0.32), lineWidth: 1)
                    )
            )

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
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(request.deletionBehavior == .trash ? "将执行的安全操作" : "将执行的 Mole 命令")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                    Spacer()
                    Text("预计释放：\(request.estimatedDisplay)")
                        .font(.system(size: 12.5, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(palette.accentCyan)
                }

                Text(request.commandDisplay)
                    .font(.system(size: 13, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color(hex: 0xE4E9F5))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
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
                VStack(alignment: .leading, spacing: 8) {
                    Text("涉及范围（共 \(request.categories.count) 项）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)

                    MoleScrollContainer {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(request.categories.prefix(24), id: \.self) { cat in
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(palette.accentEnd)
                                        .frame(width: 5, height: 5)
                                    Text(cat)
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                }
                            }
                            if request.categories.count > 24 {
                                Text("…以及其余 \(request.categories.count - 24) 项")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.textSecondary)
                            }
                        }
                        .padding(10)
                    }
                    .frame(maxHeight: 140)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(palette.bgSubtleSurface)
                    )
                }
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

                    Button(request.confirmButtonLabel) {
                        dismiss()
                        onConfirm()
                    }
                    .buttonStyle(DestructiveGradientButtonStyle())
                    .fixedSize()
                }
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(palette.bgCardElevated)
    }

    private var headerSymbol: String {
        switch request.deletionBehavior {
        case .permanent: return "exclamationmark.triangle.fill"
        case .trash: return "trash.fill"
        case .systemMaintenance: return "bolt.shield.fill"
        }
    }

    private var bannerSymbol: String {
        switch request.deletionBehavior {
        case .permanent: return "trash.slash.fill"
        case .trash: return "arrow.uturn.backward.circle.fill"
        case .systemMaintenance: return "info.circle.fill"
        }
    }

    private func headerColors(palette: MolePalette) -> [Color] {
        switch request.deletionBehavior {
        case .permanent:
            return [Color(hex: 0xE24C35), Color(hex: 0xFF7849)]
        case .trash:
            return [Color(hex: 0xE24C35), Color(hex: 0xFF8A4C)]
        case .systemMaintenance:
            return [palette.accentStart, palette.accentEnd]
        }
    }
}
