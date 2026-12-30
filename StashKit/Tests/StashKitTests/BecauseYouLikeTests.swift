import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

/// "Because you like", against the answers YouTube Music gave for "Never Gonna Give You Up": the ones Android's tests read.
final class BecauseYouLikeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_793_000_000), day = 86_400.0
    private let rick = BecauseSeed(title: "Never Gonna Give You Up", artist: "Rick Astley", video: "lYBUbBu4W08")

    private func recorded(_ name: String) throws -> Data { try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))) }
    private func related() throws -> [RemoteTrack] { YouTubeSound.relatedSongs(try XCTUnwrap(JSON(try recorded("related")))) }
    private func song(_ title: String, _ artist: String) -> RemoteTrack { RemoteTrack(id: title + artist, title: title, artists: [artist]) }
    private func seed(_ title: String, _ artist: String, _ video: String = "v") -> BecauseSeed { BecauseSeed(title: title, artist: artist, video: video) }

    func testThePageOfRelatedSongsIsFoundByItsNameWhereverItsTabIs() async throws {
        let next = try recorded("related_next"), page = try recorded("related")
        let sound = YouTubeSound(send: { r in
            let body = r.httpBody.flatMap { JSON($0) }
            XCTAssertEqual(body?["videoId"]?.text ?? body?["browseId"]?.text, r.url!.path.hasSuffix("next") ? "lYBUbBu4W08" : "MPTRt_dcYZhAh5urI-1")
            return (r.url!.path.hasSuffix("next") ? next : page, HTTPURLResponse(url: r.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let songs = try await sound.related(to: "lYBUbBu4W08")
        XCTAssertEqual(songs.count, 23)
        XCTAssertEqual([songs.first { $0.title == "Don't Dream It's Over" }?.artists.first], ["Crowded House"])
    }

    func testAPlayFadesWithAgeAndALikeSaysMoreThanAPlay() {
        let plays = [("A", 0.0), ("A", 0), ("B", 14), ("C", 91), ("D", 0)].map { (seed: seed($0.0, "X"), at: now - $0.1 * day) }
        let found = BecauseYouLike.scores(plays, liked: [seed("D", "X"), seed("E", "Y")], tired: [], now: now)
        XCTAssertEqual(found.map(\.seed.title), ["D", "A", "E", "B"])
        XCTAssertEqual(found[0].score, 2.5, accuracy: 1e-9)
        XCTAssertEqual(found[3].score, exp(-1), accuracy: 1e-9)
        // Skipped twice lately: no start, however much it was played.
        XCTAssertFalse(BecauseYouLike.scores(plays, liked: [], tired: [BecauseYouLike.key("A", "X")], now: now).contains { $0.seed.title == "A" })
    }

    func testStartsAreOneForEachArtistDrawnFromTheFourteenBest() {
        var chance = SameChance(7)
        let picked = BecauseYouLike.draw([.init(seed: seed("a", "Madonna"), score: 9), .init(seed: seed("b", "Madonna, Britney Spears"), score: 8),
                                          .init(seed: seed("c", "Toto"), score: 2), .init(seed: seed("d", "Kenny Loggins"), score: 1)], using: &chance)
        XCTAssertEqual(picked.map(\.title), ["a", "c", "d"])
        var count: [String: Int] = [:]
        let many = (0..<30).map { BecauseYouLike.Candidate(seed: seed("\($0)", "Artist \($0)"), score: 30 - Double($0)) }
        for _ in 0..<2000 { for one in BecauseYouLike.draw(many, using: &chance) { count[one.title, default: 0] += 1 } }
        XCTAssertTrue(count.keys.allSatisfy { Int($0)! < 14 })
        XCTAssertGreaterThan(count.count, 3)
        XCTAssertGreaterThan(count["0"]!, count["13"]!)
    }

    func testARowIsTheRelatedSongsWithoutTheStartItselfAndTwoOfAnArtist() throws {
        let related = try related()
        let row = try XCTUnwrap(BecauseYouLike.rows([rick], [rick.video: related]) { _ in false }.first)
        XCTAssertEqual(row.songs.count, 12)
        XCTAssertEqual(row.songs.first?.title, "Don't Dream It's Over")
        XCTAssertFalse(row.songs.contains { $0.title.hasPrefix("Never Gonna Give You Up") })
        XCTAssertEqual(row.songs.filter { $0.artists == ["Madonna"] }.map(\.title), ["Like a Virgin", "Papa Don't Preach"])
        XCTAssertEqual(row.songs.filter { $0.title.lowercased().hasPrefix("holding out") }.count, 1)
        XCTAssertEqual(row.songs, related.filter { row.songs.contains($0) })
    }

    func testThreeQuartersOrMoreAreNewAndASongIsInOneRowOnly() throws {
        let related = try related()
        XCTAssertTrue(BecauseYouLike.rows([rick], [rick.video: related]) { _ in true }.isEmpty)
        let known = Set(related.prefix(8).map(\.id)), row = try XCTUnwrap(BecauseYouLike.rows([rick], [rick.video: related]) { known.contains($0.id) }.first)
        let heard = row.songs.filter { known.contains($0.id) }.count
        XCTAssertGreaterThan(heard, 0)
        XCTAssertLessThanOrEqual(heard * 3, row.songs.count - heard)

        let others = [seed("Take On Me", "a-ha", "other"), seed("Africa", "Toto", "third")]
        let rows = BecauseYouLike.rows([rick] + others, [rick.video: related, "other": related, "third": Array(related.prefix(14))]) { _ in false }
        XCTAssertEqual(rows.map(\.seed), [rick, others[0]], "the third has only songs that are in the others")
        XCTAssertTrue(Set(rows[0].songs.map(\.id)).isDisjoint(with: rows[1].songs.map(\.id)))
        XCTAssertFalse(rows.flatMap(\.songs).contains { $0.title == "Africa" })
        // What Home shows elsewhere goes, and a row that is left too short with it.
        let shown = Set(rows[0].songs.prefix(2).map { BecauseYouLike.key($0.title, $0.artists[0]) })
        XCTAssertEqual(BecauseYouLike.without([rows[0]], shown).first?.songs, Array(rows[0].songs.dropFirst(2)))
        XCTAssertTrue(BecauseYouLike.without([rows[0]], Set(rows[0].songs.dropFirst(3).map { BecauseYouLike.key($0.title, $0.artists[0]) })).isEmpty)
    }

    func testAnotherVersionOfTheStartIsLeftOutAndAnotherActsSongIsNot() {
        let love = seed("LOVE. (feat. Zacari)", "Kendrick Lamar")
        let page = [("LOVE. (Live)", "Kendrick Lamar"), ("Love - Remastered 2011", "Somebody Else"), ("Love", "A Cover Band"), ("LOVE. FEEL.", "Kendrick Lamar"),
                    ("Love Story", "Taylor Swift"), ("Lovers Rock", "TV Girl"), ("Lover, You Should've Come Over", "Jeff Buckley"), ("Loveless", "Lo Moon")].map { song($0.0, $0.1) }
        XCTAssertEqual(BecauseYouLike.rows([love], ["v": page]) { _ in false }.first?.songs.map(\.title), ["Love Story", "Lovers Rock", "Lover, You Should've Come Over", "Loveless"])
    }

    // MARK: With a library

    private final class World: @unchecked Sendable {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), lock = NSLock()
        var time = Date(timeIntervalSince1970: 1_793_000_000), asked: [String] = [], isDown = false
        let songs: [RemoteTrack]
        init(_ songs: [RemoteTrack]) { self.songs = songs; try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        deinit { try? FileManager.default.removeItem(at: folder) }
        var path: String { folder.appendingPathComponent("library.db").path }
        func maker() throws -> BecauseMaker {
            try BecauseMaker(path: path, file: folder.appendingPathComponent("because.json"), now: { self.time }, chance: 3, find: { seed in "video of \(seed.title)" }, related: { video in
                try self.lock.withLock {
                    self.asked.append(video)
                    if self.isDown { throw URLError(.timedOut) }
                    return self.songs.map { var s = $0; s.id = video + $0.id; return s }
                }
            })
        }
    }
    private func hear(_ store: LibraryStore, _ title: String, _ artist: String, _ at: Date) throws {
        let known = try store.tracks().first { $0.title == title }
        let track = try known ?? store.add(Track(title: title, artist: artist, durationMs: 200_000, fileName: title + ".m4a", addedAt: at))
        var listen = Listen(track, length: 200, at: at, rule: Listen.Rule())
        _ = listen.sounded(150)
        _ = try store.add(listen)
    }

    func testRowsAreMadeOnceADayOrAfterFourSongs() async throws {
        let world = World((0..<8).map { song("Song \($0)", "Artist \($0)") }), store = try LibraryStore(path: world.path), maker = try world.maker()
        let none = await maker.rows()
        XCTAssertTrue(none.isEmpty)
        for _ in 0..<3 { try hear(store, "Glass Hours", "Marlow Vane", world.time) }
        let still = await maker.rows()
        XCTAssertTrue(still.isEmpty, "three songs are too few to look again")
        try hear(store, "Glass Hours", "Marlow Vane", world.time)
        let rows = await maker.rows()
        XCTAssertEqual(rows.map(\.seed.title), ["Glass Hours"])
        XCTAssertEqual(rows.first?.songs.count, 8)
        XCTAssertEqual(world.asked, ["video of Glass Hours"])
        // Another start of Stash: they are kept, and nothing is asked.
        let again = try world.maker(), kept = await again.saved(), same = await again.rows()
        XCTAssertEqual([kept, same], [rows, rows])
        XCTAssertEqual(world.asked.count, 1)
        // The next day, without an answer: they stay, and for an hour nobody asks.
        world.time += 86_400
        world.isDown = true
        for _ in 0..<2 { let now = await again.rows(); XCTAssertEqual(now, rows) }
        XCTAssertEqual(world.asked.count, 2)
        world.time += 3601
        world.isDown = false
        _ = await again.rows()
        _ = await again.rows()
        XCTAssertEqual(world.asked.count, 3)
    }

    func testPlaysThatAreTakenOutTakeTheirRowsWithThem() async throws {
        let world = World((0..<8).map { song("Song \($0)", "Artist \($0)") }), store = try LibraryStore(path: world.path)
        for _ in 0..<4 { try hear(store, "Glass Hours", "Marlow Vane", world.time) }
        let maker = try world.maker(), rows = await maker.rows()
        XCTAssertEqual(rows.count, 1)
        _ = try store.removeAllPlays()
        await maker.forget()
        let saved = await maker.saved(), kept = await (try world.maker()).saved(), now = await maker.rows()
        XCTAssertEqual([saved, kept, now], [[], [], []])
    }

    func testALikedSongBeginsARowAndAHeardOneIsKnown() async throws {
        let world = World((0..<8).map { song("Song \($0)", "Artist \($0)") }), store = try LibraryStore(path: world.path)
        let id = try store.add(Track(id: 0, title: "Signal Fire", artist: "Ines Okoro", album: "", durationMs: 1000, fileName: "a.m4a", artName: nil, format: "m4a", addedAt: world.time)).id
        try store.setLiked(id, at: world.time)
        try hear(store, "Song 1", "Artist 1", world.time - 95 * 86_400)
        let rows = await (try world.maker()).rows()
        XCTAssertEqual(rows.map(\.seed.title), ["Signal Fire"])
        XCTAssertEqual(rows.first?.seed.track, id)
        // Heard once, however long ago, it isn't new.
        XCTAssertEqual(rows.first?.songs.count, 8)
        let heard = try store.everHeard()
        XCTAssertTrue(heard.contains(BecauseYouLike.key("Song 1", "Artist 1")))
    }

    func testASongThatWasSkippedTwiceBeginsNone() throws {
        let world = World([]), store = try LibraryStore(path: world.path)
        let id = try store.add(Track(id: 0, title: "Half Light", artist: "Marlow Vane", album: "", durationMs: 1000, fileName: "b.m4a", artName: nil, format: "m4a", addedAt: world.time)).id
        let track = try XCTUnwrap(try store.tracks().first { $0.id == id })
        for n in 1...2 { try store.addSkip(of: track, at: 5, on: world.time - Double(n) * 3600) }
        try store.addSkip(of: track, at: 5, on: world.time - 20 * 86_400)
        XCTAssertEqual(try store.becauseHistory(at: world.time).tired, [BecauseYouLike.key("Half Light", "Marlow Vane")])
    }
}
