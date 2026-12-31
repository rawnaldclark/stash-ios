import XCTest
@testable import StashKit

/// What counts as a play, and that it is kept with its date.
final class ListeningTests: XCTestCase {
    private var path: String!
    private var store: LibraryStore!
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        store = try LibraryStore(path: path)
    }

    private func own(_ title: String = "Own", ms: Int = 200_000) throws -> Track { try store.add(Track(title: title, artist: "Me", album: "Mine", durationMs: ms, fileName: title + ".mp3", format: "MP3")) }

    func testHalfASongIsAPlayWithinBounds() throws {
        let track = try own()
        for (length, needed) in [(200.0, 100.0), (45, 30), (20, 30), (900, 240), (0, 30)] {
            var listen = Listen(track, length: length, at: start)
            XCTAssertFalse(listen.sounded(needed - 0.5), "\(length)")
            XCTAssertTrue(listen.isSkip(at: 2), "\(length)")
            XCTAssertTrue(listen.sounded(0.5), "\(length)")
            XCTAssertFalse(listen.sounded(100), "only once")
            XCTAssertFalse(listen.isSkip(at: 5))
            XCTAssertEqual(listen.heard, needed + 100)
        }
        // A short song that played out isn't a play, and no skip either.
        var short = Listen(track, length: 20, at: start)
        XCTAssertFalse(short.sounded(20))
        XCTAssertFalse(short.isSkip(at: 20))
    }

    private func played(_ track: Track, _ after: Double = 0) throws -> Int64 {
        var listen = Listen(track, length: 200, at: start.addingTimeInterval(after))
        _ = listen.sounded(100)
        return try store.add(listen, in: TimeZone(secondsFromGMT: -5 * 3600)!)
    }

    func testPlaysAreKeptWithTheirDate() throws {
        let track = try own(), first = try played(track), second = try played(track, 86_400)
        try store.setHeard(187.5, of: second)
        let plays = try store.plays()
        XCTAssertEqual(plays.map(\.id), [second, first])
        XCTAssertEqual(plays[0].heardMs, 187_500)
        XCTAssertEqual(plays[1], Play(id: first, title: "Own", artist: "Me", album: "Mine", durationMs: 200_000, startedAt: start, heardMs: 100_000, track: track.id, day: 20_833, minute: 180))
        XCTAssertEqual(try store.plays(since: start.addingTimeInterval(1)).count, 1)
        XCTAssertEqual(try store.plays(limit: 1).map(\.id), [second])
        XCTAssertEqual(try store.tracks()[0].playCount, 2)
        // 8:00 in the morning of January 15, 2027 in London is 3:00 in New York.
        let clock = try store.db.query("SELECT local_day, local_minute FROM plays WHERE id = ?", [.int(first)]) { [$0.int(0), $0.int(1)] }
        XCTAssertEqual(clock, [[20_833, 180]])
        try store.addSkip(of: track, at: 12, on: start)
        XCTAssertEqual(try store.db.query("SELECT position_ms FROM skips WHERE track_id = ?", [.int(track.id)]) { $0.int(0) }, [12_000])

        // The song goes: that it was played stays, and what it was.
        try store.remove(track.id)
        XCTAssertEqual(try store.plays().map(\.title), ["Own", "Own"])
        XCTAssertNil(try store.plays()[0].track)
        XCTAssertEqual(try store.db.query("SELECT COUNT(*) FROM skips") { $0.int(0) }, [0])
    }

    func testAPlayFollowsItsSongToThePhoneAndAwayAgain() async throws {
        let song = try XCTUnwrap(store.file([RemoteTrack(id: "1", title: "Far", artists: ["A"], durationMs: 200_000)], from: "spotify").first)
        _ = try played(Track(streaming: song))
        XCTAssertEqual(try store.plays()[0].track, -song.id)
        XCTAssertEqual(try store.streams([song.id])[0].playCount, 1)
        let queue = try DownloadQueue(path: path)
        try await queue.want([song.id])
        _ = try await queue.next()
        let done = try await queue.finish(song.id, with: Track(title: "Far", artist: "A", durationMs: 200_000, fileName: "far.m4a", format: "AAC")), here = try XCTUnwrap(done)
        XCTAssertEqual(try store.plays()[0].track, here.id)
        XCTAssertEqual(here.playCount, 1)
        _ = try played(here, 300)
        try store.remove(here.id)
        XCTAssertEqual(try store.plays().map(\.track), [-song.id, -song.id])
        XCTAssertEqual(try store.streams([song.id])[0].playCount, 2)
    }
}
