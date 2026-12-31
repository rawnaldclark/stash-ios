import StashKit
import SwiftUI

extension Color {
    init(_ c: ARGB) { self.init(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: c.alpha) }
}

private struct GroundKey: EnvironmentKey { static let defaultValue = ThemeGround.dark }

extension EnvironmentValues {
    /// What the page is drawn on, and with it every colour that isn't the song's.
    var ground: ThemeGround {
        get { self[GroundKey.self] }
        set { self[GroundKey.self] = newValue }
    }
    var palette: Palette { ground.palette }
}

/// Settings › Appearance › Theme, kept on this phone (Android's ThemePreference): the phone's own light or dark at first, pure black in the dark, and the
/// colours of the song that's on.
@MainActor @Observable
final class ThemeChoice {
    enum Mode: String, CaseIterable {
        case dark, light, system
        var name: String { rawValue.capitalized }
        /// Nil: as the phone is.
        var scheme: ColorScheme? {
            switch self {
            case .dark: .dark
            case .light: .light
            case .system: nil
            }
        }
    }

    var mode: Mode { didSet { if mode != oldValue { defaults.set(mode.rawValue, forKey: "theme") } } }
    var isBlack: Bool { didSet { if isBlack != oldValue { defaults.set(isBlack, forKey: "pureBlack") } } }
    var followsSong: Bool { didSet { if followsSong != oldValue { defaults.set(followsSong, forKey: "albumColours") } } }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        (mode, isBlack, followsSong) = Self.kept(in: defaults)
    }

    /// Reads it again: see `StashApp.openAgain`.
    func read() { (mode, isBlack, followsSong) = Self.kept(in: defaults) }
    private static func kept(in defaults: UserDefaults) -> (Mode, Bool, Bool) {
        func isOn(_ name: String) -> Bool { defaults.object(forKey: name) == nil || defaults.bool(forKey: name) }
        return (defaults.string(forKey: "theme").flatMap(Mode.init) ?? .system, isOn("pureBlack"), isOn("albumColours"))
    }

    /// "Follow system · Pure black", in Settings.
    var summary: String { (mode == .system ? "Follow system" : mode.name) + (isBlack && mode != .light ? " · Pure black" : "") }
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
    @Environment(ThemeChoice.self) private var theme: ThemeChoice?
    func body(content: Content) -> some View {
        let scheme = phone ?? here, ground: ThemeGround = scheme == .light ? .light : theme?.isBlack == false ? .dark : .black, palette = ground.palette
        content
            .environment(\.colorScheme, scheme)
            .environment(\.ground, ground)
            .tint(Color(palette.accent))
            .foregroundStyle(Color(palette.text))
    }
}

extension View {
    /// Android's StashTheme: the palette follows the phone's light or dark setting, or the listener's own choice.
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
