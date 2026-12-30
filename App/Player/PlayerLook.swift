import StashKit
import SwiftUI

/// How Now Playing looks without Full art, kept on this phone (Android's NowPlayingPreference): the colours behind it, and where the song's title is.
@MainActor @Observable
final class PlayerLook {
    enum Glow: String, CaseIterable {
        case soft, classic
        var name: String { self == .soft ? "Soft glow" : "Classic" }
    }

    /// "Ambient motion": the album's colours are behind the player, and turn slowly.
    var isAmbient: Bool { didSet { if isAmbient != oldValue { defaults.set(isAmbient, forKey: "playerAmbient") } } }
    var glow: Glow { didSet { if glow != oldValue { defaults.set(glow.rawValue, forKey: "playerGlow") } } }
    /// The title is in the middle, between its two buttons, instead of at the left.
    var isCentered: Bool { didSet { if isCentered != oldValue { defaults.set(isCentered, forKey: "playerCentered") } } }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        (isAmbient, glow, isCentered) = Self.kept(in: defaults)
    }

    /// Reads it again: see `StashApp.openAgain`.
    func read() { (isAmbient, glow, isCentered) = Self.kept(in: defaults) }
    private static func kept(in defaults: UserDefaults) -> (Bool, Glow, Bool) {
        (defaults.object(forKey: "playerAmbient") == nil || defaults.bool(forKey: "playerAmbient"), defaults.string(forKey: "playerGlow").flatMap(Glow.init) ?? .soft, defaults.bool(forKey: "playerCentered"))
    }
}

/// Android's AmbientBackground and ClassicAmbientBackground: three lights in the album's colours turn around the middle.
struct Ambient: View {
    @Environment(PlayerLook.self) private var look
    @Environment(\.colorScheme) private var scheme
    @Environment(\.ground) private var ground
    @Environment(\.album) private var album
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var turning = false

    private struct Orb { let size, start, period, dark, light: Double }
    /// The soft ones are half as strong again.
    private static let orbs = [
        Orb(size: 1.3, start: 0, period: 12, dark: 0.35, light: 0.22),
        Orb(size: 1.105, start: 120, period: 16, dark: 0.25, light: 0.15),
        Orb(size: 0.91, start: 240, period: 20, dark: 0.2, light: 0.11),
    ]

    var body: some View {
        if look.isAmbient {
            GeometryReader { g in
                let unit = min(g.size.width, g.size.height)
                ZStack {
                    Color(ground == .light ? ARGB(0xFFF4F1FA) : ground.palette.background)
                    light(Self.orbs[0], Color(album.roles.dom), unit: unit)
                    light(Self.orbs[1], Color(vibrant), unit: unit)
                    light(Self.orbs[2], Color(album.roles.mut), unit: unit)
                }
                .frame(width: g.size.width, height: g.size.height)
                .clipped()
            }
            .onAppear { turning = !reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled }
            .accessibilityHidden(true)
        } else {
            Color(ground.palette.background).accessibilityHidden(true)
        }
    }

    private var isSoft: Bool { look.glow == .soft }
    /// The other two are light enough for a light ground already.
    private var vibrant: ARGB { !isSoft && scheme == .light ? ARGB(0xFFFFFFFF).over(album.roles.vib, alpha: 0.25) : album.roles.vib }

    private func light(_ orb: Orb, _ colour: Color, unit: CGFloat) -> some View {
        let side = unit * orb.size, strength = (scheme == .light ? orb.light : orb.dark) * (isSoft ? 1.5 : 1), c = colour.opacity(strength)
        return Circle()
            .fill(RadialGradient(stops: [.init(color: c, location: isSoft ? 0.3 : 1), .init(color: c.opacity(isSoft ? 0 : 1), location: 1)], center: .center, startRadius: 0, endRadius: side / 2))
            .frame(width: side, height: side)
            .offset(x: unit * 0.18)
            .rotationEffect(.degrees(orb.start + (turning ? 360 : 0)))
            .animation(turning ? .linear(duration: orb.period).repeatForever(autoreverses: false) : nil, value: turning)
    }
}

/// The two rows about it in Appearance, above the others of Now Playing.
struct PlayerLookRows: View {
    @Environment(PlayerLook.self) private var look
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var look = look
        SettingsToggleRow("Ambient motion", "Moving color behind Now Playing", $look.isAmbient)
        // It only means something while there is a glow.
        if look.isAmbient { SettingsSegments(choices: PlayerLook.Glow.allCases.map { ($0, $0.name) }, picked: $look.glow).padding(.horizontal, 10).padding(.bottom, 10) }
        SettingsLine()
        VStack(alignment: .leading, spacing: 10) {
            Text("Title alignment").stashFont(.body).foregroundStyle(Color(palette.text))
            SettingsSegments(choices: [(true, "Center"), (false, "Left")], picked: $look.isCentered)
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 14)
        SettingsLine()
    }
}
