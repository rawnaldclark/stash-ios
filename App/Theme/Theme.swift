import StashKit
import SwiftUI

extension Color {
    init(_ c: ARGB) { self.init(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha) }
}

private struct PaletteKey: EnvironmentKey { static let defaultValue = Palette.dark }

extension EnvironmentValues {
    var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }
}

private struct PageSchemeKey: EnvironmentKey { static let defaultValue: ColorScheme? = nil }

extension EnvironmentValues {
    /// The phone's own light or dark, where a page wears the other one: a sheet that opens from there goes by it.
    var pageScheme: ColorScheme? {
        get { self[PageSchemeKey.self] }
        set { self[PageSchemeKey.self] = newValue }
    }
}

private struct StashTheme: ViewModifier {
    @Environment(\.colorScheme) private var here
    @Environment(\.pageScheme) private var phone
    func body(content: Content) -> some View {
        let scheme = phone ?? here, palette = scheme == .dark ? Palette.dark : .light
        content
            .environment(\.colorScheme, scheme)
            .environment(\.palette, palette)
            .tint(Color(palette.accent))
            .foregroundStyle(Color(palette.text))
    }
}

extension View {
    /// Android's StashTheme: the palette follows the phone's light or dark setting.
    func stashTheme() -> some View { modifier(StashTheme()) }
}

/// Android's StashTypography: Space Grotesk for headings, Inter for the rest. Sizes follow Dynamic Type.
enum StashFont {
    case headline, title, titleSmall, section, body, bodyStrong, bodySmall, label

    var font: Font {
        switch self {
        // The semibold file calls itself "SpaceGrotesk-Medium" inside.
        case .headline: .custom("SpaceGrotesk-Medium", size: 28, relativeTo: .title)
        case .title: .custom("SpaceGrotesk-Medium", size: 22, relativeTo: .title2)
        case .titleSmall: .custom("SpaceGrotesk-Medium", size: 16, relativeTo: .headline)
        case .section: .custom("SpaceGrotesk-Medium", size: 14, relativeTo: .subheadline)
        case .body: .custom("Inter-Regular", size: 14, relativeTo: .body)
        case .bodyStrong: .custom("Inter-SemiBold", size: 14, relativeTo: .body)
        case .bodySmall: .custom("Inter-Regular", size: 12, relativeTo: .caption)
        case .label: .custom("Inter-Medium", size: 12, relativeTo: .caption)
        }
    }
}

extension View {
    func stashFont(_ f: StashFont) -> some View { font(f.font) }
}
