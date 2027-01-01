import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// Moods and genres, against answers YouTube Music gave a visitor in November 2026: the ones Android's tests read.
final class MoodsTests: XCTestCase {
    private func recorded(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")))
    }
    private func answer(_ name: String) throws -> JSON { try XCTUnwrap(JSON(try recorded(name))) }
    private let tile = MoodTile(title: "Tile", params: "p")

    /// The page with its grids changed: each by its heading.
    private func reworked(_ change: ([[String: Any]]) -> [[String: Any]]) throws -> JSON {
        var all = try XCTUnwrap(try JSONSerialization.jsonObject(with: recorded("moods")) as? [String: Any])
        func at(_ value: Any?, _ path: [String]) -> Any? { path.reduce(value) { ($0 as? [String: Any])?[$1] ?? ($0 as? [[String: Any]])?.first?[$1] } }
        let list = try XCTUnwrap(at(all, ["contents", "singleColumnBrowseResultsRenderer", "tabs", "tabRenderer", "content", "sectionListRenderer", "contents"]) as? [[String: Any]])
        all["contents"] = ["singleColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": ["content": ["sectionListRenderer": ["contents": change(list)]]]]]]]
        return try XCTUnwrap(JSON(try JSONSerialization.data(withJSONObject: all)))
    }
    private func heading(_ section: [String: Any]) -> String {
        let header = ((section["gridRenderer"] as? [String: Any])?["header"] as? [String: Any])?["gridHeaderRenderer"] as? [String: Any]
        return (((header?["title"] as? [String: Any])?["runs"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    }
    private func retitled(_ section: [String: Any], _ title: String) -> [String: Any] {
        var grid = section["gridRenderer"] as? [String: Any] ?? [:]
        grid["header"] = ["gridHeaderRenderer": ["title": ["runs": [["text": title]]]]]
        return ["gridRenderer": grid]
    }

    func testBothGridsAreReadInYouTubesOrderWithTheirColours() throws {
        let grids = YouTubeSound.moodGrids(try answer("moods"))
        XCTAssertEqual(grids.moods.count, 13)
        XCTAssertEqual(grids.moods.prefix(5).map(\.title), ["Chill", "Commute", "Diwali", "Energize", "Feel good"])
        XCTAssertEqual(grids.moods.first, MoodTile(title: "Chill", params: "ggMPOg1uX1JOQWZFeDByc2Jm", color: 4_288_988_671))
        XCTAssertEqual(grids.genres.count, 27)
        XCTAssertEqual(grids.genres.prefix(3).map(\.title), ["African", "Arabic", "Blues"])
        XCTAssertEqual(grids.genres.first { $0.title == "Rock" }, MoodTile(title: "Rock", params: "ggMPOg1uXzJKTm5jUEZ5Uzlu", color: 4_291_559_424))
    }

    func testTheGridsAreToldApartByTheirHeadingsNeverByTheirOrder() throws {
        let grids = YouTubeSound.moodGrids(try answer("moods"))
        XCTAssertEqual(YouTubeSound.moodGrids(try reworked { $0.reversed() }), grids)
        // Signed in, one more grid stands above them.
        XCTAssertEqual(YouTubeSound.moodGrids(try reworked { [self.retitled($0[0], "For you")] + $0 }), grids)
        // Another word for moods: still the one that is neither of the others.
        XCTAssertEqual(YouTubeSound.moodGrids(try reworked { $0.map { self.heading($0) == "Genres" ? $0 : self.retitled($0, "Moments") } }), grids)
        // Another word for genres: none, rather than a guess.
        XCTAssertEqual(YouTubeSound.moodGrids(try reworked { $0.map { self.heading($0) == "Genres" ? self.retitled($0, "Styles") : $0 } }), MoodGrids(moods: grids.moods))
        XCTAssertEqual(YouTubeSound.moodGrids(try reworked { $0.filter { self.heading($0) == "Genres" } }), MoodGrids(genres: grids.genres))
        XCTAssertTrue(YouTubeSound.moodGrids(.object([:])).isEmpty)
    }

    func testAMoodsPageIsItsRowsOfPlaylists() throws {
        let page = YouTubeSound.moodPage(try answer("mood_chill"), of: tile)
        XCTAssertEqual(page.title, "Chill")
        XCTAssertEqual(page.shelves.map(\.title), ["Coffee shop blends", "Unwind + explore", "Mindfulness & meditation", "Chilled"])
        let first = try XCTUnwrap(page.shelves.first?.cards.first)
        XCTAssertEqual([first.id, first.title, first.artist], ["VLRDCLAK5uy_nBE4bLuBHUXWZrF59ZrkPEToKt8M_I3Vc", "Coffee Shop Blend", "YouTube Music"])
        XCTAssertTrue(page.shelves.allSatisfy { $0.cards.count == 3 && $0.songs.isEmpty && $0.cards.allSatisfy { $0.isPlaylist && $0.cover?.hasPrefix("https://") == true } })
        XCTAssertEqual(page.covers(2), page.shelves[0].cards.prefix(2).compactMap(\.cover))
        XCTAssertEqual(YouTubeSound.moodPage(.object([:]), of: tile), MoodPage(title: "Tile"))
    }

    func testAGenresPageHasSongsPlaylistsAndAlbumsAndNoMusicVideos() throws {
        let page = YouTubeSound.moodPage(try answer("genre_rock"), of: tile)
        XCTAssertEqual(page.title, "Rock")
        XCTAssertEqual(page.shelves.map(\.title), ["Songs", "Featured playlists", "Community playlists", "Albums"])
        let songs = page.shelves[0].songs
        XCTAssertEqual(songs.map(\.id), ["mM3Vmn4pdog", "-eGM0IJc70Y", "BLZWkjBXfN8", "Xwy-3aI435o", "lhg9bYNLvOg"])
        XCTAssertEqual([songs[0].title, songs[0].artists.joined(), songs[0].album], ["Don't Stop Believin' (2022 Remaster)", "Journey", "Escape (2022 Remaster)"])
        // A playlist names its artists with a comma each, or its maker and how often it was seen.
        XCTAssertEqual(page.shelves[1].cards[0].artist, "Ladrones, Enjambre, Segundos auxilios, Nelly Burguette")
        XCTAssertEqual(page.shelves[2].cards[0].artist, "Jessica Fisher • 53K views")
        let albums = page.shelves[3].cards
        XCTAssertEqual(albums.map(\.id), ["MPREb_qMlbe7gLeuH", "MPREb_1SbgcDGdrT4", "MPREb_7o4jrr5Ossj", "MPREb_zU3TA0orkvV"])
        XCTAssertEqual([albums[0].title, albums[0].artist, albums[0].kind], ["Meteora", "Linkin Park", "Album"])
        XCTAssertEqual(page.covers(2), songs.prefix(2).compactMap(\.artURL))
    }

    /// Counts what is asked, and answers from the recordings.
    private final class YouTube: @unchecked Sendable {
        var asked: [String] = [], answers: [String: Data] = [:]
        private let lock = NSLock()
        func send(_ r: URLRequest) throws -> (Data, HTTPURLResponse) {
            let body = r.httpBody.flatMap { JSON($0) }, key = body?["continuation"]?.text ?? body?["browseId"]?.text ?? ""
            guard let data = lock.withLock({ asked.append(key); return answers[key] }) else { throw URLError(.badServerResponse) }
            return (data, HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    func testAMoodsPlaylistOpensLikeAnAlbumWithEachSongsOwnArtist() async throws {
        let youtube = YouTube(), id = "VLRDCLAK5uy_nBE4bLuBHUXWZrF59ZrkPEToKt8M_I3Vc"
        youtube.answers[id] = try recorded("playlist_mood")
        let page = try await YouTubeSound(send: { try youtube.send($0) }).playlist(id)
        XCTAssertEqual([page.album.id, page.album.title, page.album.artist, page.album.kind, page.length], [id, "Coffee Shop Blend", "YouTube Music", "Playlist", "97 songs • 6 hours, 5 minutes"])
        XCTAssertEqual(page.about, "A mellow brew of everything from Americana to indie.")
        XCTAssertEqual(page.songs.map(\.id), ["H-zVEnHB3_g", "HedhexHvLZs", "LKroEZ9vVyw", "pNVo56WV5Nw", "jXpUsKqVDtw"])
        XCTAssertEqual([page.songs[0].title, page.songs[0].artists.joined()], ["Your Other Life", "Lord Huron"])
        XCTAssertTrue(page.songs.allSatisfy { $0.durationMs > 0 })
        XCTAssertEqual(youtube.asked, [id])
    }

    func testAPlaylistIsReadForThreePagesAtMostAndARadioForOne() async throws {
        // The recording has lost its token for more: it is put back, as YouTube sends it.
        let more = #"{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"MORE"}}}}"#
        let whole = String(decoding: try recorded("playlist_mood"), as: UTF8.self)
        guard var all = try JSONSerialization.jsonObject(with: Data(whole.utf8)) as? [String: Any], var contents = all["contents"] as? [String: Any],
              var two = contents["twoColumnBrowseResultsRenderer"] as? [String: Any], var second = two["secondaryContents"] as? [String: Any],
              var list = second["sectionListRenderer"] as? [String: Any], var sections = list["contents"] as? [[String: Any]],
              var shelf = sections[0]["musicPlaylistShelfRenderer"] as? [String: Any], var rows = shelf["contents"] as? [Any] else { return XCTFail("another shape") }
        let token = try JSONSerialization.jsonObject(with: Data(more.utf8))
        rows.append(token)
        shelf["contents"] = rows; sections[0]["musicPlaylistShelfRenderer"] = shelf; list["contents"] = sections; second["sectionListRenderer"] = list
        two["secondaryContents"] = second; contents["twoColumnBrowseResultsRenderer"] = two; all["contents"] = contents
        let first = try JSONSerialization.data(withJSONObject: all), next = try JSONSerialization.data(withJSONObject: ["onResponseReceivedActions": [["appendContinuationItemsAction": ["continuationItems": [token]]]]])

        let youtube = YouTube(), sound = YouTubeSound(send: { try youtube.send($0) })
        youtube.answers = ["VLPLlong": first, "VLRDlong": first, "MORE": next]
        _ = try await sound.playlist("PLlong")
        XCTAssertEqual(youtube.asked, ["VLPLlong", "MORE", "MORE"])
        youtube.asked = []
        _ = try await sound.playlist("VLRDlong")
        XCTAssertEqual(youtube.asked, ["VLRDlong"])
        // No more of it can be read: what is there counts.
        youtube.answers["MORE"] = nil
        let songs = try await sound.playlist("VLPLlong").songs
        XCTAssertEqual(songs.count, 5)
    }

    func testATilesColourIsLiftedSoItsTitleReads() {
        XCTAssertEqual(MoodTile(title: "", params: "").tint, ARGB(0xFF3A_3A44))
        XCTAssertEqual(MoodTile(title: "", params: "", color: 0xFF00_0000).tint, ARGB(0xFF3A_3A44))
        XCTAssertEqual(MoodTile(title: "", params: "", color: 0xFFFF_0000).tint, ARGB(0xFFD8_4C4C))
    }

    // MARK: What is kept

    /// A YouTube of the test's own, and its clock.
    private final class World: @unchecked Sendable {
        var time = Date(timeIntervalSince1970: 1_790_000_000), grids: MoodGrids?, shelves: [MoodShelf]? = [], asked = 0, opened: [String] = []
        /// Holds each page back until it is let go.
        var isHeld = false, together = 0, most = 0
        let lock = NSLock()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        init() { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: folder) }

        func book() -> MoodBook {
            MoodBook(folder: folder, now: { self.lock.withLock { self.time } }, grids: {
                try self.lock.withLock { self.asked += 1; if let g = self.grids { return g }; throw URLError(.timedOut) }
            }, page: { tile in
                self.lock.withLock { self.opened.append(tile.title); self.together += 1; self.most = max(self.most, self.together) }
                while self.lock.withLock({ self.isHeld }) { try await Task.sleep(nanoseconds: 1_000_000) }
                return try self.lock.withLock {
                    self.together -= 1
                    guard let shelves = self.shelves else { throw URLError(.timedOut) }
                    return MoodPage(title: tile.title, shelves: shelves)
                }
            })
        }
        func pass(_ seconds: Double) { lock.withLock { time += seconds } }
        func hold(_ on: Bool) { lock.withLock { isHeld = on } }
    }
    private let chill = MoodTile(title: "Chill", params: "chill"), rock = MoodTile(title: "Rock", params: "rock"), pop = MoodTile(title: "Pop", params: "pop")
    private func shelf(_ covers: String...) -> MoodShelf {
        MoodShelf(title: "Playlists", cards: covers.enumerated().map { FoundAlbum(id: "VL\($0)", title: "List \($0)", artist: "", cover: "https://lh3.googleusercontent.com/\($1)=w544-h544") })
    }
    private let day = 86_400.0

    func testTheGridsAreReadOnceADayAndKept() async {
        let world = World()
        world.grids = MoodGrids(moods: [chill], genres: [rock])
        let book = world.book()
        for _ in 0..<2 { let now = await book.current(); XCTAssertEqual(now, world.grids) }
        // Another start of Stash on the same day.
        let again = world.book(), saved = await again.saved().grids
        XCTAssertEqual(saved, world.grids)
        _ = await again.current()
        XCTAssertEqual(world.asked, 1)
        world.pass(day)
        _ = await again.current()
        XCTAssertEqual(world.asked, 2)
    }

    func testWithoutAnAnswerTheOldTilesStayAndTheNextTryWaitsAnHour() async {
        let world = World(), book = world.book(), old = MoodGrids(moods: [chill], genres: [rock])
        world.grids = old
        _ = await book.current()
        world.pass(day)
        world.grids = nil
        for _ in 0..<2 { let now = await book.current(); XCTAssertEqual(now, old) }
        XCTAssertEqual(world.asked, 2)
        world.pass(3601)
        // An answer that lacks a grid doesn't empty it.
        world.grids = MoodGrids(moods: [pop])
        let now = await book.current()
        XCTAssertEqual(now, MoodGrids(moods: [pop], genres: [rock]))
        _ = await book.current()
        XCTAssertEqual(world.asked, 3)
    }

    func testAPageHoldsForHalfAnHourAndAnEmptyOneNotAtAll() async throws {
        let world = World(), book = world.book()
        _ = try await book.page(of: chill)
        world.shelves = [shelf("a", "b")]
        for _ in 0..<2 { _ = try await book.page(of: chill) }
        XCTAssertEqual(world.opened, ["Chill", "Chill"])
        world.pass(1801)
        world.shelves = nil
        do { _ = try await book.page(of: chill); XCTFail("it didn't say that YouTube gave no answer") } catch {}
        // The covers it had stay.
        let covers = await book.saved().covers
        XCTAssertEqual(covers["chill"], ["https://lh3.googleusercontent.com/a=w128-h128", "https://lh3.googleusercontent.com/b=w128-h128"])
    }

    func testCoversHoldForAWeekAndGoWithTheirTile() async {
        let world = World(), book = world.book()
        world.grids = MoodGrids(moods: [chill], genres: [rock])
        _ = await book.current()
        world.shelves = [shelf("a", "a", "b", "c")]
        for _ in 0..<2 {
            let covers = await book.covers(of: chill)
            XCTAssertEqual(covers, ["https://lh3.googleusercontent.com/a=w128-h128", "https://lh3.googleusercontent.com/b=w128-h128"])
        }
        XCTAssertEqual(world.opened, ["Chill"])
        world.pass(7 * day)
        world.grids = MoodGrids(moods: [pop], genres: [rock])
        _ = await book.current()
        _ = await book.covers(of: rock)
        let kept = await world.book().saved().covers
        XCTAssertEqual(Array(kept.keys), ["rock"])
    }

    func testTwoPagesAreReadAtOnceForCoversAndATileThatLeftTheScreenCostsNothing() async {
        let world = World(), book = world.book()
        world.shelves = [shelf("a", "b")]
        world.hold(true)
        let tiles = [chill, rock, pop, MoodTile(title: "Jazz", params: "jazz")]
        var reads: [Task<[String]?, Never>] = []
        for tile in tiles {
            reads.append(Task { await book.covers(of: tile) })
            while reads.count <= 2, world.lock.withLock({ world.together }) < reads.count { await Task.yield() }
        }
        try? await Task.sleep(nanoseconds: 20_000_000)
        reads[2].cancel()
        world.hold(false)
        var found: [[String]?] = []
        for read in reads { found.append(await read.value) }
        XCTAssertEqual(world.most, 2)
        XCTAssertEqual(found.filter { $0 == nil }.count, 1)
        XCTAssertFalse(world.opened.contains("Pop"))
    }

    /// iOS starts the tiles in any order, the last ones of the page first too.
    func testOfTheTilesThatWaitTheOneNearestTheTopIsNext() async {
        let world = World(), book = world.book(), jazz = MoodTile(title: "Jazz", params: "jazz"), folk = MoodTile(title: "Folk", params: "folk")
        world.grids = MoodGrids(moods: [chill, pop], genres: [rock, jazz, folk])
        _ = await book.current()
        world.shelves = [shelf("a", "b")]
        world.hold(true)
        var reads: [Task<[String]?, Never>] = []
        for tile in [folk, jazz, rock, pop, chill] {
            reads.append(Task { await book.covers(of: tile) })
            while reads.count <= 2, world.lock.withLock({ world.together }) < reads.count { await Task.yield() }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        world.hold(false)
        for read in reads { _ = await read.value }
        XCTAssertEqual(Array(world.opened.prefix(3)), ["Folk", "Jazz", "Chill"])
        XCTAssertEqual(Set(world.opened.suffix(2)), ["Pop", "Rock"])
    }

    func testATileOpenedWhileItsCoversAreReadTakesThatPage() async throws {
        let world = World(), book = world.book()
        world.shelves = [shelf("a", "b")]
        world.hold(true)
        async let covers = book.covers(of: chill)
        while world.lock.withLock({ world.together }) < 1 { await Task.yield() }
        async let page = book.page(of: chill)
        try await Task.sleep(nanoseconds: 20_000_000)
        world.hold(false)
        let found = try await (covers, page)
        XCTAssertEqual(found.0?.count, 2)
        XCTAssertEqual(found.1.shelves.count, 1)
        XCTAssertEqual(world.opened, ["Chill"])
    }

    func testOnlyYouTubesOwnPicturesAreAskedForSmaller() {
        XCTAssertEqual(MoodBook.small("https://yt3.ggpht.com/x=s1024-c"), "https://yt3.ggpht.com/x=s128-c")
        XCTAssertEqual(MoodBook.small("https://example.com/x=w544-h544"), "https://example.com/x=w544-h544")
    }
}
