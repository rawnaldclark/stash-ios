import XCTest
@testable import StashKit

final class PlaylistOrderTests: XCTestCase {
    private let store = try! LibraryStore(path: ":memory:")
    private func day(_ n: Int) -> Date { Date(timeIntervalSince1970: 1_798_000_000 + Double(n) * 86_400) }
    private func song(_ n: Int) -> RemoteTrack { RemoteTrack(id: "s\(n)", title: "Song \(n)", artists: ["Artist \(n % 3)"], album: "Album", durationMs: 1000 * n) }

    /// A service's playlist with these songs, as a sync on that day would leave it.
    private func sync(_ songs: [Int], on n: Int = 0) throws -> Playlist {
        _ = try store.list(Remote([RemotePlaylist(id: "p", name: "Mix", count: 0)], isComplete: true), kind: .playlist, of: "spotify", at: day(n))
        let playlist = try XCTUnwrap(try store.playlists().first)
        try store.fill(playlist, with: Remote(songs.map(song), isComplete: true), at: day(n))
        return try XCTUnwrap(try store.playlists().first)
    }
    private func order(_ playlist: Playlist, asListed: Bool = false) throws -> [Int] { try store.songs(in: playlist.id, asListed: asListed).map { Int($0.song.id.dropFirst())! } }
    private func id(_ n: Int) throws -> Int64 { try XCTUnwrap(try store.db.query("SELECT id FROM songs WHERE ref = 's\(n)'") { $0.int(0) }.first) }

    func testAMoveStaysThroughASync() throws {
        var list = try sync([1, 2, 3, 4, 5])
        XCTAssertFalse(list.isReordered)
        XCTAssertTrue(try store.move(id(5), in: list.id, before: id(2), after: id(1)))
        XCTAssertEqual(try order(list), [1, 5, 2, 3, 4])
        XCTAssertEqual(try order(list, asListed: true), [1, 2, 3, 4, 5], "the service's order is still known")

        // The service has another order now, one song less and two more: those come last, in its order.
        list = try sync([7, 4, 3, 2, 6, 5], on: 1)
        XCTAssertTrue(list.isReordered)
        XCTAssertEqual(try order(list), [5, 2, 3, 4, 7, 6])
        XCTAssertTrue(try store.move(id(6), in: list.id, before: nil, after: id(5)))
        XCTAssertEqual(try order(list), [5, 6, 2, 3, 4, 7])

        // A song that left has no place kept for it once something was moved.
        list = try sync([1, 7, 4, 3, 2, 6, 5], on: 2)
        XCTAssertEqual(try order(list), [5, 6, 2, 3, 4, 7, 1])

        try store.forgetOrder(of: list.id)
        XCTAssertEqual(try order(list), [1, 7, 4, 3, 2, 6, 5])
        XCTAssertFalse(try XCTUnwrap(try store.playlists().first).isReordered)
    }

    func testAMoveWhoseNeighboursAreGoneChangesNothing() throws {
        let list = try sync([1, 2, 3])
        _ = try sync([1, 2, 3])
        XCTAssertFalse(try store.move(id(1), in: list.id, before: 999, after: nil))
        XCTAssertFalse(try store.move(999, in: list.id, before: id(1), after: nil))
        XCTAssertFalse(try XCTUnwrap(try store.playlists().first).isReordered)
        XCTAssertTrue(try store.move(id(1), in: list.id, before: 999, after: id(3)), "the one above it is still there")
        XCTAssertEqual(try order(list), [2, 3, 1])
        XCTAssertTrue(try store.move(id(1), in: list.id, before: id(2), after: nil))
        XCTAssertEqual(try order(list), [1, 2, 3])
    }

    func testAnOwnPlaylistToo() throws {
        let tracks = try store.addAll((1...4).map { Track(title: "File \($0)", artist: "A", durationMs: 1000, fileName: "\($0).mp3", artName: "\($0).jpg") })
        let list = try XCTUnwrap(try store.makePlaylist("Mine", with: tracks.map(\.id), at: day(0)))
        func now() throws -> [Int64] { try store.songs(in: list).compactMap(\.trackID) }
        let rows = try store.songs(in: list).map(\.id)
        XCTAssertTrue(try store.move(rows[3], in: list, before: rows[0], after: nil))
        XCTAssertEqual(try now(), [4, 1, 2, 3])
        XCTAssertEqual(try store.playlists().first?.artName, "4.jpg", "it wears the cover of its first song")
        XCTAssertEqual(try store.coverSongs(of: list, most: 2), [4, 1])
        // Saved to it again, a song goes to the end, as it does without an order.
        try store.save([4], to: list, at: day(1))
        XCTAssertEqual(try now(), [1, 2, 3, 4])
        try store.take(rows[1], from: list)
        XCTAssertEqual(try now(), [1, 3, 4])
    }

    func testWhenASongCameIsKept() throws {
        var list = try sync([1, 2, 3])
        list = try sync([4, 3, 2, 1, 5], on: 3)
        let since = Dictionary(uniqueKeysWithValues: try store.songs(in: list.id).map { ($0.song.id, $0.joinedAt) })
        XCTAssertEqual(since["s1"], day(0))
        XCTAssertEqual(since["s4"], day(3))
        func shown(_ sort: PlaylistSort, isLiked: Bool = false, _ query: String = "") throws -> [Int] {
            PlaylistRow.of(try store.songs(in: list.id), in: [], isOnline: true, by: sort, isLiked: isLiked, matching: query).map { Int($0.song.song.id.dropFirst())! }
        }
        XCTAssertEqual(try shown(.listed), [4, 3, 2, 1, 5])
        XCTAssertEqual(try shown(.recentlyAdded), [5, 4, 1, 2, 3], "of those that came together the last one first, as on Android")
        XCTAssertEqual(try shown(.recentlyAdded, isLiked: true), [4, 3, 2, 1, 5])
        XCTAssertEqual(try shown(.title), [1, 2, 3, 4, 5])
        XCTAssertEqual(try shown(.artist), [3, 1, 4, 2, 5])
        XCTAssertEqual(try shown(.duration), [5, 4, 3, 2, 1])
        XCTAssertEqual(try shown(.listed, "artist 1"), [4, 1])
        XCTAssertEqual(try shown(.title, "nobody"), [])
    }

    func testRowsOfAListWithASongTwice() {
        let songs = [song(1), song(2), song(1)].enumerated().map { SyncedSong(id: $1.id == "s1" ? 1 : 2, service: "spotify", song: $1, trackID: $0 == 1 ? 9 : nil) }
        let file = Track(id: 9, title: "Song 2", artist: "Artist 2", durationMs: 2000, fileName: "9.mp3")
        let offline = PlaylistRow.of(songs, in: [file], isOnline: false)
        XCTAssertEqual(offline.map(\.id), [0, 1, 2])
        XCTAssertEqual(offline.map(\.track?.id), [nil, 9, nil])
        XCTAssertEqual(PlaylistRow.of(songs, in: [file], isOnline: true).map(\.track?.id), [-1, 9, -1])
    }

    func testABackupHasTheOrder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try LibraryStore(path: folder.appendingPathComponent("old.db").path), new = try LibraryStore(path: folder.appendingPathComponent("new.db").path)
        _ = try old.list(Remote([RemotePlaylist(id: "p", name: "Mix", count: 0)], isComplete: true), kind: .playlist, of: "spotify", at: day(0))
        let list = try XCTUnwrap(try old.playlists().first)
        try old.fill(list, with: Remote([1, 2, 3].map(song), isComplete: true), at: day(0))
        let rows = try old.songs(in: list.id).map(\.id)
        XCTAssertTrue(try old.move(rows[2], in: list.id, before: rows[0], after: nil))
        _ = try new.bring(from: old, replacing: false)
        let here = try XCTUnwrap(try new.playlists().first)
        XCTAssertTrue(here.isReordered)
        XCTAssertEqual(try new.songs(in: here.id).map(\.song.id), ["s3", "s1", "s2"])
        XCTAssertEqual(try new.songs(in: here.id, asListed: true).map(\.song.id), ["s1", "s2", "s3"])
        XCTAssertEqual(try new.songs(in: here.id).first?.joinedAt, day(0))
    }

    func testABigPlaylistMovesFast() throws {
        let list = try sync(Array(1...5_000)), started = Date()
        XCTAssertTrue(try store.move(id(5_000), in: list.id, before: id(1), after: nil))
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertEqual(try order(list).prefix(2), [5_000, 1])
    }
}
