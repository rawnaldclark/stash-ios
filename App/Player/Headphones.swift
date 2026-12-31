import Observation
import StashKit
import SwiftUI

/// Whether the music goes on when headphones that were pulled out are back, as the listener set it (Android's HeadphonePreference). Off at first.
@MainActor @Observable
final class Headphones {
    var resumes: Bool {
        didSet {
            guard resumes != oldValue else { return }
            defaults.set(resumes, forKey: Self.key)
            player.resumesOnReconnect = resumes
        }
    }
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "headphonesResume"

    init(player: Player, defaults: UserDefaults = .standard) {
        self.player = player
        self.defaults = defaults
        resumes = defaults.bool(forKey: Self.key)
        player.resumesOnReconnect = resumes
    }

    /// Reads it again: see `StashApp.openAgain`.
    func read() { resumes = defaults.bool(forKey: Self.key) }
}

/// Its part of Settings › Playback.
struct HeadphoneRows: View {
    @Environment(Headphones.self) private var headphones

    var body: some View {
        @Bindable var headphones = headphones
        SettingsToggleRow("Resume when headphones reconnect", "If unplugging paused the music, it picks up again when they're back within a few minutes.", $headphones.resumes)
    }
}
