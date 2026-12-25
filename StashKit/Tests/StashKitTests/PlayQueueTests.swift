import XCTest
@testable import StashKit

/// The same numbers every run.
struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func song(_ n: Int, artist: String = "A", album: String = "", plays: Int = 0) -> Track {
    Track(id: Int64(n), title: "Song \(n)", artist: artist, album: album, durationMs: n * 1000, fileName: "\(n).mp3",
          addedAt: Date(timeIntervalSince1970: Double(n)), playCount: plays)
}

final class PlayQueueTests: XCTestCase {
    private var rng = Seeded(state: 7)
    private func queue(_ n: Int = 5, from start: Int = 0) -> PlayQueue {
        var q = PlayQueue()
        q.play((0..<n).map { song($0) }, from: start, using: &rng)
        return q
    }
    private func ids(_ q: PlayQueue) -> [Int64] { q.entries.map(\.track.id) }

    func testShuffleTurnedOnPartwayPlaysEverySongOnce() {
        for seed in 0..<200 {
            rng = Seeded(state: UInt64(seed))
            var q = queue(20, from: 13)
            q.setShuffled(true, using: &rng)
            var heard = [q.current!.track.id]
            while q.advance() { heard.append(q.current!.track.id) }
            XCTAssertEqual(heard.first, 13)
            XCTAssertEqual(heard.sorted(), Array(0..<20))
        }
    }

    func testASongTappedWhileShuffledIsFirstAndTheRestFollow() {
        var q = PlayQueue()
        q.setShuffled(true, using: &rng)
        q.play((0..<20).map { song($0) }, from: 8, using: &rng)
        XCTAssertEqual(q.current?.track.id, 8)
        XCTAssertEqual(q.upNext.count, 19)
        XCTAssertNotEqual(ids(q), Array(0..<20))
    }

    func testShuffleOffGoesBackToTheOrderOnTheSameSong() {
        var q = queue(20, from: 4)
        q.setShuffled(true, using: &rng)
        _ = q.advance()
        let playing = q.current
        q.setShuffled(false, using: &rng)
        XCTAssertEqual(ids(q), Array(0..<20))
        XCTAssertEqual(q.current, playing)
    }

    func testRepeat() {
        var q = queue(2, from: 1)
        XCTAssertFalse(q.advance())
        XCTAssertEqual(q.current?.track.id, 1)
        q.repeatMode = .all
        XCTAssertTrue(q.advance())
        XCTAssertEqual(q.current?.track.id, 0)
        XCTAssertTrue(q.goBack())
        XCTAssertEqual(q.current?.track.id, 1)
        q.repeatMode = .one
        XCTAssertEqual(q.following()?.track.id, 1)
        XCTAssertEqual(q.following(skipping: true)?.track.id, 0)
    }

    func testPlayNextAndAppendKeepTheirPlaceWhenShuffleEnds() {
        var q = queue(4, from: 1)
        q.setShuffled(true, using: &rng)
        q.playNext(song(50))
        q.append(song(60))
        XCTAssertEqual(q.entries[1].track.id, 50)
        XCTAssertEqual(q.entries.last?.track.id, 60)
        q.setShuffled(false, using: &rng)
        XCTAssertEqual(ids(q), [0, 1, 50, 2, 3, 60])
    }

    func testSeveralSongsPutNextPlayInTheOrderTheyWereAdded() {
        var q = queue(3)
        for id in [50, 51] { q.playNext(song(id)) }
        XCTAssertEqual(ids(q), [0, 50, 51, 1, 2])
        q.advance(skipping: true)
        q.playNext(song(52))
        XCTAssertEqual(ids(q), [0, 50, 51, 52, 1, 2], "behind what still waits from before")
        while q.current?.track.id != 1 { q.advance(skipping: true) }
        q.playNext(song(53))
        XCTAssertEqual(ids(q), [0, 50, 51, 52, 1, 53, 2])
    }

    func testTheSameSongTwiceIsTwoPlaces() {
        var q = queue(2)
        q.playNext(song(0))
        XCTAssertEqual(ids(q), [0, 0, 1])
        q.remove(q.entries[1].id)
        XCTAssertEqual(ids(q), [0, 1])
    }

    func testRemoveAndMove() {
        var q = queue(5, from: 2)
        q.remove(q.entries[2].id)
        XCTAssertEqual(q.entries.count, 5, "the playing song stays")
        q.remove(q.entries[0].id)
        XCTAssertEqual(q.current?.track.id, 2)
        q.moveUpNext(from: 1, to: 0)
        XCTAssertEqual(ids(q), [1, 2, 4, 3])
        q.moveUpNext(from: 0, to: 9)
        XCTAssertEqual(ids(q), [1, 2, 4, 3])
    }

    func testAShuffledQueueComesBackAsItWas() throws {
        var q = queue(12, from: 3)
        q.setShuffled(true, using: &rng)
        _ = q.advance()
        q.repeatMode = .all
        let kept = try JSONDecoder().decode(SavedQueue.self, from: JSONEncoder().encode(q.saved))
        var (back, sameSong) = try XCTUnwrap(PlayQueue.restored(kept, from: (0..<12).map { song($0) }))
        XCTAssertTrue(sameSong)
        XCTAssertEqual(ids(back), ids(q))
        XCTAssertEqual(back.current?.track, q.current?.track)
        XCTAssertEqual(back.repeatMode, .all)
        back.setShuffled(false, using: &rng)
        XCTAssertEqual(ids(back), Array(0..<12))
    }

    func testASavedQueueLosesDeletedSongs() throws {
        let saved = queue(5, from: 2).saved
        let left = [0, 1, 3].map { song($0) }
        let (q, sameSong) = try XCTUnwrap(PlayQueue.restored(saved, from: left))
        XCTAssertFalse(sameSong)
        XCTAssertEqual(ids(q), [0, 1, 3])
        XCTAssertEqual(q.current?.track.id, 3, "the next one left")
        XCTAssertEqual(PlayQueue.restored(saved, from: [song(0)])?.queue.current?.track.id, 0)
        XCTAssertNil(PlayQueue.restored(saved, from: []))
        XCTAssertNil(PlayQueue.restored(PlayQueue().saved, from: left))
    }

    func testEmptyQueue() {
        var q = PlayQueue()
        XCTAssertNil(q.current); XCTAssertNil(q.following()); XCTAssertFalse(q.advance()); XCTAssertFalse(q.goBack())
        q.play([], from: 3, using: &rng)
        q.setShuffled(true, using: &rng)
        q.append(song(1))
        XCTAssertEqual(q.current?.track.id, 1)
    }
}
