import Observation
import StashKit
import SwiftUI

/// Puts the music to sleep after a time, or when the song ends (Android's SleepTimerController). It pauses, so the listener goes on where sleep
/// took them. It goes on while Now Playing is closed, and ends with the app: nothing plays then.
@MainActor @Observable
final class Sleep {
    private(set) var state = SleepTimer.off { didSet { player.endsWithSong = state == .endOfSong } }
    @ObservationIgnored private let player: Player
    @ObservationIgnored private let fade: Double
    @ObservationIgnored private var work: Task<Void, Never>?

    /// [fade]: how many seconds the music takes to go quiet.
    init(player: Player, fade: Double = 7) { self.player = player; self.fade = fade }

    func start(minutes: Int) { start(seconds: Double(minutes) * 60) }

    func start(seconds: Double) {
        work?.cancel()
        let end = Date().addingTimeInterval(seconds), fade = min(fade, seconds)
        state = .until(end)
        work = Task { [weak self] in
            // By the clock on the wall, looked at every minute at least: it is what the countdown shows.
            while end.timeIntervalSinceNow > fade {
                try? await Task.sleep(for: .seconds(min(60, end.timeIntervalSinceNow - fade)))
                if Task.isCancelled { return }
            }
            await self?.goQuiet(over: min(fade, max(0, end.timeIntervalSinceNow)))
        }
    }

    func startAtEndOfSong() {
        work?.cancel()
        state = .endOfSong
        let song = player.queue.current?.id
        work = Task { [weak self] in
            while !Task.isCancelled, let self {
                // The listener has gone on to another song.
                guard player.queue.current?.id == song else { return state = .off }
                let left = (player.duration - player.heard) / player.speed
                // Quiet just before the end: a moment too late and the next song has begun.
                if player.isPlaying, !player.isBuffering, player.duration > 0, left <= fade { return await goQuiet(over: max(0, left - 0.15)) }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    func cancel() {
        work?.cancel()
        work = nil
        player.setVolume(1)
        state = .off
    }

    private func goQuiet(over seconds: Double) async {
        // Whatever cuts this short, the music is at its volume again: another timer, or none.
        defer { player.setVolume(1) }
        let steps = 20, begun = ContinuousClock.now
        for step in 1...steps where seconds > 0 {
            player.setVolume(Float(steps - step + 1) / Float(steps))
            // To a moment, not for a time: what each wait takes too long would add up.
            try? await Task.sleep(until: begun + .seconds(seconds * Double(step) / Double(steps)), clock: .continuous)
            if Task.isCancelled { return }
        }
        player.pause()
        state = .off
    }
}

/// The moon, with what is left under it while a timer runs. The words hang below it: it keeps its size and place (Android's SleepTimerButton).
struct SleepButton: View {
    var height: CGFloat = 44
    @Environment(Sleep.self) private var sleep
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    /// `-ask sleep`: for the screenshots.
    @State private var isOpen = UserDefaults.standard.string(forKey: "ask") == "sleep"

    var body: some View {
        Button { isOpen = true } label: {
            Image(systemName: "moon.fill")
                .font(.system(size: 18))
                .foregroundStyle(sleep.state == .off ? Color(palette.text).opacity(0.7) : album.ink)
                .overlay(alignment: .top) {
                    if sleep.state != .off {
                        Remaining(state: sleep.state) { Text(verbatim: $0.map(SleepWords.caption) ?? "End") }
                            .font(.custom("Inter-SemiBold", size: 10, relativeTo: .caption2))
                            .foregroundStyle(album.ink)
                            .fixedSize()
                            .offset(y: 21)
                    }
                }
                .frame(width: 40, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel(spoken)
        .sheet(isPresented: $isOpen) { SleepSheet().followsAlbum(of: player).stashTheme() }
    }

    private var spoken: String {
        switch sleep.state {
        case .off: "Set sleep timer"
        case .until(let end): "Sleep timer: \(SleepWords.spoken(end.timeIntervalSinceNow)) left"
        case .endOfSong: "Sleep timer: pauses at the end of this track"
        }
    }
}

/// Draws [words] again each time what they say of the time left changes. They get nil when the timer waits for the end of the song.
private struct Remaining<Words: View>: View {
    let state: SleepTimer
    var everySecond = false
    @ViewBuilder let words: (Double?) -> Words
    @State private var now = Date()

    private var end: Date? { if case .until(let end) = state { end } else { nil } }

    var body: some View {
        words(end.map { $0.timeIntervalSince(now) })
            .task(id: state) {
                now = Date()
                while let end, let wait = SleepWords.untilNext(end.timeIntervalSinceNow, everySecond: everySecond) {
                    try? await Task.sleep(for: .seconds(wait + 0.01))
                    if Task.isCancelled { return }
                    now = Date()
                }
            }
    }
}

/// Android's SleepTimerSheet.
struct SleepSheet: View {
    @Environment(Sleep.self) private var sleep
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.dismiss) private var dismiss
    @State private var isAsking = false
    @State private var minutes = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Text("Sleep Timer").stashFont(.titleSmall).accessibilityAddTraits(.isHeader).padding(.bottom, 12)
                if sleep.state != .off {
                    Remaining(state: sleep.state, everySecond: true) { left in
                        if let left {
                            Text(verbatim: "Music pauses in \(SleepWords.clock(left))").monospacedDigit().accessibilityLabel("Music pauses in \(SleepWords.spoken(left, toTheSecond: true))")
                        } else { Text("End of track: music pauses when this song ends") }
                    }
                    .stashFont(.body).foregroundStyle(album.ink).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 4)
                }
                ForEach([15, 30, 45, 60, 120, 180], id: \.self) { n in row("timer", "\(n) min") { sleep.start(minutes: n) } }
                Button { isAsking = true } label: { label("pencil", "Custom") }.buttonStyle(Pressed())
                row("moon.fill", "End of Track") { sleep.startAtEndOfSong() }
                if sleep.state != .off { row("xmark", "Cancel timer") { sleep.cancel() } }
            }
            .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(Color(palette.text))
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color(palette.elevated))
        .alert("Custom sleep timer", isPresented: $isAsking) {
            TextField("Minutes", text: Binding { minutes } set: { minutes = String($0.filter(\.isASCIIDigit).prefix(4)) }).keyboardType(.numberPad)
            Button("Cancel", role: .cancel) {}
            Button("Start") {
                guard let n = Int(minutes), n > 0 else { return }
                sleep.start(minutes: n)
                dismiss()
            }
        }
    }

    private func row(_ icon: String, _ title: LocalizedStringKey, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            dismiss()
        } label: { label(icon, title) }
        .buttonStyle(Pressed())
    }

    private func label(_ icon: String, _ title: LocalizedStringKey) -> some View {
        HStack(spacing: 16) {
            Image(systemName: icon).font(.system(size: 18)).frame(width: 26).accessibilityHidden(true)
            Text(title).stashFont(.body)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 48)
        .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}

private extension Character { var isASCIIDigit: Bool { ("0"..."9").contains(self) } }
