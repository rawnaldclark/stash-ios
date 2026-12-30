import Foundation
import Observation
import StashKit

/// The equalizer as the listener set it, kept on this phone and given to the player.
@MainActor @Observable
final class Sound {
    private(set) var equalizer: Equalizer
    /// "Hold to compare" is held.
    private(set) var isComparing = false
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "equalizer"

    init(player: Player, defaults: UserDefaults = .standard) {
        self.player = player
        self.defaults = defaults
        equalizer = Self.kept(in: defaults)
        player.setEqualizer(equalizer)
    }

    /// Reads it again: see `StashApp.openAgain`.
    func read() {
        equalizer = Self.kept(in: defaults)
        player.setEqualizer(equalizer)
    }
    private static func kept(in defaults: UserDefaults) -> Equalizer { defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Equalizer.self, from: $0) } ?? Equalizer() }

    func setOn(_ on: Bool) { change { $0.on = on } }
    /// Any other change means that the listener wants to hear it, so it turns the equalizer on.
    func edit(_ work: (inout Equalizer) -> Void) {
        change {
            work(&$0)
            $0.on = true
        }
    }
    func rename(_ look: String, _ name: String) { change { $0.rename(look, name) } }
    func delete(_ look: String) { change { $0.delete(look) } }

    func compare(_ held: Bool) {
        let held = held && equalizer.on
        guard held != isComparing else { return }
        isComparing = held
        player.setEqualizer(equalizer, comparing: held)
    }

    private func change(_ work: (inout Equalizer) -> Void) {
        var new = equalizer
        work(&new)
        guard new != equalizer else { return }
        equalizer = new
        if !new.on { isComparing = false }
        player.setEqualizer(new, comparing: isComparing)
        if let data = try? JSONEncoder().encode(new) { defaults.set(data, forKey: Self.key) }
    }
}
