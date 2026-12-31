import XCTest
@testable import StashKit

/// Names and covers of the listener's own: from Android's SongEditsTest and the tests of who goes by a song's first names.
final class SongEditsTests: XCTestCase {
    private var path = "", store: LibraryStore!

    override func setUpWithError() throws {
        path = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).db").path
        store = try LibraryStore(path: path)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: path) }

    private func here(_ title: String = "Late Drives (Official Video)", art: String? = "a.jpg") throws -> Track {
        let track = try store.add(Track(title: title, artist: "Marlow Vane - Topic", album: "Uploads", durationMs: 200_000, fileName: "\(title).m4a", artName: art))
        return try XCTUnwrap(store.tracks().first { $0.id == track.id })
    }
    private func remote(_ id: String, _ title: String) -> RemoteTrack { RemoteTrack(id: id, title: title, artists: ["Marlow Vane - Topic"], album: "Uploads", durationMs: 200_000) }

    func testASongWearsWhatItIsGiven() throws {
        let song = try here()
        XCTAssertFalse(song.isEdited)
        let (now, freed) = try store.edit(song, SongEdit(title: " Late Drives ", artist: "", album: "Night Work", artName: "mine.jpg"))
        XCTAssertNil(freed)
        XCTAssertEqual([now.title, now.artist, now.album, now.artName], ["Late Drives", "Marlow Vane - Topic", "Night Work", "mine.jpg"], "an emptied field keeps what was in it")
        let read = try XCTUnwrap(store.tracks().first)
        XCTAssertEqual(read, now)
        XCTAssertEqual(read.came, song)
        XCTAssertTrue(try store.hasCover("mine.jpg"))
        // Another picture frees the first; the names stay the ones it came with underneath.
        let (again, old) = try store.edit(read, SongEdit(title: "Late Drives", artist: "Marlow Vane", album: "Night Work", artName: "other.jpg"))
        XCTAssertEqual(old, "mine.jpg")
        XCTAssertEqual(again.came, song)
        let (back, last) = try store.edit(again, nil)
        XCTAssertEqual(back, song)
        XCTAssertEqual(last, "other.jpg")
        XCTAssertEqual(try store.tracks(), [song])
        // Nothing changed is no edit.
        XCTAssertFalse(try store.edit(song, SongEdit(song)).track.isEdited)
    }

    func testASyncStillKnowsIt() async throws {
        let song = try here()
        _ = try store.edit(song, SongEdit(title: "Mine", artist: "Me", album: ""))
        let id = try store.file([remote("v", "Late Drives (Official Video)")], from: "youtubeMusic")[0].id
        let queue = try DownloadQueue(path: path)
        try await queue.want([id])
        let next = try await queue.next()
        XCTAssertNil(next, "it is here, by the names it came with")
        XCTAssertEqual(try store.files(of: [id]), [id: song.id])
    }

    func testItGoesWithTheSong() throws {
        let id = try store.file([remote("v", "Late Drives")], from: "youtubeMusic")[0].id
        try store.setLiked(song: id, at: Date())
        let streaming = try XCTUnwrap(store.streams().first)
        let now = try store.edit(streaming, SongEdit(title: "Mine", artist: "Me", album: "")).track
        XCTAssertEqual(now.asked?.song.title, "Late Drives", "it is looked up by its own")
        XCTAssertEqual(try store.streams().first?.title, "Mine")
        // A file comes for it.
        let file = try here("Late Drives")
        try store.link(id, to: file.id)
        XCTAssertEqual(try store.tracks().first?.title, "Mine")
        XCTAssertEqual(try store.tracks().first?.came.title, "Late Drives")
        // And goes again.
        try store.remove(file.id)
        XCTAssertEqual(try store.edits().keys.map { $0 }, [-id])
        try store.db.run("DELETE FROM songs WHERE id = ?", [.int(id)])
        XCTAssertEqual(try store.edits(), [:])
    }

    func testAFileThatComesInWearsItAtOnce() async throws {
        let id = try store.file([remote("v", "Late Drives")], from: "youtubeMusic")[0].id
        _ = try store.edit(XCTUnwrap(store.streams([id]).first), SongEdit(title: "Mine", artist: "Me", album: ""))
        let queue = try DownloadQueue(path: path)
        try await queue.want([id])
        let wanted = try await queue.next(), item = try XCTUnwrap(wanted)
        XCTAssertEqual(item.song.song.title, "Late Drives", "it is looked for by its own")
        let added = try await queue.finish(id, with: Track(title: "Late Drives", artist: "Marlow Vane - Topic", album: "Uploads", durationMs: 200_000, fileName: "late.m4a"))
        XCTAssertEqual(added?.title, "Mine")
        XCTAssertEqual(added?.came.title, "Late Drives")
        // Another service's copy of the same song is still recognised by the names it came with.
        let other = try store.file([remote("s", "Late Drives")], from: "spotify")[0].id
        try await queue.want([other])
        let next = try await queue.next()
        XCTAssertNil(next)
    }

    /// The listener's own name for a song would find another one there, or none.
    func testOthersAreAskedByItsFirstNames() throws {
        let song = try here("Late Drives", art: nil), named = try store.edit(song, SongEdit(title: "Our song", artist: "Me", album: "")).track
        XCTAssertEqual(named.lookedUp, song)
        XCTAssertEqual(WordsWanted(named), WordsWanted(song))
        let youTube = AddToYouTube.Song(named, video: nil)
        XCTAssertEqual(youTube.words, "Me - Our song", "it is called what the listener calls it")
        XCTAssertEqual(youTube.song.title, "Late Drives")
        // Hearted before it was named, and taken back after: the same like.
        try store.wantLiked(true, song, on: ["spotify"], at: Date())
        try store.wantLiked(false, named, on: ["spotify"], at: Date())
        XCTAssertEqual(try store.wantedLikes(on: "spotify").map(\.song.title), ["Late Drives"])
        XCTAssertEqual(try store.wantedLikes(on: "spotify").map(\.isWanted), [false])
    }

    func testAFileWithoutNamesIsAskedForByTheListeners() throws {
        let file = try store.add(Track(title: "AUD-20260101-WA0001", artist: "Unknown artist", durationMs: 200_000, fileName: "a.m4a"))
        let named = try store.edit(file, SongEdit(title: "Late Drives", artist: "Marlow Vane", album: "")).track
        XCTAssertEqual(named.lookedUp.title, "Late Drives")
        XCTAssertEqual(WordsWanted(named).artist, "Marlow Vane")
        XCTAssertEqual(named.came.title, "AUD-20260101-WA0001")
        for title in ["", "Recording 12", "20240101_101500", "intro.mp3", "PTT-20240101-WA0003"] { XCTAssertTrue(SongWords.sayNothing(title, by: "Marlow Vane"), title) }
        for title in ["1979", "2112", "Recording Angel", "Audition", "Voices", "Imagine"] { XCTAssertFalse(SongWords.sayNothing(title, by: "Marlow Vane"), title) }
        XCTAssertTrue(SongWords.sayNothing("Late Drives", by: "<unknown>"))
    }

    func testABlockGoesByItsFirstNames() throws {
        let song = try here()
        let now = try store.edit(song, SongEdit(title: "Mine", artist: "Me", album: "")).track
        try store.block([now.came], at: Date())
        XCTAssertEqual(try store.tracks(), [])
        XCTAssertTrue(try store.blocks().has("Marlow Vane - Topic", "Late Drives (Official Video)"))
    }
}
