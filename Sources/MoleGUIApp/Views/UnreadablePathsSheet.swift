import AppKit
import MoleCore
import SwiftUI

/// Modal sheet displaying paths that could not be read or were skipped as iCloud placeholders
/// during a native disk scan (Stage p14).
struct UnreadablePathsSheet: View {
    @Environment(\.colorScheme) private var colorScheme

    let rootPath: String
    let unreadablePaths: [UnreadableScanPath]
    let totalUnreadableCount: Int
    let skippedCloudCount: Int
    let onOpenFullDiskAccessSettings: () -> Void
    let onClose: () -> Void

    private var permissionCount: Int {
        unreadablePaths.filter { !$0.isCloudPlaceholder }.count
    }

    private var cloudDirCount: Int {
        unreadablePaths.filter(\.isCloudPlaceholder).count
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let homeDir = NSHomeDirectory()

        VStack(alignment: .leading, spacing: 16) {
            // Header
            HStack(alignment: .top, spacing: 12) {
                SquircleIcon(
                    symbol: "exclamationmark.shield.fill",
                    colors: [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)],
                    size: 40
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text("统计不完整 · \(totalUnreadableCount) 处路径无法读取")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)

                    Text("以下目录或文件因系统权限保护或 iCloud 云端占位被跳过，总计不包含其内部未测量内容，绝不伪造为 0。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(2)
                }

                Spacer(minLength: 8)

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(palette.textMuted)
                }
                .buttonStyle(.plain)
            }

            // Summary chips + Full Disk Access shortcut
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.accentCyan)
                    Text(shortenedPath(rootPath, home: homeDir))
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(palette.bgSubtleSurface)
                )

                if permissionCount > 0 {
                    summaryChip(
                        icon: "lock.fill",
                        text: "权限受限 \(permissionCount) 处",
                        color: palette.review
                    )
                }

                if cloudDirCount > 0 || skippedCloudCount > 0 {
                    let count = max(cloudDirCount, skippedCloudCount)
                    summaryChip(
                        icon: "icloud.slash",
                        text: "云端占位跳过 \(count) 项",
                        color: palette.accentCyan
                    )
                }

                Spacer(minLength: 8)

                if permissionCount > 0 {
                    Button {
                        onOpenFullDiskAccessSettings()
                    } label: {
                        Label("完全磁盘访问设置", systemImage: "gearshape")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                }
            }

            // Unreadable Paths List
            VStack(alignment: .leading, spacing: 0) {
                if unreadablePaths.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 24))
                            .foregroundStyle(palette.safe)
                        Text("当前目录没有记录到不可读路径")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 160)
                } else {
                    MoleScrollContainer {
                        LazyVStack(spacing: 6) {
                            ForEach(unreadablePaths) { item in
                                HStack(spacing: 10) {
                                    Image(systemName: item.isCloudPlaceholder ? "icloud.slash.fill" : "lock.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(item.isCloudPlaceholder ? palette.accentCyan : palette.review)
                                        .frame(width: 24, height: 24)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill((item.isCloudPlaceholder ? palette.accentCyan : palette.review).opacity(0.16))
                                        )

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.displayPath(homeDirectory: homeDir))
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(palette.textPrimary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Text(item.reason)
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.textSecondary)
                                            .lineLimit(1)
                                    }

                                    Spacer(minLength: 8)

                                    if item.errnoCode != 0 {
                                        Text("errno \(item.errnoCode)")
                                            .font(.system(size: 10.5, design: .monospaced))
                                            .foregroundStyle(palette.textMuted)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(palette.bgSubtleSurface))
                                    }

                                    Button {
                                        TerminalHandoff.revealInFinder(path: item.path)
                                    } label: {
                                        Image(systemName: "magnifyingglass")
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    .buttonStyle(.plain)
                                    .help("在访达中显示")
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(palette.bgSubtleSurface.opacity(0.75))
                                )
                            }
                        }
                        .padding(10)
                    }
                    .frame(height: 280)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.bgCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(palette.cardBorder, lineWidth: 1)
                    )
            )

            // Footer
            HStack {
                if totalUnreadableCount > unreadablePaths.count {
                    Text("已展示前 \(unreadablePaths.count) 处，共记录 \(totalUnreadableCount) 处不可读路径")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                } else {
                    Text("已列出全部 \(unreadablePaths.count) 处受影响路径")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                }

                Spacer()

                Button("关闭") {
                    onClose()
                }
                .buttonStyle(PrimaryGradientButtonStyle())
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 640)
        .background(palette.bgBase)
    }

    private func summaryChip(icon: String, text: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .bold))
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(0.15))
        )
        .fixedSize()
    }

    private func shortenedPath(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
