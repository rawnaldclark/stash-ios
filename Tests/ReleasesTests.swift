import StashKit
import XCTest
@testable import Stash

/// Home's "New from your artists": only Online, kept from one look to the next, and gone with the history it was made from.
@MainActor
final class ReleasesTests: XCTestCase {
    private var folder: URL!
    private var defaults: UserDefaults!
    private var library: Library!
    private var streams: Streams!

    private actor Asked { private(set) var pages = 0; func add() { pages += 1 } }
    private let asked = Asked()

    override func setUp() async throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        defaults = UserDefaults(suiteName: "releases-tests")
        defaults.removePersistentDomain(forName: "releases-tests")
        library = Library(folder: folder)
        streams = Streams(source: nil, defaults: defaults, watchesNetwork: false)
        let store = try LibraryStore(path: folder.appending(path: "library.db").path(percentEncoded: false))
        let track = try store.add(Track(title: "Glass Hours", artist: "Marlow Vane, Ines Okoro", durationMs: 200_000, fileName: "a.m4a"))
        var listen = Listen(track, length: 200, at: Date(), rule: Listen.Rule())
        _ = listen.sounded(150)
        _ = try store.add(listen)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func releases() -> Releases {
        let asked = asked, file = folder.appending(path: "new.json"), year = String(Calendar.current.component(.year, from: Date()))
        return Releases(library: library, streams: streams) { path in
            try ReleaseMaker(path: path, file: file, find: { (FoundArtist(id: "UC" + $0, name: $0), true) }, page: { id in
                await asked.add()
                return ArtistPage(artist: FoundArtist(id: id, name: String(id.dropFirst(2))), singles: (0..<4).map { FoundAlbum(id: "MPREb_\($0)", title: "Single \($0)", artist: "", year: year) })
            })
        }
    }

    func testThereIsARowOnlyOnline() async {
        let releases = releases()
        await releases.look()
        XCTAssertTrue(releases.albums.isEmpty)
        streams.isOnline = true
        await releases.look()
        XCTAssertEqual(releases.albums.map(\.artist), Array(repeating: "Marlow Vane", count: 4))
        streams.changed(to: .none)
        let again = self.releases()
        await again.look()
        XCTAssertEqual(again.albums.count, 4, "the row there was shows at once")
        let pages = await asked.pages
        XCTAssertEqual(pages, 1)
    }

    func testClearingTheWholeHistoryTakesItAway() async {
        streams.isOnline = true
        let releases = releases(), listening = Listening(library: library, defaults: defaults)
        await releases.look()
        XCTAssertEqual(releases.albums.count, 4)
        var told: [Bool] = []
        listening.onTaken = { told.append($0) }
        await listening.clear(0...1)
        XCTAssertTrue(told.isEmpty, "nothing was played then")
        await listening.clear(nil)
        XCTAssertEqual(told, [true])
        await releases.forget()
        XCTAssertTrue(releases.albums.isEmpty)
        await releases.look()
        XCTAssertTrue(releases.albums.isEmpty)
    }
}
