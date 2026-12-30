import Observation
import StashKit
import SwiftUI

/// Crossfade as the listener set it, kept on this phone and given to the player (Android's CrossfadePreference). Off at first.
@MainActor @Observable
final class Crossfading {
    var isOn: Bool { didSet { if isOn != oldValue { defaults.set(isOn, forKey: "crossfade"); tell() } } }
    var seconds: Int { didSet { if seconds != oldValue { defaults.set(seconds, forKey: "crossfadeSeconds"); tell() } } }
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let defaults: UserDefaults

    init(player: Player, defaults: UserDefaults = .standard) {
        self.player = player
        self.defaults = defaults
        (isOn, seconds) = Self.kept(in: defaults)
        tell()
    }

    /// Reads it again: see `StashApp.openAgain`.
    func read() { (isOn, seconds) = Self.kept(in: defaults) }
    private static func kept(in defaults: UserDefaults) -> (Bool, Int) {
        let kept = defaults.integer(forKey: "crossfadeSeconds")
        return (defaults.bool(forKey: "crossfade"), Crossfade.choices.contains(kept) ? kept : Crossfade.usual)
    }

    private func tell() { player.setCrossfade(isOn ? Double(seconds) : 0) }
}

/// Crossfade in Settings › Playback, with its length while it is on.
struct CrossfadeRows: View {
    @Environment(Crossfading.self) private var crossfading
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    /// Where the slider is while a finger is on it: the player hears of it once.
    @State private var dragged: Double?

    var body: some View {
        @Bindable var crossfading = crossfading
        let seconds = dragged.map { Int($0.rounded()) } ?? crossfading.seconds
        SettingsToggleRow("Crossfade", "Blend into the next song. Skips still cut.", $crossfading.isOn)
        if crossfading.isOn {
            SettingsLine()
            VStack(spacing: 4) {
                HStack {
                    Text("Duration").stashFont(.body).foregroundStyle(Color(palette.text))
                    Spacer()
                    Text("\(seconds) sec").stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary))
                }
                .accessibilityHidden(true)
                Slider(value: Binding { dragged ?? Double(crossfading.seconds) } set: { dragged = $0 },
                       in: Double(Crossfade.choices.lowerBound)...Double(Crossfade.choices.upperBound), step: 1) { isDragging in
                    guard !isDragging, let there = dragged else { return }
                    crossfading.seconds = Int(there.rounded())
                    dragged = nil
                }
                .tint(album.accent)
                .accessibilityLabel("Crossfade duration")
                .accessibilityValue("\(seconds) sec")
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 14)
        }
    }
}
