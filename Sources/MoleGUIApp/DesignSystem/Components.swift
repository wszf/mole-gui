import AppKit
import MoleCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Snapshot-Safe Scroll Container & Pure-SwiftUI Controls

private struct StaticSnapshotModeKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var moleStaticSnapshotMode: Bool {
        get { self[StaticSnapshotModeKey.self] }
        set { self[StaticSnapshotModeKey.self] = newValue }
    }
}

/// Uses native `ScrollView` with optional scroll-to-top reset in interactive windows;
/// renders top-aligned clipped content during DEBUG `ImageRenderer` snapshots.
struct MoleScrollContainer<Content: View>: View {
    @Environment(\.moleStaticSnapshotMode) private var staticSnapshotMode
    private let resetID: AnyHashable?
    @ViewBuilder var content: () -> Content

    private static var topAnchorID: String { "mole.scroll.top.anchor" }

    init(resetID: AnyHashable? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.resetID = resetID
        self.content = content
    }

    var body: some View {
        if staticSnapshotMode {
            Color.clear
                .overlay(alignment: .topLeading) {
                    content()
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .clipped()
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 1)
                            .id(Self.topAnchorID)
                            .allowsHitTesting(false)
                        content()
                            .padding(.top, -1)
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .onAppear {
                    if resetID != nil {
                        proxy.scrollTo(Self.topAnchorID, anchor: .top)
                    }
                }
                .onChange(of: resetID) { _, _ in
                    proxy.scrollTo(Self.topAnchorID, anchor: .top)
                }
            }
        }
    }
}

/// Pure SwiftUI glass segmented control (matches DESIGN.md palette in both dark & light mode).
struct MoleSegmentedPicker<Option: Hashable & Identifiable>: View {
    @Environment(\.colorScheme) private var colorScheme
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String

    init(options: [Option], selection: Binding<Option>, label: @escaping (Option) -> String) {
        self.options = options
        self._selection = selection
        self.label = label
    }

    init(options: [Option], selection: Binding<Option>) where Option: RawRepresentable, Option.RawValue == String {
        self.options = options
        self._selection = selection
        self.label = { $0.rawValue }
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        HStack(spacing: 3) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(isSelected ? .white : palette.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? AnyShapeStyle(palette.accentGradient) : AnyShapeStyle(Color.clear))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.bgSubtleSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                )
        )
    }
}

/// Pure SwiftUI toggle pill matching DESIGN.md.
struct MoleToggleChip: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isOn ? palette.accentCyan : palette.textMuted)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(isOn ? palette.textPrimary : palette.textSecondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isOn ? palette.accentEnd.opacity(0.18) : palette.bgSubtleSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(isOn ? palette.accentCyan.opacity(0.40) : palette.cardBorder, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }
}

/// Renders a native `TextField` interactively, and a clean text representation in DEBUG `ImageRenderer` snapshots.
struct MoleTextField: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.moleStaticSnapshotMode) private var staticSnapshotMode

    let placeholder: String
    @Binding var text: String
    var font: Font = .system(size: 13)

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        if staticSnapshotMode {
            Text(text.isEmpty ? placeholder : text)
                .font(font)
                .foregroundStyle(text.isEmpty ? palette.textMuted : palette.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(1)
        } else {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(font)
                .foregroundStyle(palette.textPrimary)
        }
    }
}

/// Pure SwiftUI glass switch control matching DESIGN.md (avoids AppKit NSSwitch artifacts in snapshots).
struct MoleSwitch: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Binding var isOn: Bool

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        Button {
            if reduceMotion {
                isOn.toggle()
            } else {
                withAnimation(.spring(response: 0.24, dampingFraction: 0.8)) {
                    isOn.toggle()
                }
            }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule(style: .continuous)
                    .fill(
                        isOn
                            ? AnyShapeStyle(LinearGradient(colors: [palette.accentStart, palette.accentCyan], startPoint: .leading, endPoint: .trailing))
                            : AnyShapeStyle(palette.bgSubtleSurface)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(isOn ? palette.accentCyan.opacity(0.55) : palette.cardBorder, lineWidth: 1)
                    )
                    .frame(width: 44, height: 24)

                Circle()
                    .fill(Color.white)
                    .shadow(color: Color.black.opacity(0.22), radius: 2, x: 0, y: 1)
                    .frame(width: 18, height: 18)
                    .padding(3)
            }
            .opacity(isEnabled ? 1.0 : 0.42)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("开关")
        .accessibilityValue(isOn ? "已开启" : "已关闭")
    }
}

/// Applies `.onDrop(of: [.fileURL], ...)` in live windows while remaining clean in DEBUG `ImageRenderer` snapshots.
private struct MoleFileDropModifier: ViewModifier {
    @Environment(\.moleStaticSnapshotMode) private var staticSnapshotMode
    @Binding var isTargeted: Bool
    let perform: ([NSItemProvider]) -> Bool

    func body(content: Content) -> some View {
        if staticSnapshotMode {
            content
        } else {
            content.onDrop(of: [.fileURL], isTargeted: $isTargeted, perform: perform)
        }
    }
}

extension View {
    func moleFileDrop(isTargeted: Binding<Bool>, perform: @escaping ([NSItemProvider]) -> Bool) -> some View {
        modifier(MoleFileDropModifier(isTargeted: isTargeted, perform: perform))
    }
}

/// Pure SwiftUI gradient spinner (avoids AppKit NSProgressIndicator rendering artifacts).
struct MoleSpinner: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.moleForceReduceMotion) private var forceReduceMotion
    var size: CGFloat = 18
    @State private var angle: Double = 0

    private var reduceMotion: Bool {
        systemReduceMotion || forceReduceMotion
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        if reduceMotion {
            Circle()
                .stroke(palette.accentCyan.opacity(0.65), lineWidth: max(2.0, size * 0.14))
                .frame(width: size, height: size)
        } else {
            Circle()
                .trim(from: 0.08, to: 0.78)
                .stroke(
                    LinearGradient(colors: [palette.accentCyan, palette.accentEnd], startPoint: .leading, endPoint: .trailing),
                    style: StrokeStyle(lineWidth: max(2.2, size * 0.14), lineCap: .round)
                )
                .frame(width: size, height: size)
                .rotationEffect(.degrees(angle))
                .onAppear {
                    angle = 0
                    withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) {
                        angle = 360
                    }
                }
        }
    }
}

// MARK: - Glass Card

struct GlassCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var padding: CGFloat = 20
    var cornerRadius: CGFloat = 18
    var interactive: Bool = false
    var accentTint: Color? = nil
    @ViewBuilder var content: () -> Content

    @State private var isHovered = false

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        content()
            .padding(padding)
            .background {
                ZStack {
                    if colorScheme == .dark {
                        shape.fill(.ultraThinMaterial)
                    }
                    shape.fill(palette.bgCard)
                    if let accentTint {
                        shape.fill(
                            LinearGradient(
                                colors: [accentTint.opacity(colorScheme == .dark ? 0.14 : 0.09), .clear],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    }
                }
            }
            .overlay {
                shape.strokeBorder(
                    (interactive && isHovered) ? palette.cardHoverBorder : palette.cardBorder,
                    lineWidth: 1
                )
            }
            .shadow(
                color: palette.cardShadow,
                radius: (interactive && isHovered) ? 18 : 10,
                x: 0,
                y: (interactive && isHovered) ? 8 : 4
            )
            .offset(y: (interactive && isHovered && !reduceMotion) ? -2 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovered)
            .onHover { hovering in
                if interactive {
                    isHovered = hovering
                }
            }
    }
}

// MARK: - Squircle Module Icon

struct SquircleIcon: View {
    let symbol: String
    let colors: [Color]
    var size: CGFloat = 30
    var iconScale: CGFloat = 0.48

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay {
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.8)
                }
            Image(systemName: symbol)
                .font(.system(size: size * iconScale, weight: .semibold))
                .foregroundStyle(.white)
                .symbolRenderingMode(.hierarchical)
        }
        .frame(width: size, height: size)
        .shadow(color: (colors.first ?? .clear).opacity(0.32), radius: 5, x: 0, y: 2)
    }
}

// MARK: - Big Hero Gradient Disk Ring (DESIGN.md 4.1)

struct GradientDiskRing: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let usedFraction: Double
    let freeBytes: Int64
    let totalBytes: Int64
    var isScanning: Bool = false
    var diameter: CGFloat = 264
    var lineWidth: CGFloat = 24

    @State private var animatedFraction: Double? = nil
    @State private var shimmerPhase: Double = 0

    private var clampedFraction: Double {
        guard usedFraction.isFinite else { return 0 }
        return min(max(usedFraction, 0), 1)
    }

    private var displayFraction: Double {
        animatedFraction ?? clampedFraction
    }

    private var isCritical: Bool {
        clampedFraction >= 0.90
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let hero = ByteSizeParser.splitHeroComponents(freeBytes)
        let totalText = ByteSizeParser.formatDecimal(totalBytes)
        let usedPctText = String(format: "%.1f%%", clampedFraction * 100)

        let ringColors: [Color] = isCritical
            ? [palette.accentStart, palette.accentEnd, Color(hex: 0xFF8A2B), palette.accentOrange]
            : [palette.accentStart, palette.accentEnd, palette.accentCyan]

        ZStack {
            // Subtle outer aura glow
            Circle()
                .stroke(
                    (isCritical ? palette.accentOrange : palette.accentCyan).opacity(colorScheme == .dark ? 0.16 : 0.12),
                    lineWidth: lineWidth + 14
                )
                .blur(radius: 16)

            // Track ring
            Circle()
                .stroke(
                    colorScheme == .dark ? Color.white.opacity(0.08) : Color(hex: 0x14122B, alpha: 0.08),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )

            // Active progress gradient arc
            Circle()
                .trim(from: 0, to: max(0.015, displayFraction))
                .stroke(
                    AngularGradient(
                        gradient: Gradient(colors: ringColors),
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(360 * max(0.15, displayFraction))
                    ),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .shadow(
                    color: (isCritical ? palette.accentOrange : palette.accentCyan).opacity(0.45),
                    radius: 10,
                    x: 0,
                    y: 0
                )

            // Flowing scanning highlight
            if isScanning && !reduceMotion {
                Circle()
                    .trim(from: 0, to: 0.16)
                    .stroke(
                        LinearGradient(
                            colors: [.clear, .white.opacity(0.85), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        style: StrokeStyle(lineWidth: lineWidth * 0.48, lineCap: .round)
                    )
                    .rotationEffect(.degrees(shimmerPhase - 90))
                    .onAppear {
                        shimmerPhase = 0
                        withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) {
                            shimmerPhase = 360
                        }
                    }
            }

            // Center hero numbers
            VStack(spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(hero.value)
                        .font(.system(size: 56, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary)
                        .minimumScaleFactor(0.7)
                        .lineLimit(1)
                    Text(hero.unit)
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .foregroundStyle(palette.textSecondary)
                }

                Text("可用 / 共 \(totalText)")
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(palette.textSecondary)

                HStack(spacing: 5) {
                    Circle()
                        .fill(isCritical ? palette.accentOrange : palette.accentCyan)
                        .frame(width: 7, height: 7)
                    Text("已用 \(usedPctText)")
                        .font(.system(size: 12, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(isCritical ? palette.accentOrange : palette.textSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill((isCritical ? palette.accentOrange : palette.accentEnd).opacity(0.14))
                )
                .padding(.top, 4)
            }
            .padding(.horizontal, lineWidth + 12)
        }
        .frame(width: diameter, height: diameter)
        .onAppear {
            if reduceMotion {
                animatedFraction = clampedFraction
            } else {
                animatedFraction = 0
                withAnimation(.spring(response: 0.85, dampingFraction: 0.78)) {
                    animatedFraction = clampedFraction
                }
            }
        }
        .onChange(of: clampedFraction) { _, newValue in
            if reduceMotion {
                animatedFraction = newValue
            } else {
                withAnimation(.spring(response: 0.65, dampingFraction: 0.82)) {
                    animatedFraction = newValue
                }
            }
        }
    }
}

// MARK: - Sidebar Mini Disk Ring

struct SidebarDiskFooter: View {
    @Environment(\.colorScheme) private var colorScheme
    let disk: DiskInfo?
    let moleVersion: String?
    var moleSource: MoleRuntimeSource? = nil
    let onTap: () -> Void

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let rawPct = (disk?.usedPercent ?? 0) / 100.0
        let pct = rawPct.isFinite ? min(max(rawPct, 0), 1) : 0
        let isCritical = pct >= 0.90
        let freeText = disk.map { ByteSizeParser.formatDecimal($0.free) } ?? "--"
        let totalText = disk.map { ByteSizeParser.formatDecimal($0.total) } ?? "--"

        Button(action: onTap) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .stroke(palette.textSecondary.opacity(0.20), lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: max(0.03, pct))
                        .stroke(
                            isCritical
                                ? AnyShapeStyle(LinearGradient(colors: [Color(hex: 0xFF8A2B), palette.accentOrange], startPoint: .top, endPoint: .bottom))
                                : AnyShapeStyle(LinearGradient(colors: [palette.accentEnd, palette.accentCyan], startPoint: .top, endPoint: .bottom)),
                            style: StrokeStyle(lineWidth: 5, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                    Text("\(Int((pct * 100).rounded()))%")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(isCritical ? palette.accentOrange : palette.textPrimary)
                }
                .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 2) {
                    Text("\(freeText) 可用")
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    Text("共 \(totalText)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(moleVersion.map { "Mole \($0)" } ?? "Mole 未检测到")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(moleVersion != nil ? palette.textMuted : palette.accentOrange)
                            .lineLimit(1)
                        if moleVersion != nil, moleSource == .bundled {
                            Text("内置")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(palette.accentCyan)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(palette.accentCyan.opacity(colorScheme == .dark ? 0.16 : 0.12))
                                )
                                .fixedSize()
                        }
                    }
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(palette.bgCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(isCritical ? palette.accentOrange.opacity(0.35) : palette.cardBorder, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Page Header

struct PageHeaderView<Actions: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let subtitle: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(palette.textPrimary)
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 16)
            HStack(spacing: 10) {
                actions()
            }
        }
    }
}

// MARK: - Safety Badge & Preview Banner

struct SafetyBadge: View {
    @Environment(\.colorScheme) private var colorScheme
    let level: RiskLevel

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let color: Color = {
            switch level {
            case .safe: return palette.safe
            case .review: return palette.review
            case .caution: return palette.caution
            }
        }()

        HStack(spacing: 5) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(level.displayName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(colorScheme == .dark ? 0.16 : 0.12))
        )
    }
}

struct PreviewModeBanner: View {
    @Environment(\.colorScheme) private var colorScheme
    var message: String = "当前为预览模式，不会删除或修改任何文件。点击底部操作并二次确认后才会执行。"
    var badgeText: String = "预览模式"

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "shield.checkered")
                    .font(.system(size: 13, weight: .semibold))
                Text(badgeText)
                    .font(.system(size: 12, weight: .bold))
                    .lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(palette.accentCyan)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(palette.accentCyan.opacity(colorScheme == .dark ? 0.18 : 0.14))
            )

            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(3)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            palette.accentStart.opacity(colorScheme == .dark ? 0.30 : 0.10),
                            palette.accentCyan.opacity(colorScheme == .dark ? 0.16 : 0.08),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(palette.accentCyan.opacity(0.32), lineWidth: 1)
                )
        )
    }
}

// MARK: - Diagonal Stripes for Unmeasured / Unavailable Space

struct DiagonalStripePattern: View {
    var stripeColor: Color = Color.gray.opacity(0.32)
    var spacing: CGFloat = 10
    var lineWidth: CGFloat = 3

    var body: some View {
        Canvas { ctx, size in
            guard size.width.isFinite, size.height.isFinite,
                  size.width > 0, size.height > 0,
                  spacing.isFinite, spacing >= 1.0,
                  lineWidth.isFinite, lineWidth > 0
            else { return }
            let maxDim = size.width + size.height
            guard maxDim.isFinite else { return }
            var path = Path()
            var x: CGFloat = -size.height
            while x < maxDim {
                path.move(to: CGPoint(x: x, y: size.height))
                path.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += spacing
            }
            ctx.stroke(path, with: .color(stripeColor), lineWidth: lineWidth)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Collapsible Terminal Log Card

struct TerminalLogCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let logText: String
    let isRunning: Bool
    @Binding var isExpanded: Bool

    @State private var copied = false

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(palette.accentCyan)
                            .frame(width: 14)
                        Image(systemName: "terminal.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.accentCyan)
                        Text(title)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        if isRunning {
                            MoleSpinner(size: 13)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if !logText.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(logText, forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                            copied = false
                        }
                    } label: {
                        Label(copied ? "已复制" : "复制日志", systemImage: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if isExpanded {
                Divider()
                    .overlay(Color.white.opacity(0.08))

                ScrollViewReader { proxy in
                    ScrollView([.vertical, .horizontal]) {
                        Text(logText.isEmpty ? "等待输出…" : logText)
                            .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                            .foregroundStyle(Color(hex: 0xD6E0F5))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                        Color.clear.frame(height: 1).id("LOG_BOTTOM")
                    }
                    .frame(minHeight: 150, maxHeight: 260)
                    .background(Color(hex: 0x09071A))
                    .onChange(of: logText.count) { _, _ in
                        proxy.scrollTo("LOG_BOTTOM", anchor: .bottom)
                    }
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(palette.bgCard)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(palette.cardBorder, lineWidth: 1)
        )
    }
}

// MARK: - Custom Button Styles (No bare prototype text buttons!)

struct PrimaryGradientButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let palette = MolePalette(colorScheme: colorScheme)
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(palette.accentGradient)
                    .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1.0) : 0.45)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
            )
            .shadow(color: palette.accentEnd.opacity(isEnabled ? 0.32 : 0), radius: 8, x: 0, y: 4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct DestructiveGradientButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0xE24C35), Color(hex: 0xC62E22)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1.0) : 0.45)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.20), lineWidth: 1)
            )
            .shadow(color: Color(hex: 0xE24C35).opacity(isEnabled ? 0.35 : 0), radius: 8, x: 0, y: 4)
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryGlassButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let palette = MolePalette(colorScheme: colorScheme)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(palette.textPrimary.opacity(isEnabled ? 1 : 0.45))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(palette.bgSubtleSurface.opacity(configuration.isPressed ? 0.75 : 1.0))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(palette.cardBorder, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

// MARK: - Flowing Progress Bar

struct FlowingProgressBar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.moleForceReduceMotion) private var forceReduceMotion
    @Environment(\.moleStaticSnapshotMode) private var staticSnapshotMode
    var progress: Double? = nil
    var colors: [Color]? = nil
    var height: CGFloat = 6

    @State private var phase: CGFloat = -0.36

    private var reduceMotion: Bool {
        systemReduceMotion || forceReduceMotion
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let activeColors = colors ?? [palette.accentStart, palette.accentCyan, palette.accentEnd]
        GeometryReader { geo in
            let w = (geo.size.width.isFinite && geo.size.width > 0) ? geo.size.width : 0
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(palette.bgSubtleSurface)
                if let progress {
                    let safeProgress = progress.isFinite ? min(max(progress, 0), 1) : 0
                    Capsule(style: .continuous)
                        .fill(LinearGradient(colors: activeColors, startPoint: .leading, endPoint: .trailing))
                        .frame(width: min(w, max(w > 0 ? 8 : 0, w * safeProgress)))
                        .animation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.85), value: safeProgress)
                } else if w > 0 {
                    Capsule(style: .continuous)
                        .fill(LinearGradient(colors: activeColors, startPoint: .leading, endPoint: .trailing))
                        .frame(width: min(w, max(60, w * 0.36)))
                        .offset(x: (reduceMotion || staticSnapshotMode) ? w * 0.30 : phase * w)
                        .onAppear {
                            guard !reduceMotion && !staticSnapshotMode else { return }
                            phase = -0.36
                            withAnimation(.easeInOut(duration: 1.35).repeatForever(autoreverses: false)) {
                                phase = 1.05
                            }
                        }
                }
            }
            .clipShape(Capsule(style: .continuous))
        }
        .frame(height: height)
    }
}

// MARK: - Terminal Handoff Helper (Never auto-executes destructive commands)

@MainActor
enum TerminalHandoff {
    /// Copies the exact command to clipboard and activates Terminal.app without executing destructive flags.
    static func copyAndOpenTerminal(command: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        if let terminalURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            NSWorkspace.shared.openApplication(at: terminalURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    static func revealInFinder(path: String) {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        guard FileManager.default.fileExists(atPath: expanded) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
