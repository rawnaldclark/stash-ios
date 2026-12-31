import StashKit
import SwiftUI
import XCTest
@testable import Stash

/// View Artist and View Album: what is looked up, what opens, and where.
@MainActor
final class SongPagesTests: XCTestCase {
    private var library: Library!
    private var folder: URL!
    private let here = UUID(), there = UUID()

    /// What was asked for; an artist called "Slow" is never found in time.
    private actor Asked {
        private(set) var songs: [PageSong] = []
        func artist(of song: PageSong) async -> FoundArtist? {
            songs.append(song)
            if song.act == "Slow" { try? await Task.sleep(for: .seconds(20)) }
            return song.act == "Ann" || song.act == "Slow" ? FoundArtist(id: "UC" + song.act, name: song.act) : nil
        }
        func album(of song: PageSong) -> FoundAlbum? {
            songs.append(song)
            return song.album == "Record" ? FoundAlbum(id: "MPREb_1", title: "Record", artist: "Ann") : nil
        }
    }
    private let asked = Asked()

    override func setUp() async throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        library = Library(folder: folder)
        await library.add(try ["tagged.flac"].map { try XCTUnwrap(Bundle(for: Self.self).url(forResource: $0, withExtension: nil), $0) })
        library.message = nil
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func pages(isOnline: Bool = true, patience: Double = 5, quiet: Double = 5) -> Pages {
        let asked = asked
        let catalog = Catalog(search: { _ in Found() }, album: { _ in throw ServiceProblem.unreadable }, artist: { _ in throw ServiceProblem.unreadable },
                              artistOf: { await asked.artist(of: $0) }, albumOf: { await asked.album(of: $0) })
        let pages = Pages(library: library, catalog: catalog, links: StashLinks(send: { _ in throw URLError(.notConnectedToInternet) }), patience: patience, quiet: quiet) { isOnline }
        pages.appeared(here, in: .home)
        return pages
    }

    func testTheOnlinePageOpensOnThePageOnTop() async throws {
        let pages = pages()
        pages.appeared(there, in: .home)
        pages.view(.artist, of: PageSong("One", by: "Ann, Bo", video: "aaaaaaaaaa1"))
        await pages.looking?.value
        XCTAssertEqual(pages.opening?.page, .online(.artist(FoundArtist(id: "UCAnn", name: "Ann"))))
        XCTAssertEqual(pages.opening?.on, there)
        let first = pages.opening
        // Back on the page before, the same tap opens it there, and is a new opening.
        pages.left(there, in: .home)
        pages.view(.album, of: PageSong("One", by: "Ann", album: "Record"))
        await pages.looking?.value
        XCTAssertEqual(pages.opening?.page, .online(.album(FoundAlbum(id: "MPREb_1", title: "Record", artist: "Ann"))))
        XCTAssertEqual(pages.opening?.on, here)
        XCTAssertNotEqual(pages.opening, first)
        XCTAssertNil(library.message)
    }

    func testTheLibrarysOwnPageWhenNothingIsFoundAndWhileOffline() async throws {
        let track = try XCTUnwrap(library.tracks.first)
        for isOnline in [true, false] {
            let pages = pages(isOnline: isOnline)
            pages.view(.artist, of: track)
            await pages.looking?.value
            guard case .library(let group) = pages.opening?.page else { return XCTFail("\(String(describing: pages.opening)), \(library.message ?? "")") }
            XCTAssertEqual(group.name, track.artist)
            XCTAssertEqual(group.tracks.map(\.id), [track.id])
            pages.view(.album, of: track)
            await pages.looking?.value
            guard case .library(let album) = pages.opening?.page else { return XCTFail("\(library.message ?? "")") }
            XCTAssertEqual(album.name, track.album)
        }
        let songs = await asked.songs
        XCTAssertEqual(songs.count, 2, "Offline nobody is asked")
    }

    func testNothingAnywhereSaysSo() async throws {
        let pages = pages()
        pages.view(.artist, of: PageSong("One", by: "Nobody"))
        await pages.looking?.value
        XCTAssertEqual(library.message, "Couldn't find this artist")
        pages.view(.album, of: PageSong("One", by: "Nobody", album: "Nothing"))
        await pages.looking?.value
        XCTAssertEqual(library.message, "Couldn't find this album")
        XCTAssertNil(pages.opening)
    }

    /// Nobody who went on wants a page to open by itself.
    func testNothingOpensOnceTheListenerWentOn() async throws {
        let pages = pages(), song = PageSong("One", by: "Ann")
        pages.view(.artist, of: song)
        pages.appeared(there, in: .home)
        await pages.looking?.value
        XCTAssertNil(pages.opening)
        pages.view(.artist, of: song)
        pages.tab = .library
        await pages.looking?.value
        XCTAssertNil(pages.opening)
        pages.tab = .home
        pages.isPlayerOpen = true
        pages.view(.artist, of: song)
        pages.isPlayerOpen = false
        await pages.looking?.value
        XCTAssertNil(pages.opening)
        pages.view(.artist, of: song)
        await pages.looking?.value
        XCTAssertNotNil(pages.opening)
    }

    func testASlowLookupSaysSoAndIsLeftAfterAWhile() async throws {
        let pages = pages(patience: 1, quiet: 0.05), slow = PageSong("One", by: "Slow")
        pages.view(.artist, of: slow)
        let end = Date().addingTimeInterval(5)
        while library.message == nil, Date() < end { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(library.message, "Looking up the artist…")
        // The same tap again is the same lookup.
        let looking = pages.looking
        pages.view(.artist, of: slow)
        XCTAssertEqual(pages.looking, looking)
        await pages.looking?.value
        XCTAssertEqual(library.message, "Couldn't find this artist")
        let songs = await asked.songs
        XCTAssertEqual(songs.count, 1)
    }

    func testAnotherTapTakesTheSlowOnesPlace() async throws {
        let pages = pages(quiet: 0.05)
        pages.view(.artist, of: PageSong("One", by: "Slow"))
        try await Task.sleep(for: .milliseconds(200))
        pages.view(.artist, of: PageSong("Two", by: "Ann"))
        await pages.looking?.value
        XCTAssertEqual(pages.opening?.page, .online(.artist(FoundArtist(id: "UCAnn", name: "Ann"))))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(library.message, "what the first one said is gone")
        XCTAssertEqual(pages.opening?.page, .online(.artist(FoundArtist(id: "UCAnn", name: "Ann"))))
    }

    /// The real pages in a real window: the artist opens on the page that shows, the page after it opens on that one, and Back leads back.
    func testItOpensInTheApp() async throws {
        let pages = pages(isOnline: false), track = try XCTUnwrap(library.tracks.first)
        pages.left(here, in: .home)
        // Without the app's own scene a window shows nothing, and no page appears.
        let window = UIWindow(windowScene: try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = UIHostingController(rootView: NavigationStack { Text("Home").stashPage() }.environment(pages).environment(\.tab, .home)
            .environment(library).modifier(Around(library: library, folder: folder)))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func depth() -> Int { stack(in: window.rootViewController)?.viewControllers.count ?? 0 }
        func reach(_ n: Int, _ what: String) async throws {
            let end = Date().addingTimeInterval(8)
            while depth() != n, Date() < end { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertEqual(depth(), n, what)
            try await Task.sleep(for: .milliseconds(700))
        }
        try await reach(1, "the first page")
        pages.view(.artist, of: track)
        try await reach(2, "the artist")
        pages.view(.album, of: track)
        try await reach(3, "the album, on top of the artist")
        stack(in: window.rootViewController)?.popViewController(animated: false)
        try await reach(2, "back on the artist")
        pages.view(.album, of: track)
        try await reach(3, "the album again")
    }

    private func stack(in controller: UIViewController?) -> UINavigationController? {
        guard let controller else { return nil }
        return controller as? UINavigationController ?? controller.children.lazy.compactMap { self.stack(in: $0) }.first
    }
}

/// What the library's own pages need around them.
private struct Around: ViewModifier {
    let streams: Streams, player: Player, sync: SyncModel, stations: Stations, downloads: Downloads

    @MainActor init(library: Library, folder: URL) {
        let defaults = UserDefaults(suiteName: "song-pages-tests")!
        streams = Streams(source: nil, defaults: defaults, watchesNetwork: false)
        player = Player(library: library, streams: streams)
        sync = SyncModel(folder: folder, accounts: Accounts(store: NoSignIns(), isFresh: false) { _, _ in fatalError("nobody signs in here") }, defaults: defaults, client: { _ in nil })
        stations = Stations(player: player, library: library, streams: streams, defaults: defaults, make: nil)
        downloads = Downloads(library: library, defaults: defaults, sound: { _, _ in throw SoundProblem.noMatch }, fetch: { _, _ in throw SoundProblem.noMatch }, watchesNetwork: false)
    }
    private struct NoSignIns: SignInStore {
        func read(_ name: String) -> Data? { nil }
        func save(_ data: Data, as name: String) {}
        func remove(_ name: String) {}
    }

    func body(content: Content) -> some View {
        content.environment(streams).environment(player).environment(sync).environment(stations).environment(downloads)
    }
}
