#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A colour as Android's `Color.kt` writes it: 0xAARRGGBB.
public struct ARGB: Equatable, Sendable {
    public let value: UInt32
    public init(_ value: UInt32) { self.value = value }
    public var alpha: Double { Double(value >> 24 & 0xFF) / 255 }
    public var red: Double { Double(value >> 16 & 0xFF) / 255 }
    public var green: Double { Double(value >> 8 & 0xFF) / 255 }
    public var blue: Double { Double(value & 0xFF) / 255 }

    /// WCAG relative luminance of the opaque colour.
    public var luminance: Double {
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    public func contrast(with other: ARGB) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

/// What the app is drawn on (Android's Ground).
public enum ThemeGround: Sendable {
    case dark, black, light
    public var palette: Palette {
        switch self {
        case .dark: .dark
        case .black: .black
        case .light: .light
        }
    }
}

/// The Android app's theme grounds (core/ui theme/Color.kt), with the neutral accent it wears while nothing plays.
public struct Palette: Equatable, Sendable {
    public let background, surface, elevated: ARGB
    public let text, textSecondary, textTertiary: ARGB
    public let glass, glassBorder, glassBorderBright: ARGB
    public let accent, onAccent: ARGB

    // The same in light and dark.
    public static let success = ARGB(0xFF10B981), warning = ARGB(0xFFF59E0B), error = ARGB(0xFFEF4444)
    public static let spotify = ARGB(0xFF1DB954), youtube = ARGB(0xFFFF0033), lastFm = ARGB(0xFFD51007), listenBrainz = ARGB(0xFFEB743B)

    public static let dark = Palette(
        background: ARGB(0xFF06060C), surface: ARGB(0xFF0D0D18), elevated: ARGB(0xFF1A1A2E),
        text: ARGB(0xFFE8E8F0), textSecondary: ARGB(0xFFA0A0B8), textTertiary: ARGB(0xFF606078),
        glass: ARGB(0x0AFFFFFF), glassBorder: ARGB(0x0FFFFFFF), glassBorderBright: ARGB(0x24FFFFFF),
        accent: ARGB(0xFFCCCCCC), onAccent: ARGB(0xFF121212)
    )

    /// "Pure black (AMOLED)": the dark theme on true black.
    public static let black = Palette(
        background: ARGB(0xFF000000), surface: ARGB(0xFF000000), elevated: dark.elevated,
        text: dark.text, textSecondary: dark.textSecondary, textTertiary: dark.textTertiary,
        glass: dark.glass, glassBorder: dark.glassBorder, glassBorderBright: dark.glassBorderBright,
        accent: dark.accent, onAccent: dark.onAccent
    )

    public static let light = Palette(
        background: ARGB(0xFFF6F3FF), surface: ARGB(0xFFFFFFFF), elevated: ARGB(0xFFEEE7FC),
        text: ARGB(0xFF1A0B2E), textSecondary: ARGB(0xFF5B4680), textTertiary: ARGB(0xFF8B7AB0),
        glass: ARGB(0x0F7C3AED), glassBorder: ARGB(0x1F7C3AED), glassBorderBright: ARGB(0x337C3AED),
        accent: ARGB(0xFF4D4D4D), onAccent: ARGB(0xFFFFFFFF)
    )
}
