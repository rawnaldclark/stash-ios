import XCTest
@testable import StashKit

final class ReviewTests: XCTestCase {
    private func library() throws -> LibraryStore {
        let store = try LibraryStore(path: NSTemporaryDirectory() + "stash-\(UUID().uuidString).db")
        try store.list(Remote([RemotePlaylist(id: "p", name: "P")], isComplete: true), kind: .playlist, of: "spotify", at: Date())
        let songs = ["One", "Two", "Three"].map { RemoteTrack(id: "ref" + $0, title: $0, artists: ["Ann"], album: "First", durationMs: 200_000) }
        try store.fill(try store.playlists()[0], with: Remote(songs, isComplete: true), at: Date())
        try store.setOn(try store.playlists()[0].id, true)
        return store
    }

    func testASongThatWasntFoundWaitsForTheListenersOwnMatch() throws {
        let store = try library(), queue = try store.waiting(limit: 9)
        XCTAssertEqual(queue.count, 3)
        try store.leaveOut(queue[0].id, because: LibraryStore.notFound, at: Date(timeIntervalSince1970: 1))
        try store.leaveOut(queue[1].id, because: LibraryStore.notFound + ", and Tidal was busy. Try again later.", at: Date(timeIntervalSince1970: 2))
        try store.leaveOut(queue[2].id, because: "The download kept breaking off", at: Date(timeIntervalSince1970: 3))
        XCTAssertEqual(try store.unmatched().map(\.song.title), ["Two", "One"], "the newest first, and only those that weren't found")
        try store.pick("abcdefghijk", for: queue[0].id)
        XCTAssertEqual(try store.unmatched().map(\.song.title), ["Two"])
        XCTAssertEqual(try store.waiting(limit: 9).map(\.id), [queue[0].id])
        XCTAssertEqual(try store.picked(for: queue[0].id), "abcdefghijk")
        XCTAssertNil(try store.picked(for: queue[1].id))
        let asked = queue[0].song.played(as: "abcdefghijk")
        XCTAssertEqual([asked.service, asked.song.id, asked.song.title, asked.song.album], ["youtubeMusic", "abcdefghijk", "One", "First"])
        XCTAssertEqual(asked.id, queue[0].id)
    }

    func testAFlaggedSongGetsAnotherFileInItsPlace() throws {
        let store = try library(), song = try XCTUnwrap(try store.waiting(limit: 1).first).id
        let mine = try store.add(Track(title: "Mine", artist: "Me", durationMs: 1000, fileName: "mine.mp3"))
        let came = try XCTUnwrap(try store.finish(song, with: Track(title: "One", artist: "Ann", album: "First", durationMs: 200_000, fileName: "old.m4a", artName: "a.jpg", format: "AAC"), from: "wrongvideo1", at: Date()))
        XCTAssertTrue(try store.isDownload(came.id))
        XCTAssertFalse(try store.isDownload(mine.id), "the listener's own file")
        XCTAssertEqual(try store.video(of: came.id), "wrongvideo1")
        try store.setLiked(came.id, at: Date(timeIntervalSince1970: 5))
        try store.countPlay(came.id)
        try store.flag(came.id, at: Date())
        XCTAssertEqual(try store.flagged().map(\.id), [came.id])
        let new = Track(title: "Whatever", artist: "Else", durationMs: 201_000, fileName: "new.m4a", format: "AAC")
        let swapped = try XCTUnwrap(try store.swap(came.id, for: new, picked: "rightvideo1", at: Date()))
        XCTAssertEqual(swapped.old, "old.m4a")
        XCTAssertEqual([swapped.track.title, swapped.track.artist, swapped.track.fileName, swapped.track.artName], ["One", "Ann", "new.m4a", "a.jpg"])
        XCTAssertEqual([swapped.track.durationMs, swapped.track.playCount], [201_000, 1])
        XCTAssertEqual(swapped.track.likedAt, Date(timeIntervalSince1970: 5))
        XCTAssertEqual(try store.flagged(), [])
        XCTAssertEqual(try store.video(of: came.id), "rightvideo1")
        XCTAssertEqual(try store.picked(for: song), "rightvideo1", "another download takes the same one")
        // It is right after all, or gone.
        try store.flag(came.id, at: Date())
        try store.flag(came.id, at: nil)
        XCTAssertEqual(try store.flagged(), [])
        try store.remove(came.id)
        XCTAssertNil(try store.swap(came.id, for: new, picked: "rightvideo1", at: Date()))
    }

    func testWhatResyncOffers() {
        func version(_ id: String, _ seconds: Int, _ title: String = "One", isSong: Bool = true) -> SongVersion {
            SongVersion(song: RemoteTrack(id: id, title: title, artists: ["Ann"], durationMs: seconds * 1000), isSong: isSong)
        }
        let found = [version("a", 260), version("b", 203), version("c", 200, "Other"), version("d", 201, isSong: false), version("e", 199)]
        XCTAssertEqual(SongVersion.best(found, of: "One", by: "Ann", length: 200_000, but: nil)?.id, "e")
        XCTAssertEqual(SongVersion.best(found, of: "One", by: "Ann", length: 200_000, but: "e")?.id, "d")
        XCTAssertNil(SongVersion.best([found[0]], of: "One", by: "Ann", length: 200_000, but: nil), "a minute longer is another recording")
        XCTAssertEqual(SongVersion.best(found, of: "One", by: "Ann", length: 0, but: "a")?.id, "b")
    }
}
