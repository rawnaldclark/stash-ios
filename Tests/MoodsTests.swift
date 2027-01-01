import StashKit
import SwiftUI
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

    /// What left the cards blank on a phone: the genres further down were asked for before the moods on the screen.
    func testTheTilesOnTheScreenGetTheirCoversAndThoseFarBelowAreNotAskedFor() async throws {
        streams.isOnline = true
        func tiles(_ name: String, _ count: Int) -> [MoodTile] { (1...count).map { MoodTile(title: "\(name) \($0)", params: "\(name)\($0)") } }
        let grids = MoodGrids(moods: tiles("Mood", 12), genres: tiles("Genre", 27)), asked = asked
        let moods = Moods(book: MoodBook(folder: folder, grids: { grids }, page: { tile in
            await asked.page(tile.title)
            try await Task.sleep(for: .milliseconds(60))
            return MoodPage(title: tile.title, shelves: [MoodShelf(title: "Playlists", cards: [FoundAlbum(id: "VLa", title: "A", artist: "", cover: "https://example.invalid/\(tile.params)")])])
        }), streams: streams, defaults: defaults)
        await moods.look()
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first), window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: MoodGrid { _ in }.environment(moods))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for _ in 0..<200 where !grids.moods.allSatisfy({ moods.covers[$0.params] != nil }) { try await Task.sleep(for: .milliseconds(50)) }
        // As long again, for those that have no business to come.
        try await Task.sleep(for: .seconds(2))
        let pages = await asked.pages
        XCTAssertTrue(Set(grids.moods.map(\.title)).isSubset(of: pages.prefix(14)), "the moods come first: \(pages)")
        XCTAssertFalse(pages.contains("Genre 27"), "nobody has scrolled there: \(pages)")
        XCTAssertEqual(Set(pages).count, pages.count, "each once")
    }

    private actor Gate {
        private(set) var isOpen = false
        func open() { isOpen = true }
    }

    /// Away and back while it waits behind two others: the tile isn't forgotten.
    func testATileThatComesBackBeforeItsTurnStillGetsItsCovers() async throws {
        streams.isOnline = true
        let gate = Gate(), asked = asked, sad = MoodTile(title: "Sad", params: "sad"), grids = MoodGrids(moods: [sad], genres: [rock, chill])
        let moods = Moods(book: MoodBook(folder: folder, grids: { grids }, page: { tile in
            await asked.page(tile.title)
            while await !gate.isOpen { try await Task.sleep(for: .milliseconds(5)) }
            return MoodPage(title: tile.title, shelves: [MoodShelf(title: "Playlists", cards: [FoundAlbum(id: "VLa", title: "A", artist: "", cover: "https://example.com/a")])])
        }), streams: streams, defaults: defaults)
        await moods.look()
        let others = [Task { await moods.show(rock) }, Task { await moods.show(chill) }]
        for _ in 0..<200 { if await asked.pages.count == 2 { break }; try await Task.sleep(for: .milliseconds(20)) }
        let gone = Task { await moods.show(sad) }
        try await Task.sleep(for: .milliseconds(600))
        gone.cancel()
        let back = Task { await moods.show(sad) }
        try await Task.sleep(for: .milliseconds(600))
        await gate.open()
        for task in others + [gone, back] { await task.value }
        XCTAssertEqual(moods.covers["sad"], ["https://example.com/a"])
        let pages = await asked.pages
        XCTAssertEqual(pages.filter { $0 == "Sad" }.count, 1)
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
