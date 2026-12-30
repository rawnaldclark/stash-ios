import StashKit
import SwiftUI

/// Home's "New from your artists" (Android's NewFromArtistsRepository, as Home shows it). Its albums stream, so there is none Offline.
@MainActor @Observable
final class Releases {
    private(set) var albums: [FoundAlbum] = []
    /// What makes them: the library's file.
    typealias Make = @MainActor (_ library: String) throws -> ReleaseMaker
    @ObservationIgnored private let make: Make?
    @ObservationIgnored private var maker: ReleaseMaker?
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let streams: Streams

    init(library: Library, streams: Streams, make: Make? = nil) {
        self.library = library
        self.streams = streams
        self.make = make
        open()
    }

    static func built(_ library: Library, _ streams: Streams) -> Releases {
        let youtube = YouTubeSound(send: Downloads.youTube)
        return Releases(library: library, streams: streams) { try ReleaseMaker(path: $0, file: .cachesDirectory.appending(path: "new-from-artists.json"), youTube: youtube) }
    }

    /// Opens the library when that didn't work before: see `StashApp.openAgain`.
    func open() { if maker == nil { maker = try? make?(library.folder.appending(path: "library.db").path(percentEncoded: false)) } }

    /// The whole history was cleared.
    func forget() async {
        albums = []
        await maker?.forget()
    }

    /// Home is on the screen: the row there was at once, and today's when there is none yet.
    func look() async {
        guard streams.isOnline, let maker else { return }
        if albums.isEmpty { albums = await maker.saved() }
        guard streams.hasNetwork else { return }
        let now = await maker.releases()
        if now != albums { albums = now }
    }
}

struct ReleasesSection: View {
    let open: (SearchPage.Place) -> Void
    @Environment(Releases.self) private var releases
    @Environment(Streams.self) private var streams
    @Environment(\.scenePhase) private var scene

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if streams.isOnline, !releases.albums.isEmpty {
                HomeRail(title: "New from your artists") {
                    ForEach(releases.albums) { album in
                        Button { open(.album(album)) } label: { AlbumCard(album: album, side: 120) }
                            .contextMenu { FoundAlbumMenu(album: album, open: open) }
                    }
                }
            }
        }
        .task(id: streams.isOnline && scene == .active) { if scene == .active { await releases.look() } }
    }
}

/// What a long press on an album offers that isn't in the library (Android's ShelfAlbumSheet). Its songs are fetched when one is picked.
struct FoundAlbumMenu: View {
    let album: FoundAlbum
    let open: (SearchPage.Place) -> Void
    @Environment(Search.self) private var search
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player

    var body: some View {
        Button("Play", systemImage: "play") { fetch { player.play($0, as: $1) } }
        Button("Shuffle", systemImage: "shuffle") { fetch { player.shuffle($0, as: $1) } }
        Button("Play next", systemImage: "text.line.first.and.arrowtriangle.forward") { fetch { tracks, _ in player.playNext(tracks); library.message = "Playing next" } }
        Button("Add to queue", systemImage: "text.append") { fetch { tracks, _ in player.addToQueue(tracks); library.message = "Added album to queue" } }
        Button("View Album", systemImage: "square.stack") { open(.album(album)) }
        Button("View Artist", systemImage: "person") {
            load { page in
                guard let id = page.artistID else { return library.message = "Couldn't find this album's artist" }
                open(.artist(FoundArtist(id: id, name: page.album.artist.isEmpty ? album.artist : page.album.artist)))
            }
        }
    }

    private func fetch(_ then: @escaping @MainActor ([Track], PlayedFrom) -> Void) {
        load { page in then(library.file(page.songs), .album(page.album.title, page.album.artist, page: album.id)) }
    }
    private func load(_ then: @escaping @MainActor (AlbumPage) -> Void) {
        Task {
            guard let page = try? await search.catalog.album(album.id), !page.songs.isEmpty else { return library.message = "Couldn't load this album" }
            then(page)
        }
    }
}
