import StashKit
import SwiftUI

/// Which buttons the player's top bar has, and which one is beside the title, as the listener set it on this phone (Android's NowPlayingPreference).
@MainActor @Observable
final class PlayerButtons {
    private(set) var pins: Set<PlayerAction>
    var title: TitleButton { didSet { if title != oldValue { defaults.set(title.key, forKey: "playerTitleButton") } } }
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        (pins, title) = Self.kept(in: defaults)
    }

    /// Reads it again: see `StashApp.openAgain`.
    func read() { (pins, title) = Self.kept(in: defaults) }
    private static func kept(in defaults: UserDefaults) -> (Set<PlayerAction>, TitleButton) {
        (PlayerAction.pins(defaults.stringArray(forKey: "playerPins")), TitleButton(defaults.string(forKey: "playerTitleButton")))
    }

    var isFull: Bool { pins.count >= PlayerAction.mostPins }
    /// False when the bar has no place for it.
    @discardableResult
    func toggle(_ action: PlayerAction) -> Bool {
        guard let now = action.toggled(in: pins) else { return false }
        pins = now
        defaults.set(PlayerAction.allCases.filter(now.contains).map(\.rawValue), forKey: "playerPins")
        return true
    }
    func reset() {
        pins = PlayerAction.usualPins
        defaults.removeObject(forKey: "playerPins")
    }
}

extension PlayerAction {
    var icon: String {
        switch self {
        case .airplay: "airplayaudio"
        case .radio: "dot.radiowaves.left.and.right"
        case .lyrics: "quote.bubble"
        case .queue: "music.note.list"
        case .session: "person.2.wave.2"
        case .save: "text.badge.plus"
        case .share: "square.and.arrow.up"
        case .post: "globe"
        case .album: "square.stack"
        case .artist: "person"
        case .speed: "gauge.with.dots.needle.67percent"
        case .sound: "slider.vertical.3"
        case .quality: "waveform"
        case .download: "arrow.down.circle"
        }
    }
}

extension TitleButton {
    var icon: String {
        switch self {
        case .sleep: "moon.fill"
        case .nothing: "nosign"
        case .action(let action): action.icon
        }
    }
}

/// One of the song's buttons, in the top bar or beside the title: lit while it is doing something (Android's actionVisual).
struct PlayerActionButton: View {
    let action: PlayerAction
    let track: Track
    let isReading: Bool
    var size: CGFloat = 18
    let tap: (PlayerAction) -> Void
    @Environment(Player.self) private var player
    @Environment(Sound.self) private var sound
    @Environment(Tuner.self) private var tuner
    @Environment(Downloads.self) private var downloads
    @Environment(\.album) private var album

    var body: some View {
        switch action {
        case .airplay: AirPlayButton(size: size)
        case .radio: RadioButton(track: track)
        case .download where downloads.isFetching(track):
            ProgressView().controlSize(.small).frame(width: 48, height: 48).accessibilityLabel("Downloading")
        default: IconButton(icon, LocalizedStringKey(name), size: size) { tap(action) }.foregroundStyle(isLit ? AnyShapeStyle(album.accent) : AnyShapeStyle(.primary))
        }
    }

    private var icon: String { action == .download && track.isHere ? "checkmark.circle" : action.icon }
    private var isLit: Bool {
        switch action {
        case .lyrics: isReading
        case .speed: player.speed != 1 || Tuning.isRetuned(tuner.hz)
        case .sound: sound.equalizer.on
        default: false
        }
    }
    private var name: String {
        switch action {
        case .lyrics: isReading ? "Hide lyrics" : action.name
        case .queue: "Up next"
        case .speed: PlayerAction.speed(player.speed, tuner.hz)
        case .download: track.isHere ? "Downloaded" : action.name
        default: action.name
        }
    }
}

extension Downloads {
    func isFetching(_ track: Track) -> Bool { track.stream.map { song in active.contains { $0.id == song.id } } ?? false }
}

extension PlayerAction {
    /// "Playback speed · 1.5x · A432".
    static func speed(_ speed: Double, _ hz: Double) -> String {
        let now = [speed == 1 ? nil : PlaybackSpeed.words(speed), Tuning.isRetuned(hz) ? "A" + Tuning.number(hz) : nil].compactMap { $0 }
        return (["Playback speed"] + now).joined(separator: " · ")
    }
}

/// Which buttons the top bar has: each in it or in the menu, and the one beside the title (Android's pin editor).
struct PlayerButtonsSheet: View {
    let now: PlayerBar.Now
    /// Pins that this screen has no room for.
    let noRoom: [PlayerAction]
    @Environment(PlayerButtons.self) private var buttons
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    /// Goes up when the bar was full.
    @State private var refused = 0

    private static let full = "The top bar is full. Unpin one to make room."

    var body: some View {
        let all = PlayerBar.choices(buttons.pins, now), pinned = all.filter { buttons.pins.contains($0) && $0 != .queue } + (buttons.pins.contains(.queue) ? [.queue] : [])
        VStack(spacing: 0) {
            ZStack {
                Text("Customize top bar").stashFont(.titleSmall).accessibilityAddTraits(.isHeader)
                HStack {
                    Spacer()
                    Button("Done") { dismiss() }.stashFont(.label).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(minHeight: 44)
                }
            }
            .padding(.horizontal, 24)
            Text(buttons.isFull ? Self.full : "Pin up to \(PlayerAction.mostPins) actions to the top bar. The rest stay in the menu.")
                .stashFont(.bodySmall).foregroundStyle(buttons.isFull ? album.ink : Color(palette.textSecondary)).multilineTextAlignment(.center).padding(.horizontal, 24).padding(.bottom, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    label("In the top bar · \(buttons.pins.count) of \(PlayerAction.mostPins)")
                    if pinned.isEmpty { Text("Nothing pinned. The top bar keeps just the menu button.").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.horizontal, 20).padding(.vertical, 14) }
                    ForEach(pinned) { row($0, isPinned: true) }
                    label("In the menu")
                    ForEach(all.filter { !buttons.pins.contains($0) }) { row($0, isPinned: false) }
                    label("Beside the title")
                    ForEach(TitleButton.all, id: \.self) { choice($0) }
                    if buttons.pins != PlayerAction.usualPins {
                        Button("Reset to AirPlay, Radio and Queue") { buttons.reset() }.stashFont(.label).foregroundStyle(album.ink).buttonStyle(Pressed()).frame(maxWidth: .infinity, minHeight: 48).padding(.top, 8)
                    }
                }
                .padding(.bottom, 24)
                .animation(.easeInOut(duration: 0.2), value: buttons.pins)
            }
        }
        .padding(.top, 20)
        .foregroundStyle(Color(palette.text))
        .sensoryFeedback(.error, trigger: refused)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }

    private func label(_ text: String) -> some View {
        Text(text).stashFont(.label).foregroundStyle(Color(palette.textSecondary)).accessibilityAddTraits(.isHeader).padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)
    }

    private func row(_ action: PlayerAction, isPinned: Bool) -> some View {
        let isDim = !isPinned && buttons.isFull
        return Button {
            guard !buttons.toggle(action) else { return }
            refused += 1
            AccessibilityNotification.Announcement(Self.full).post()
        } label: {
            line(action.icon, action.name, now.reason(action) ?? (noRoom.contains(action) ? "In the menu for now: no room on this screen" : nil)) {
                Image(systemName: isPinned ? "pin.fill" : "pin").foregroundStyle(isPinned ? album.accent : Color(palette.textSecondary).opacity(isDim ? 0.38 : 1))
            }
        }
        .buttonStyle(Pressed())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(action.name)
        .accessibilityValue(isPinned ? "Pinned to the top bar" : isDim ? "In the menu. The top bar is full" : "In the menu")
        .accessibilityAddTraits(isPinned ? [.isButton, .isSelected] : .isButton)
    }

    private func choice(_ choice: TitleButton) -> some View {
        let isPicked = buttons.title == choice
        return Button { buttons.title = choice } label: {
            line(choice.icon, choice.name, choice.action.flatMap(now.reason)) { if isPicked { Image(systemName: "checkmark").foregroundStyle(album.accent) } }
        }
        .buttonStyle(Pressed())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(choice.name)
        .accessibilityValue(isPicked ? "Beside the title" : "Not beside the title")
        .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
    }

    private func line(_ icon: String, _ name: String, _ note: String?, @ViewBuilder _ end: () -> some View) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 18)).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).stashFont(.body)
                if let note { Text(note).stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)) }
            }
            Spacer(minLength: 0)
            end().font(.system(size: 17))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }
}

/// The streaming switches of Settings › Audio & Quality, to change them while a song is on (Android's StreamingQualitySheet).
struct QualitySheet: View {
    @Environment(Streams.self) private var streams
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var streams = streams
        ScrollView {
            VStack(spacing: 0) {
                Text("Streaming quality").stashFont(.titleSmall).accessibilityAddTraits(.isHeader).padding(.bottom, 4)
                Text("Changes apply from the next song").stashFont(.body).foregroundStyle(Color(palette.textSecondary)).padding(.bottom, 12)
                SettingsToggleRow("Lossless", !streams.isLossless ? "Off: songs play from YouTube" : streams.hasTidal ? "Streams in FLAC" : "No lossless source set up yet", $streams.isLossless)
                SettingsToggleRow("Data saver", "Lower quality streams on mobile data", $streams.savesData)
                if streams.isLossless { SettingsToggleRow("Prefer Tidal AAC while streaming", "Smaller streams when Tidal has the song", $streams.prefersAAC) }
                Text("FLAC and AAC from Tidal count toward today's Tidal allowance. Lossless off saves it.")
                    .stashFont(.bodySmall).foregroundStyle(Color(palette.textSecondary)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 15).padding(.top, 12)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(Color(palette.text))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
    }
}
