import StashKit
import SwiftUI

/// "View Artist" and "View Album" in every song's menu, and its Share (Android's MusicPagesHost and MusicPageLookups).
///
/// A page is looked up online first, and is the library's own when nothing answers or Stash is Offline. One lookup runs at a time: the
/// same tap again is ignored, and another one takes its place. The page opens where the listener was when they asked, and only while
/// they still are there: it never opens by itself later.
@MainActor @Observable
final class Pages {
    enum Kind { case artist, album }
    enum Page: Hashable { case online(SearchPage.Place), library(SongGroup) }
    struct Opening: Equatable {
        let page: Page
        /// The page of the app it opens on.
        let on: UUID
        private let id = UUID()
    }

    /// Songs are being picked on the page that shows.
    var isPicking = false
    /// The song whose Share is open.
    var sharing: Track?
    /// What has been found, for the page that asked. The player steps aside for it.
    private(set) var opening: Opening?

    /// The tab that shows, and whether the player is over it.
    @ObservationIgnored var tab = StashTab.home
    @ObservationIgnored var isPlayerOpen = false
    /// The pages that show or are about to, by tab, the one on top last.
    @ObservationIgnored private var shown: [StashTab: [UUID]] = [:]
    @ObservationIgnored private var asked: (kind: Kind, song: PageSong)?
    @ObservationIgnored private(set) var looking: Task<Void, Never>?

    /// What makes Stash's short links.
    @ObservationIgnored let links: StashLinks
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let isOnline: @MainActor () -> Bool
    @ObservationIgnored private let catalog: Catalog
    /// The most a lookup may take, and how long one runs before it says so.
    @ObservationIgnored private let patience: Double
    @ObservationIgnored private let quiet: Double

    init(library: Library, catalog: Catalog, links: StashLinks, patience: Double = 6, quiet: Double = 0.5, isOnline: @escaping @MainActor () -> Bool) {
        self.links = links
        self.library = library
        self.catalog = catalog
        self.patience = patience
        self.quiet = quiet
        self.isOnline = isOnline
    }

    func appeared(_ page: UUID, in tab: StashTab) { shown[tab] = (shown[tab] ?? []).filter { $0 != page } + [page] }
    func left(_ page: UUID, in tab: StashTab) { shown[tab]?.removeAll { $0 == page } }

    private struct Ticket: Equatable { let tab: StashTab, page: UUID?, isPlayerOpen: Bool }
    private var ticket: Ticket { Ticket(tab: tab, page: shown[tab]?.last, isPlayerOpen: isPlayerOpen) }

    func view(_ kind: Kind, of track: Track) {
        let asked = track.lookedUp
        var song = PageSong(asked.title, by: asked.artist, album: asked.album)
        song.video = library.ids(of: track).ids["youtubeMusic"]
        view(kind, of: song)
    }

    func view(_ kind: Kind, of song: PageSong) {
        if let asked, asked == (kind, song) { return }
        looking?.cancel()
        asked = (kind, song)
        let ticket = ticket, isOnline = isOnline(), words = kind == .artist ? "Looking up the artist…" : "Looking up the album…"
        let saying = Task { [library, quiet] in
            try? await Task.sleep(for: .seconds(quiet))
            if !Task.isCancelled { library.message = words }
        }
        looking = Task { [weak self, patience, catalog] in
            var online: SearchPage.Place?
            if isOnline {
                online = await soon(patience) {
                    switch kind {
                    case .artist: await catalog.artistOf(song).map { SearchPage.Place.artist($0) }
                    case .album: await catalog.albumOf(song).map { SearchPage.Place.album($0) }
                    }
                }
            }
            saying.cancel()
            guard let self else { return }
            // What it said is no longer so, whether the page is there or another one is looked for.
            if library.message == words { library.message = nil }
            guard !Task.isCancelled else { return }
            asked = nil
            let page = online.map(Page.online) ?? (kind == .artist ? library.songs.page(ofArtist: song) : library.songs.page(ofAlbum: song)).map(Page.library)
            guard let page else { return library.message = kind == .artist ? "Couldn't find this artist" : "Couldn't find this album" }
            guard ticket == self.ticket, let on = ticket.page else { return }
            opening = Opening(page: page, on: on)
        }
    }
}

private struct TabKey: EnvironmentKey { static let defaultValue = StashTab.home }
/// What the page is about, where a song's menu needs no way to it.
enum PageAbout: Equatable { case album, artist(String) }
private struct PageAboutKey: EnvironmentKey { static let defaultValue: PageAbout? = nil }

extension EnvironmentValues {
    /// The tab a page is in.
    var tab: StashTab {
        get { self[TabKey.self] }
        set { self[TabKey.self] = newValue }
    }
    var pageAbout: PageAbout? {
        get { self[PageAboutKey.self] }
        set { self[PageAboutKey.self] = newValue }
    }
}

private struct StashPage: ViewModifier {
    @Environment(Pages.self) private var pages
    @Environment(\.tab) private var tab
    @State private var id = UUID()
    @State private var next: Pages.Page?

    func body(content: Content) -> some View {
        content
            .toolbar(.hidden, for: .navigationBar)
            .onAppear { pages.appeared(id, in: tab) }
            .onDisappear { pages.left(id, in: tab) }
            .onChange(of: pages.opening) { _, now in if let now, now.on == id { next = now.page } }
            .navigationDestination(item: $next) { page in
                switch page {
                case .online(let place): place.page
                case .library(let group): GroupPage(group: group)
                }
            }
    }
}

extension View {
    /// What every page of a tab is: it has no bar of its own from iOS, and an artist's or an album's page can open on it.
    func stashPage() -> some View { modifier(StashPage()) }
}

/// Rows of a song's menu: Share, Post to Community while that is on, View Album and View Artist, each only where there is something to open.
struct PageButtons: View {
    let song: PageSong
    /// Now Playing says "Share song", the lists "Share", as on Android.
    var share: LocalizedStringKey = "Share"
    /// The song as the library has it, or as it is filed there when one of these is tapped.
    let track: () -> Track?
    @Environment(Pages.self) private var pages
    @Environment(Streams.self) private var streams
    @Environment(\.pageAbout) private var about

    var body: some View {
        Button(share, systemImage: "square.and.arrow.up") { pages.sharing = track() }
        PostButton(track: track)
        if about != .album, song.hasAlbum(looksUp: streams.isOnline) {
            Button("View Album", systemImage: "square.stack") { view(.album) }
        }
        if !song.act.isEmpty, !isTheirPage {
            Button("View Artist", systemImage: "person") { view(.artist) }
        }
    }

    /// On an artist's page only somebody else's song leads on.
    private var isTheirPage: Bool { if case .artist(let name) = about { name.caseInsensitiveCompare(song.act) == .orderedSame } else { false } }

    /// A song that has its video is looked up as it is; another one by what the library knows of it.
    private func view(_ kind: Pages.Kind) { if song.video == nil, let track = track() { pages.view(kind, of: track) } else { pages.view(kind, of: song) } }
}
