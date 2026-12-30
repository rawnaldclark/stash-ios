import StashKit
import XCTest
@testable import Stash

/// Search's moods and genres: when there are any, and when a tile's covers are read.
@MainActor
final class MoodsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var streams: Streams!
    private var folder: URL!
    private let chill = MoodTile(title: "Chill", params: "chill"), rock = MoodTile(title: "Rock", params: "rock")

    private actor Asked {
        private(set) var grids = 0, pages: [String] = []
        func grid() { grids += 1 }
        func page(_ title: String) { pages.append(title) }
    }
    private let asked = Asked()

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: "moods-tests")
        defaults.removePersistentDomain(forName: "moods-tests")
        streams = Streams(source: nil, defaults: defaults, watchesNetwork: false)
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func moods() -> Moods {
        let grids = MoodGrids(moods: [chill], genres: [rock]), asked = asked
        return Moods(book: MoodBook(folder: folder, grids: { await asked.grid(); return grids }, page: { tile in
            await asked.page(tile.title)
            return MoodPage(title: tile.title, shelves: [MoodShelf(title: "Playlists", cards: [FoundAlbum(id: "VLa", title: "A", artist: "", cover: "https://example.com/a")])])
        }), streams: streams, defaults: defaults)
    }

    func testThereAreTilesOnlyOnlineAndWithTheSwitchOn() async {
        let moods = moods()
        await moods.look()
        XCTAssertTrue(moods.grids.isEmpty, "Offline nothing is read")
        streams.isOnline = true
        await moods.look()
        XCTAssertTrue(moods.isShown)
        XCTAssertEqual(moods.grids.genres, [rock])
        moods.isOn = false
        XCTAssertFalse(moods.isShown)
        XCTAssertFalse(self.moods().isOn, "it is kept")
        let grids = await asked.grids
        XCTAssertEqual(grids, 1)
    }

    func testATileThatStaysGetsItsCoversOnceAndOneThatRushesPastGetsNone() async {
        streams.isOnline = true
        let moods = moods()
        await moods.look()
        let past = Task { await moods.show(rock) }
        past.cancel()
        await past.value
        await moods.show(chill)
        await moods.show(chill)
        XCTAssertEqual(moods.covers, ["chill": ["https://example.com/a"]])
        let pages = await asked.pages
        XCTAssertEqual(pages, ["Chill"])
    }

    func testWithDataSaverMobileDataReadsNoCoversButOpensATile() async throws {
        streams.isOnline = true
        streams.savesData = true
        streams.changed(to: .metered)
        let moods = moods()
        await moods.look()
        await moods.show(chill)
        XCTAssertTrue(moods.covers.isEmpty)
        let page = try await moods.page(of: chill)
        XCTAssertEqual(page.title, "Chill")
        XCTAssertEqual(moods.covers["chill"], ["https://example.com/a"], "they came with the page")
        // Without any network nothing is asked at all.
        streams.savesData = false
        streams.changed(to: .none)
        await moods.show(rock)
        let pages = await asked.pages
        XCTAssertEqual(pages, ["Chill"])
    }

    func testATitleIsNeverCutInsideAWord() {
        XCTAssertEqual(MoodCard.lines(of: "Chill", in: 87), 1)
        XCTAssertEqual(MoodCard.lines(of: "Feel good now", in: 90), 2)
        XCTAssertNil(MoodCard.lines(of: "Songwriters", in: 40), "it runs on over the covers")
        XCTAssertNil(MoodCard.lines(of: "Soundtracks and many more musicals", in: 90), "three lines are too many")
    }

    func testAPlaylistThatWasLookedUpIsOneCardAmongWhatWasHeardLast() {
        let list = PlayedFrom.playlist("Rock classics", by: "YouTube Music", page: "VLabc")
        XCTAssertEqual(list.page, "VLabc")
        XCTAssertNotNil(list.key)
        XCTAssertNotEqual(list.key, PlayedFrom.playlist("Rock classics", by: "YouTube Music", page: "VLxyz").key)
    }
}
