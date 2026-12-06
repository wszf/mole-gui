import MoleCore
import SwiftUI

public enum AppAppearance: String, CaseIterable, Identifiable, Sendable {
    case dark
    case light
    case system

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dark: return "深色（推荐）"
        case .light: return "浅色"
        case .system: return "跟随系统"
        }
    }

    public var colorScheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

public extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

/// Design tokens strictly aligned with DESIGN.md.
public struct MolePalette {
    public let isDark: Bool

    public init(colorScheme: ColorScheme) {
        self.isDark = colorScheme == .dark
    }

    // Surfaces
    public var bgBase: Color {
        isDark ? Color(hex: 0x07031A) : Color(hex: 0xF4F6FB)
    }

    public var bgBaseTopGlow: Color {
        isDark ? Color(hex: 0x1D1B6A, alpha: 0.42) : Color(hex: 0xDDE3FA, alpha: 0.55)
    }

    public var bgCard: Color {
        isDark ? Color(hex: 0x12103A, alpha: 0.82) : Color(hex: 0xFFFFFF, alpha: 0.96)
    }

    public var bgCardElevated: Color {
        isDark ? Color(hex: 0x19164B, alpha: 0.92) : Color(hex: 0xFFFFFF)
    }

    public var bgSubtleSurface: Color {
        isDark ? Color(hex: 0x1D1B52, alpha: 0.55) : Color(hex: 0xEDF0F8)
    }

    public var cardBorder: Color {
        isDark ? Color.white.opacity(0.10) : Color(hex: 0x373AAA, alpha: 0.10)
    }

    public var cardHoverBorder: Color {
        isDark ? Color(hex: 0x6C63FF, alpha: 0.45) : Color(hex: 0x5B54E6, alpha: 0.35)
    }

    public var cardShadow: Color {
        isDark ? Color.black.opacity(0.40) : Color(hex: 0x14122B, alpha: 0.07)
    }

    // Accents
    public var accentStart: Color {
        Color(hex: 0x373AAA)
    }

    public var accentEnd: Color {
        isDark ? Color(hex: 0x6C63FF) : Color(hex: 0x5B54E6)
    }

    public var accentCyan: Color {
        isDark ? Color(hex: 0x3DD6F5) : Color(hex: 0x1FB8D9)
    }

    public var accentOrange: Color {
        Color(hex: 0xE24C35)
    }

    public var accentGradient: LinearGradient {
        LinearGradient(colors: [accentStart, accentEnd], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    public var destructiveGradient: LinearGradient {
        LinearGradient(colors: [Color(hex: 0xE24C35), Color(hex: 0xC83228)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    // Text
    public var textPrimary: Color {
        isDark ? Color(hex: 0xE4E9F5) : Color(hex: 0x14122B)
    }

    public var textSecondary: Color {
        isDark ? Color(hex: 0xABA4BC) : Color(hex: 0x575466)
    }

    public var textMuted: Color {
        isDark ? Color(hex: 0x848AC2, alpha: 0.72) : Color(hex: 0x575466, alpha: 0.65)
    }

    // Safety / Semantic
    public var safe: Color { Color(hex: 0x34C759) }
    public var review: Color { Color(hex: 0xFFB020) }
    public var caution: Color { Color(hex: 0xE24C35) }

    // 8-color harmonious chart palette (indigo, violet, cyan, mint, amber, orange, pink, slate)
    public var chartColors: [Color] {
        if isDark {
            return [
                Color(hex: 0x4E54D9), // indigo
                Color(hex: 0x7C63FF), // violet
                Color(hex: 0x2FC6EC), // cyan
                Color(hex: 0x2EC997), // mint
                Color(hex: 0xF5AE2D), // amber
                Color(hex: 0xE86A42), // orange
                Color(hex: 0xDF5B99), // pink
                Color(hex: 0x6F7394), // gray
            ]
        } else {
            return [
                Color(hex: 0x3F46C4),
                Color(hex: 0x6E56E8),
                Color(hex: 0x18A4C9),
                Color(hex: 0x1EA67A),
                Color(hex: 0xD98E14),
                Color(hex: 0xD95830),
                Color(hex: 0xC94684),
                Color(hex: 0x747896),
            ]
        }
    }

    public func chartColor(at index: Int) -> Color {
        let palette = chartColors
        return palette[abs(index) % palette.count]
    }

    /// Distinct, DESIGN.md-harmonious colors for all 12 disk classification categories
    /// with calibrated contrast for both dark (`#07031A`) and light (`#F4F6FB`) modes.
    public func categoryColor(for category: DiskItemCategory) -> Color {
        if isDark {
            switch category {
            case .codeRepo:       return Color(hex: 0x4773F2) // cobalt indigo
            case .gitObjects:     return Color(hex: 0xE34C7C) // crimson rose
            case .cache:          return Color(hex: 0xD99A1E) // warm gold
            case .buildArtifacts: return Color(hex: 0x1FB37A) // emerald mint
            case .dependencies:   return Color(hex: 0xE3623B) // coral orange
            case .toolchains:     return Color(hex: 0x76B526) // chartreuse lime
            case .media:          return Color(hex: 0x8A63F2) // vivid violet
            case .archives:       return Color(hex: 0x1DB4CC) // sky cyan
            case .documents:      return Color(hex: 0x4E8FD1) // steel azure
            case .applications:   return Color(hex: 0xC256DB) // orchid purple
            case .system:         return Color(hex: 0x7A82A8) // cool silver-indigo
            case .other:          return Color(hex: 0x626882) // neutral slate
            }
        } else {
            switch category {
            case .codeRepo:       return Color(hex: 0x3358CC)
            case .gitObjects:     return Color(hex: 0xC2275A)
            case .cache:          return Color(hex: 0xB37608)
            case .buildArtifacts: return Color(hex: 0x118D5C)
            case .dependencies:   return Color(hex: 0xC74620)
            case .toolchains:     return Color(hex: 0x568712)
            case .media:          return Color(hex: 0x6A42D6)
            case .archives:       return Color(hex: 0x0E8499)
            case .documents:      return Color(hex: 0x2C6CA6)
            case .applications:   return Color(hex: 0x9733B0)
            case .system:         return Color(hex: 0x545C80)
            case .other:          return Color(hex: 0x666C85)
            }
        }
    }
}

/// Full-window ambient background matching DESIGN.md (`#07031A` with indigo glow in dark, `#F4F6FB` in light).
struct MoleCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        ZStack {
            palette.bgBase
            RadialGradient(
                colors: [palette.bgBaseTopGlow, .clear],
                center: UnitPoint(x: 0.12, y: 0.04),
                startRadius: 20,
                endRadius: 640
            )
            RadialGradient(
                colors: [
                    (colorScheme == .dark ? Color(hex: 0x3DD6F5, alpha: 0.08) : Color(hex: 0x1FB8D9, alpha: 0.07)),
                    .clear,
                ],
                center: UnitPoint(x: 0.88, y: 0.85),
                startRadius: 20,
                endRadius: 520
            )
        }
        .ignoresSafeArea()
    }
}
