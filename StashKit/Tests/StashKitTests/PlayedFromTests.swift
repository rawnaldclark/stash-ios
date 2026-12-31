import XCTest
@testable import StashKit

/// What songs were played from: kept with each play, with the queue, and as cards on Home.
final class PlayedFromTests: XCTestCase {
    private var path = ""
    private var store: LibraryStore!
    private var rng = Seeded(state: 3)

    override func setUpWithError() throws {
        path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        store = try LibraryStore(path: path)
    }

    private func own(_ title: String, _ artist: String = "Ann", _ album: String = "One", art: String? = nil) throws -> Track {
        try store.add(Track(title: title, artist: artist, album: album, durationMs: 200_000, fileName: UUID().uuidString, artName: art, format: "MP3"))
    }

    private func play(_ track: Track, _ minute: Int, _ list: PlayedFrom = .alone) throws { _ = try store.add(Listen(track, length: 200, at: Date(timeIntervalSince1970: 1_798_600_000 + Double(minute) * 60), from: list)) }

    func testAPlayKeepsWhatItWasPlayedFrom() throws {
        let a = try own("A")
        for (n, list) in [PlayedFrom.album("One", "Ann"), .album("One", "Ann", page: "MPREb_x"), .liked, .radio("Ann"), .alone].enumerated() { try play(a, n, list) }
        XCTAssertEqual(try store.plays().map(\.from), [.alone, .radio("Ann"), .liked, .album("One", "Ann", page: "MPREb_x"), .album("One", "Ann")])
        XCTAssertEqual(try store.plays()[3].from.page, "MPREb_x")
        XCTAssertEqual(try store.history().map(\.from), try store.plays().map(\.from))
        XCTAssertEqual(PlayedFrom.album("", "Ann"), .alone, "an album without a name can't be found again")
    }

    func testPlaysFromBeforeAreSongs() throws {
        // The library as it was one step before.
        let old = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        do {
            let db = try Database(path: old)
            for step in LibraryStore.schema.dropLast() { for sql in step { try db.run(sql) } }
            try db.run("PRAGMA user_version = \(LibraryStore.schema.count - 1)")
            try db.run("INSERT INTO plays (title, artist, album, duration_ms, started_at, local_day, local_minute) VALUES ('A', 'Ann', 'One', 1000, 5, 0, 0)")
        }
        let play = try XCTUnwrap(try LibraryStore(path: old).plays().first)
        XCTAssertEqual([play.title, play.from.kind.rawValue], ["A", "none"])
    }

    func testAListIsOneCardAndASongIsItsOwn() throws {
        let a = try own("A"), b = try own("B", "Ben", "Two"), c = try own("C"), again = try own("a ", "ANN")
        let mix = PlayedFrom(.mix, id: "stash:4", name: "Rainy"), list = PlayedFrom(.playlist, id: "7", name: "Drives")
        for (n, (track, from)) in [(c, .alone), (a, list), (b, list), (b, .album("Two", "Ben")), (b, .album("TWO ", "Bén", page: "x")), (a, mix), (a, .alone), (c, .liked), (again, .search), (b, list)].enumerated() { try play(track, n, from) }
        let plays = try store.plays()
        // The latest first: the playlist, "a" by itself, Liked Songs, the mix, the album (its two spellings differ by a space), and C.
        let cards = Recent.cards(plays, most: 9)
        XCTAssertEqual(cards.map(\.from.kind), [.playlist, .alone, .liked, .mix, .album, .album, .alone])
        XCTAssertEqual(cards.map(\.track), [b.id, again.id, c.id, a.id, b.id, b.id, c.id])
        XCTAssertEqual(Set(cards.map(\.id)).count, cards.count)
        XCTAssertEqual(Recent.cards(plays, most: 2).count, 2)
        // A playlist that is gone lets its songs count one by one.
        let without = Recent.cards(plays, most: 9) { $0.kind != .playlist }
        XCTAssertEqual(without.map(\.from.kind), [.alone, .alone, .liked, .mix, .album, .album, .alone])
        XCTAssertEqual(without.first?.track, b.id)
        // What plays now: its list when that has a card, else the song's own.
        XCTAssertEqual(Recent.playing(cards, .init(a, from: list)), list.key)
        XCTAssertEqual(Recent.playing(without, .init(a, from: list)), without[1].id, "the same song under another spelling")
        XCTAssertNil(Recent.playing(cards, .init(b)))
        XCTAssertNil(Recent.playing(cards, nil))
    }

    func testTheQueueKnowsWhichSongsCameWithTheList() throws {
        var queue = PlayQueue()
        let list = PlayedFrom.album("One", "Ann")
        queue.play((1...3).map { song($0) }, from: 0, as: list, using: &rng)
        queue.playNext(song(9))
        queue.join([song(10), song(11)], as: .radio("Song 3"))
        XCTAssertEqual(queue.entries.map(\.from), [list, .alone, list, list, .radio("Song 3"), .radio("Song 3")])
        let kept = try JSONDecoder().decode(SavedQueue.self, from: JSONEncoder().encode(queue.saved))
        let back = try XCTUnwrap(PlayQueue.restored(kept, from: [1, 2, 9, 10].map { song($0) })).queue
        XCTAssertEqual(back.entries.map(\.from), [list, .alone, list, .radio("Song 3")], "also when a song is gone")
        queue.lead([song(20)], as: .radio("Song 1"))
        XCTAssertEqual(queue.entries.map(\.from), [list, .radio("Song 1")])
        // One that 0.2.0 kept.
        let old = Data(#"{"songs":[1,2],"unshuffled":[0,1],"index":1,"isShuffled":false,"repeatMode":"off"}"#.utf8)
        XCTAssertEqual(PlayQueue.restored(try JSONDecoder().decode(SavedQueue.self, from: old), from: [song(1), song(2)])?.queue.entries.map(\.from), [.alone, .alone])
    }

    func testAPlaylistWearsItsFirstCovers() async throws {
        let songs = try ["x", nil, "x", "y", "z", "w", "v"].enumerated().map { n, art in try own("S\(n)", art: art) }
        let id = try XCTUnwrap(try store.makePlaylist("Drives", with: songs.map(\.id), at: Date()))
        XCTAssertEqual(try store.coverSongs(of: id).count, 4)
        XCTAssertEqual(try store.coverSongs(of: id).dropFirst(), [songs[3].id, songs[4].id, songs[5].id])
        try play(songs[0], 0, PlayedFrom(.playlist, id: String(id), name: "Drives"))
        try play(songs[1], 1, PlayedFrom(.mix, id: "stash:1", name: "Rainy"))
        let glance = try await ListeningReader(path: path).glance(today: Calendar.current.day(of: Date(timeIntervalSince1970: 1_798_600_000)))
        XCTAssertEqual(glance?.covers.keys.map { $0 }, [id])
        XCTAssertEqual(glance?.last.map(\.from.kind), [.mix, .playlist])
    }
}
