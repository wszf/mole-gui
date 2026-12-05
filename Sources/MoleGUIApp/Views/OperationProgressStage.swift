import AppKit
import MoleCore
import SwiftUI

// MARK: - Reduce-Motion Debug Override Environment Key (for DEBUG visual verification)

private struct ForceReduceMotionKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var moleForceReduceMotion: Bool {
        get { self[ForceReduceMotionKey.self] }
        set { self[ForceReduceMotionKey.self] = newValue }
    }
}

// MARK: - Shared Operation Progress Presentation Models

enum OperationDeletionStyle: Equatable {
    case trash
    case permanent

    var badgeText: String {
        switch self {
        case .trash:
            return "移至废纸篓 · 可恢复"
        case .permanent:
            return "永久删除 · 不进废纸篓 · 不可撤销"
        }
    }

    var iconSymbol: String {
        switch self {
        case .trash:
            return "trash.fill"
        case .permanent:
            return "flame.fill"
        }
    }
}

struct OperationCompletionSummary: Equatable {
    let targetBytes: Int64
    let startBytes: Int64
    let itemCount: Int
    let wasCancelled: Bool
    let hasFailures: Bool
    let style: OperationDeletionStyle
    let title: String
    let subtitle: String
}

// MARK: - Animated Counting Bytes Text (Respects Reduce Motion & Static Snapshots)

struct CountingBytesText: View {
    let fromBytes: Int64
    let toBytes: Int64
    let reduceMotion: Bool
    let font: Font
    let color: Color

    @Environment(\.moleStaticSnapshotMode) private var staticSnapshotMode
    @State private var displayedBytes: Int64 = 0

    var body: some View {
        let value = (reduceMotion || staticSnapshotMode) ? toBytes : displayedBytes
        Text(ByteSizeParser.formatDecimal(value))
            .font(font)
            .monospacedDigit()
            .foregroundStyle(color)
            .onAppear {
                if reduceMotion || staticSnapshotMode {
                    displayedBytes = toBytes
                    return
                }
                displayedBytes = fromBytes
                let steps = 20
                let start = Double(fromBytes)
                let end = Double(toBytes)
                Task { @MainActor in
                    for step in 1...steps {
                        try? await Task.sleep(for: .milliseconds(25))
                        let t = Double(step) / Double(steps)
                        // Cubic ease-out
                        let eased = 1.0 - pow(1.0 - t, 3.0)
                        displayedBytes = Int64((start + (end - start) * eased).rounded())
                    }
                    displayedBytes = toBytes
                }
            }
    }
}

// MARK: - Shared First-Class In-Progress Hero Stage (Clean, mo clean, Uninstall, Purge)

struct OperationProgressStage: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.moleForceReduceMotion) private var forceReduceMotion
    @Environment(\.moleStaticSnapshotMode) private var staticSnapshotMode

    let title: String
    let subtitle: String
    let style: OperationDeletionStyle
    let progress: CleanExecutionProgress
    let completion: OperationCompletionSummary?
    let isCancelling: Bool
    var compact: Bool = false
    var itemUnitLabel: String = "项"
    let onCancel: (() -> Void)?

    @State private var checkmarkScale: CGFloat = 0.65

    private var reduceMotion: Bool {
        systemReduceMotion || forceReduceMotion
    }

    private var ringDiameter: CGFloat {
        compact ? 156 : 228
    }

    private var ringLineWidth: CGFloat {
        compact ? 14 : 20
    }

    private var accentColor: Color {
        let palette = MolePalette(colorScheme: colorScheme)
        if let completion {
            if completion.wasCancelled || completion.hasFailures {
                return palette.review
            }
            return palette.safe
        }
        return style == .permanent ? palette.accentOrange : palette.accentCyan
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        GlassCard(
            padding: compact ? 20 : 28,
            cornerRadius: compact ? 18 : 22,
            accentTint: accentColor
        ) {
            VStack(spacing: compact ? 16 : 22) {
                // Top mode + status pills
                HStack(spacing: 10) {
                    modeBadge(palette: palette)

                    if let section = progress.currentSection, !section.isEmpty, completion == nil {
                        HStack(spacing: 5) {
                            Image(systemName: "square.stack.3d.up.fill")
                                .font(.system(size: 10.5))
                            Text(section)
                                .font(.system(size: 11.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(palette.accentCyan)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.accentCyan.opacity(colorScheme == .dark ? 0.16 : 0.12))
                        )
                    }

                    Spacer()

                    // Elapsed & ETA pill
                    HStack(spacing: 10) {
                        Label("已用时 \(progress.formattedElapsed)", systemImage: "clock")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)

                        if completion == nil, let eta = progress.formattedETA {
                            Text("·")
                                .foregroundStyle(palette.textMuted)
                            Text(eta)
                                .font(.system(size: 12, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(palette.accentCyan)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(palette.bgSubtleSurface)
                    )
                }

                // Hero layout: Animated Progress Ring + Live Telemetry
                if compact {
                    VStack(spacing: 16) {
                        heroRing(palette: palette)
                        liveTelemetryColumn(palette: palette)
                    }
                } else {
                    HStack(alignment: .center, spacing: 32) {
                        heroRing(palette: palette)
                        liveTelemetryColumn(palette: palette)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                // Footer cooperative cancel bar (hidden during completion transition)
                if completion == nil, let onCancel {
                    Divider().overlay(palette.cardBorder)

                    HStack(spacing: 12) {
                        HStack(spacing: 7) {
                            Image(systemName: isCancelling ? "hourglass" : "hand.raised.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(isCancelling ? palette.review : palette.textMuted)
                            Text(
                                isCancelling
                                    ? "正在等待当前项目安全完成后停止…"
                                    : (style == .trash
                                        ? "点击取消将在当前文件完成后安全停止，已移入废纸篓的项目会保留"
                                        : "点击取消将立即终止任务，已删除的项目不可恢复")
                            )
                            .font(.system(size: 12))
                            .foregroundStyle(isCancelling ? palette.review : palette.textSecondary)
                            .lineLimit(2)
                        }

                        Spacer(minLength: 8)

                        Button {
                            onCancel()
                        } label: {
                            Label(isCancelling ? "正在停止…" : "取消清理", systemImage: "xmark.circle.fill")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .disabled(isCancelling)
                        .fixedSize()
                    }
                }
            }
        }
    }

    // MARK: - Mode Badge

    private func modeBadge(palette: MolePalette) -> some View {
        let color = style == .permanent ? palette.accentOrange : palette.accentCyan
        return HStack(spacing: 6) {
            Image(systemName: style.iconSymbol)
                .font(.system(size: 11, weight: .bold))
            Text(style.badgeText)
                .font(.system(size: 11.5, weight: .bold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 4.5)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(colorScheme == .dark ? 0.18 : 0.13))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(color.opacity(0.35), lineWidth: 1)
                )
        )
    }

    // MARK: - Animated Hero Ring with Sparkle Trail / Indeterminate Orbit / Completion Motion

    private func heroRing(palette: MolePalette) -> some View {
        let isCompleted = completion != nil
        let targetFraction: Double = {
            if let completion {
                return completion.wasCancelled ? max(0.06, progress.fraction) : 1.0
            }
            return progress.isIndeterminate ? 0.34 : progress.fraction
        }()

        let ringColors: [Color] = {
            if let completion {
                if completion.wasCancelled || completion.hasFailures {
                    return [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)]
                }
                return [Color(hex: 0x22B573), Color(hex: 0x38D9A9), palette.accentCyan]
            }
            if style == .permanent {
                return [palette.accentStart, palette.accentEnd, Color(hex: 0xFF8A2B), palette.accentOrange]
            }
            return [palette.accentStart, palette.accentEnd, palette.accentCyan]
        }()

        return ZStack {
            // Soft outer aura
            Circle()
                .stroke(accentColor.opacity(colorScheme == .dark ? 0.20 : 0.13), lineWidth: ringLineWidth + 14)
                .blur(radius: 16)

            // Base track
            Circle()
                .stroke(
                    colorScheme == .dark ? Color.white.opacity(0.08) : Color(hex: 0x14122B, alpha: 0.08),
                    style: StrokeStyle(lineWidth: ringLineWidth, lineCap: .round)
                )

            // Active progress arc + optional sparkle / orbital motion
            if !reduceMotion && !staticSnapshotMode && !isCompleted {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    ringArcLayer(
                        fraction: targetFraction,
                        isIndeterminate: progress.isIndeterminate,
                        ringColors: ringColors,
                        phaseSeconds: t,
                        palette: palette
                    )
                }
            } else {
                ringArcLayer(
                    fraction: targetFraction,
                    isIndeterminate: progress.isIndeterminate && !isCompleted,
                    ringColors: ringColors,
                    phaseSeconds: staticSnapshotMode ? 0.65 : 0,
                    palette: palette
                )
            }

            // Center hero readout
            ringCenterContent(palette: palette)
                .padding(.horizontal, ringLineWidth + 10)
        }
        .frame(width: ringDiameter, height: ringDiameter)
        .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.84), value: targetFraction)
    }

    @ViewBuilder
    private func ringArcLayer(
        fraction: Double,
        isIndeterminate: Bool,
        ringColors: [Color],
        phaseSeconds: Double,
        palette: MolePalette
    ) -> some View {
        let clamped = min(1.0, max(0.02, fraction.isFinite ? fraction : 0.02))
        let radius = (ringDiameter - ringLineWidth) / 2.0

        if isIndeterminate {
            let orbitDeg = (phaseSeconds * 165.0).truncatingRemainder(dividingBy: 360.0)
            ZStack {
                Circle()
                    .trim(from: 0.0, to: 0.34)
                    .stroke(
                        AngularGradient(
                            gradient: Gradient(colors: [ringColors.first?.opacity(0.15) ?? .clear] + ringColors),
                            center: .center,
                            startAngle: .degrees(0),
                            endAngle: .degrees(135)
                        ),
                        style: StrokeStyle(lineWidth: ringLineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(orbitDeg - 90))
                    .shadow(color: accentColor.opacity(0.42), radius: 10)

                if !reduceMotion {
                    let tipAngle = (orbitDeg + 0.34 * 360.0 - 90.0) * .pi / 180.0
                    Circle()
                        .fill(Color.white)
                        .frame(width: 7, height: 7)
                        .shadow(color: accentColor, radius: 6)
                        .offset(
                            x: cos(tipAngle) * radius,
                            y: sin(tipAngle) * radius
                        )
                }
            }
        } else {
            ZStack {
                Circle()
                    .trim(from: 0, to: clamped)
                    .stroke(
                        AngularGradient(
                            gradient: Gradient(colors: ringColors),
                            center: .center,
                            startAngle: .degrees(0),
                            endAngle: .degrees(360 * max(0.15, clamped))
                        ),
                        style: StrokeStyle(lineWidth: ringLineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .shadow(color: accentColor.opacity(0.45), radius: 10)

                // Soft sparkle trail behind leading tip (disabled in reduceMotion and after completion)
                if !reduceMotion && completion == nil {
                    let tipFraction = clamped
                    ForEach(0..<4, id: \.self) { idx in
                        let trailOffset = Double(idx) * 0.028
                        let pulse = 0.65 + 0.35 * sin(phaseSeconds * 5.0 - Double(idx) * 0.9)
                        let frac = max(0.01, tipFraction - trailOffset)
                        let angle = (frac * 360.0 - 90.0) * .pi / 180.0
                        let dotSize = max(3.0, (idx == 0 ? 8.0 : 5.5 - Double(idx) * 0.8))
                        let radialJitter = idx == 0 ? 0.0 : sin(phaseSeconds * 4.0 + Double(idx) * 1.7) * 4.5
                        Circle()
                            .fill(idx == 0 ? Color.white : palette.accentCyan)
                            .opacity(idx == 0 ? 0.95 : max(0.18, (0.7 - Double(idx) * 0.16) * pulse))
                            .frame(width: dotSize, height: dotSize)
                            .shadow(color: accentColor.opacity(0.85), radius: idx == 0 ? 6 : 3)
                            .offset(
                                x: cos(angle) * (radius + radialJitter),
                                y: sin(angle) * (radius + radialJitter)
                            )
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func ringCenterContent(palette: MolePalette) -> some View {
        if let completion {
            VStack(spacing: 6) {
                Image(systemName: completion.wasCancelled ? "pause.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: compact ? 34 : 42, weight: .bold))
                    .foregroundStyle(completion.wasCancelled ? palette.review : palette.safe)
                    .scaleEffect(reduceMotion ? 1.0 : checkmarkScale)
                    .onAppear {
                        guard !reduceMotion else { return }
                        checkmarkScale = 0.65
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) {
                            checkmarkScale = 1.0
                        }
                    }

                Text(completion.wasCancelled ? "已取消" : "处理完成")
                    .font(.system(size: compact ? 13 : 15, weight: .bold))
                    .foregroundStyle(completion.wasCancelled ? palette.review : palette.safe)

                CountingBytesText(
                    fromBytes: completion.startBytes,
                    toBytes: completion.targetBytes,
                    reduceMotion: reduceMotion,
                    font: .system(size: compact ? 16 : 20, weight: .bold, design: .rounded),
                    color: palette.textPrimary
                )
            }
        } else if progress.isIndeterminate {
            VStack(spacing: 5) {
                if progress.processedBytes > 0 {
                    let hero = ByteSizeParser.splitHeroComponents(progress.processedBytes)
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(hero.value)
                            .font(.system(size: compact ? 32 : 42, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                            .minimumScaleFactor(0.65)
                            .lineLimit(1)
                        Text(hero.unit)
                            .font(.system(size: compact ? 14 : 17, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.textSecondary)
                    }
                    Text("已实时释放")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(accentColor)
                } else {
                    Image(systemName: style == .permanent ? "flame.fill" : "sparkles")
                        .font(.system(size: compact ? 28 : 34, weight: .semibold))
                        .foregroundStyle(accentColor)
                    Text("正在执行…")
                        .font(.system(size: compact ? 13 : 15, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                }

                if progress.completed > 0 {
                    Text("已处理 \(progress.completed) \(itemUnitLabel)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(palette.bgSubtleSurface))
                }
            }
        } else {
            let pct = Int((progress.fraction * 100.0).rounded())
            VStack(spacing: 4) {
                if progress.totalBytes > 0 {
                    let hero = ByteSizeParser.splitHeroComponents(progress.processedBytes)
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text(hero.value)
                            .font(.system(size: compact ? 32 : 44, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                            .minimumScaleFactor(0.65)
                            .lineLimit(1)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                        Text(hero.unit)
                            .font(.system(size: compact ? 14 : 17, weight: .semibold, design: .rounded))
                            .foregroundStyle(palette.textSecondary)
                    }
                    Text("共预计 \(progress.totalBytesText)")
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                } else {
                    Text("\(progress.completed)")
                        .font(.system(size: compact ? 34 : 46, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary)
                    Text("共 \(progress.total) \(itemUnitLabel)")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                }

                Text("\(pct)%")
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(accentColor.opacity(colorScheme == .dark ? 0.18 : 0.13))
                    )
                    .padding(.top, 2)
            }
        }
    }

    // MARK: - Right / Lower Live Telemetry Column

    private func liveTelemetryColumn(palette: MolePalette) -> some View {
        VStack(alignment: .leading, spacing: compact ? 11 : 14) {
            // Headline title & subtitle
            VStack(alignment: .leading, spacing: 4) {
                Text(completion?.title ?? title)
                    .font(.system(size: compact ? 18 : 22, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.textPrimary)

                Text(completion?.subtitle ?? progress.phaseLabel ?? subtitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(3)
                    .layoutPriority(1)
            }

            // Determinate or Flowing Progress Bar
            VStack(alignment: .leading, spacing: 6) {
                if let completion {
                    determinateBar(
                        fraction: completion.wasCancelled ? progress.fraction : 1.0,
                        colors: completion.wasCancelled
                            ? [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)]
                            : [Color(hex: 0x22B573), palette.accentCyan],
                        palette: palette
                    )
                } else if progress.isIndeterminate {
                    FlowingProgressBar(
                        colors: style == .permanent
                            ? [palette.accentEnd, Color(hex: 0xFF8A2B), palette.accentOrange]
                            : [palette.accentStart, palette.accentCyan, palette.accentEnd],
                        height: 9
                    )
                } else {
                    determinateBar(
                        fraction: progress.fraction,
                        colors: style == .permanent
                            ? [palette.accentEnd, Color(hex: 0xFF8A2B), palette.accentOrange]
                            : [palette.accentStart, palette.accentEnd, palette.accentCyan],
                        palette: palette
                    )
                }

                // Live numeric counters row
                HStack(spacing: 14) {
                    if progress.total > 0 {
                        Text("已处理 \(progress.completed) / \(progress.total) \(itemUnitLabel)")
                            .font(.system(size: 12.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                    } else if progress.completed > 0 {
                        Text("已处理 \(progress.completed) \(itemUnitLabel)")
                            .font(.system(size: 12.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                    } else {
                        Text("正在准备处理…")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                    }

                    if progress.totalBytes > 0 {
                        Text("·")
                            .foregroundStyle(palette.textMuted)
                        Text("已处理 \(progress.processedBytesText) / 预计 \(progress.totalBytesText)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(accentColor)
                    } else if progress.processedBytes > 0 {
                        Text("·")
                            .foregroundStyle(palette.textMuted)
                        Text("已处理 \(progress.processedBytesText)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(accentColor)
                    }

                    Spacer(minLength: 0)
                }
            }

            // Active current item path card
            if completion == nil {
                HStack(spacing: 9) {
                    if !reduceMotion {
                        MoleSpinner(size: 14)
                    } else {
                        Image(systemName: "arrow.right.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(accentColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(progress.currentDisplayName.isEmpty ? "正在处理…" : progress.currentDisplayName)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)

                            if let itemBytes = progress.currentItemBytes, itemBytes > 0 {
                                Text(ByteSizeParser.formatDecimal(itemBytes))
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.accentCyan)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(Capsule().fill(palette.accentCyan.opacity(0.14)))
                            }
                        }

                        if !progress.currentPath.isEmpty {
                            Text(progress.currentPath)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(palette.bgSubtleSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(accentColor.opacity(0.28), lineWidth: 1)
                        )
                )
            }

            // Compact live ticker of recently processed items
            if !progress.recentCompletedPaths.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("最近已处理")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(palette.textMuted)

                    let visibleRecent = Array(progress.recentCompletedPaths.suffix(compact ? 3 : 4).reversed())
                    ForEach(Array(visibleRecent.enumerated()), id: \.offset) { idx, path in
                        HStack(spacing: 7) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(palette.safe.opacity(max(0.45, 1.0 - Double(idx) * 0.16)))
                            Text(path)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.textSecondary.opacity(max(0.45, 1.0 - Double(idx) * 0.16)))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.bgSubtleSurface.opacity(0.55))
                )
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: progress.recentCompletedPaths)
            }
        }
    }

    private func determinateBar(fraction: Double, colors: [Color], palette: MolePalette) -> some View {
        let clamped = min(1.0, max(0.0, fraction.isFinite ? fraction : 0.0))
        return GeometryReader { geo in
            let w = geo.size.width.isFinite ? max(0, geo.size.width) : 0
            let fillW = clamped > 0 ? max(8, w * clamped) : 0
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(palette.bgSubtleSurface)
                if fillW > 0 {
                    Capsule(style: .continuous)
                        .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
                        .frame(width: min(w, fillW))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: clamped)
                }
            }
        }
        .frame(height: 9)
    }
}
