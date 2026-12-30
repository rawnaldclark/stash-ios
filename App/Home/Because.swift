import StashKit
import SwiftUI

/// Home's "Because you like" rows (Android's BecauseYouLikeRepository, as Home shows it). They stream, so there are none Offline.
@MainActor @Observable
final class Because {
    private(set) var rows: [BecauseRow] = []
    /// What makes them: the library's file.
    typealias Make = @MainActor (_ library: String) throws -> BecauseMaker
    @ObservationIgnored private let make: Make?
    @ObservationIgnored private var maker: BecauseMaker?
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let streams: Streams

    init(library: Library, streams: Streams, make: Make? = nil) {
        self.library = library
        self.streams = streams
        self.make = make
        open()
    }

    static func built(_ library: Library, _ streams: Streams) -> Because {
        let youtube = YouTubeSound(send: Downloads.youTube)
        return Because(library: library, streams: streams) { try BecauseMaker(path: $0, file: .cachesDirectory.appending(path: "because.json"), youTube: youtube) }
    }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`.
    func open() { if maker == nil { maker = try? make?(library.folder.appending(path: "library.db").path(percentEncoded: false)) } }

    /// Plays were taken out of the history.
    func forget() async {
        rows = []
        await maker?.forget()
    }

    /// Home is on the screen: the rows there were at once, and new ones when it is time for them.
    func look() async {
        guard streams.isOnline, let maker else { return }
        if rows.isEmpty { rows = await maker.saved() }
        guard streams.hasNetwork else { return }
        let now = await maker.rows()
        if now != rows { rows = now }
    }
}

/// Two or three rows, each under the song it began with (Android's BecauseYouLikeRows). What Daily Discover shows is left out of them.
struct BecauseSection: View {
    @Environment(Because.self) private var because
    @Environment(Library.self) private var library
    @Environment(Streams.self) private var streams
    @Environment(Mixes.self) private var mixes
    @Environment(\.scenePhase) private var scene

    var body: some View {
        let daily = mixes.onHome.first { $0.isDaily && $0.state == .ready }.map { mix in Set(mixes.tracks(of: mix).map { BecauseYouLike.key($0.title, $0.artist) }) } ?? []
        VStack(alignment: .leading, spacing: 0) {
            if streams.isOnline { ForEach(BecauseYouLike.without(because.rows, daily, blocked: library.blocked)) { BecauseRail(row: $0) } }
        }
        .task(id: streams.isOnline && scene == .active) { if scene == .active { await because.look() } }
    }
}

private struct BecauseRail: View {
    let row: BecauseRow
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                cover.overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(Color(palette.glassBorder)) }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Because you like").stashFont(.label).foregroundStyle(Color(palette.textSecondary))
                    Text(row.seed.title).stashFont(.titleSmall)
                }
                .lineLimit(1)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Because you like \(row.seed.title)")
            .accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(row.songs, id: \.id) { song in
                        let artist = song.artists.joined(separator: ", ")
                        Button { play(song) } label: { AlbumCard(album: FoundAlbum(id: song.id, title: song.title, artist: artist, cover: song.artURL), side: 120) }
                            .buttonStyle(Pressed())
                            .contextMenu { FoundSongMenu(song: song, plays: true) }
                            .accessibilityLabel("\(song.title) by \(artist)")
                    }
                }
                .padding(.horizontal, 20)
            }
        }
        .padding(.top, 16)
    }

    /// The song's own cover, from the library where it is there.
    @ViewBuilder private var cover: some View {
        if let track = library.songs.first(where: { $0.id == row.seed.track }) { SongCover(track: track, side: 44, corner: 6) } else {
            RemoteCover(url: row.seed.art, corner: 6, size: 44).frame(width: 44, height: 44)
        }
    }

    /// The row plays from that song.
    private func play(_ song: RemoteTrack) { player.play(library.file(row.songs), from: row.songs.firstIndex { $0.id == song.id } ?? 0) }
}
