import StashKit
import SwiftUI

/// Which rows of a list are on the screen, and on which side of them the playing song is (Android's NowPlayingJumpChip).
@MainActor @Observable
final class RowsInSight {
    enum Way { case up, down }
    /// Nil while its row is on the screen, or it isn't in the list.
    private(set) var way: Way?
    @ObservationIgnored private var seen: Set<Int64> = []
    @ObservationIgnored private var places: [Int64: Int] = [:]
    @ObservationIgnored private var playing: Int64?

    func came(_ song: Int64) { if seen.insert(song).inserted { look() } }
    func went(_ song: Int64) { if seen.remove(song) != nil { look() } }
    func lists(_ songs: [Int64]) {
        places = Dictionary(songs.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        look()
    }
    func plays(_ song: Int64?) {
        playing = song
        look()
    }

    private func look() {
        var now: Way?
        if let playing, let place = places[playing], !seen.contains(playing), let top = seen.lazy.compactMap({ self.places[$0] }).min() { now = place < top ? .up : .down }
        if way != now { way = now }
    }
}

private struct RowsInSightKey: EnvironmentKey { static let defaultValue: RowsInSight? = nil }

extension EnvironmentValues {
    /// Song rows tell it when they come and go.
    var rowsInSight: RowsInSight? {
        get { self[RowsInSightKey.self] }
        set { self[RowsInSightKey.self] = newValue }
    }
}

private struct JumpsToPlaying<ID: Hashable>: ViewModifier {
    let songs: [Int64]
    /// Off while songs are picked, or put in order: the top belongs to that.
    let isOn: Bool
    /// What a song's row is called in its list.
    let row: (Int64) -> ID?
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette
    @Environment(\.album) private var album
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rows = RowsInSight()

    func body(content: Content) -> some View {
        ScrollViewReader { list in
            content
                .environment(\.rowsInSight, rows)
                .overlay(alignment: .top) {
                    ZStack { if isOn, let way = rows.way { chip(way) { jump(list) }.transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top))) } }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: rows.way)
                }
        }
        .onChange(of: songs, initial: true) { _, now in rows.lists(now) }
        .onChange(of: player.current?.id, initial: true) { _, now in rows.plays(now) }
    }

    private func jump(_ list: ScrollViewProxy) {
        guard let song = player.current?.id, let row = row(song) else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { list.scrollTo(row, anchor: .center) }
    }

    private func chip(_ way: RowsInSight.Way, _ jump: @escaping () -> Void) -> some View {
        Button(action: jump) {
            HStack(spacing: 4) {
                Image(systemName: "waveform").font(.system(size: 14, weight: .semibold))
                Image(systemName: way == .up ? "arrow.up" : "arrow.down").font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(album.ink)
            .padding(.horizontal, 12).frame(minHeight: 30)
            .background(album.accent.opacity(0.16), in: Capsule()).background(Color(palette.elevated).opacity(0.9), in: Capsule())
            .overlay { Capsule().strokeBorder(album.accent.opacity(0.45)) }
            .padding(8).contentShape(Rectangle())
        }
        .buttonStyle(Pressed())
        .accessibilityLabel(way == .up ? "Now playing, above" : "Now playing, below")
        .accessibilityHint("Scrolls to it")
    }
}

extension View {
    /// "Now playing ↑": shows over a list of songs while the one that plays is out of sight.
    func jumpsToPlaying(_ songs: [Track], isOn: Bool = true) -> some View { modifier(JumpsToPlaying(songs: songs.map(\.id), isOn: isOn, row: { $0 as Int64? })) }
    func jumpsToPlaying<ID: Hashable>(_ songs: [Int64], isOn: Bool = true, row: @escaping (Int64) -> ID?) -> some View { modifier(JumpsToPlaying(songs: songs, isOn: isOn, row: row)) }
}

/// A search inside one list.
struct FilterField: View {
    @Binding var query: String
    let isTyping: FocusState<Bool>.Binding
    var words = "Filter tracks"
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color(palette.textTertiary)).accessibilityHidden(true)
            TextField("", text: $query, prompt: Text(verbatim: words).foregroundStyle(Color(palette.textTertiary)))
                .stashFont(.body).focused(isTyping).autocorrectionDisabled().submitLabel(.done).accessibilityLabel(Text(verbatim: words))
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark").frame(width: 32, height: 32) }.buttonStyle(.plain).foregroundStyle(Color(palette.textTertiary)).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .background(Color(palette.glass), in: RoundedRectangle(cornerRadius: 16))
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(Color(palette.glassBorder)) }
    }
}
