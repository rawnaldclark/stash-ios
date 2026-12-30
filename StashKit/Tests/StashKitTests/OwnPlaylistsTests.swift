import XCTest
@testable import StashKit

/// Playlists the listener makes: Android's rules for them, and the rest of the library leaving them alone.
final class OwnPlaylistsTests: XCTestCase {
    private var store: LibraryStore!
    private var syncer: Syncer!
    private var queue: DownloadQueue!
    private let later = Date(timeIntervalSince1970: 2_000)

    override func setUpWithError() throws {
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        store = try LibraryStore(path: path)
        syncer = try Syncer(path: path) { Date(timeIntervalSince1970: 1_000) }
        queue = try DownloadQueue(path: path)
    }

    private func remote(_ id: String, art: String? = nil) -> RemoteTrack { RemoteTrack(id: id, title: "Song \(id)", artists: ["Marlow Vane"], artURL: art, durationMs: 200_000) }
    /// A song to stream: its `Track` id.
    private func streaming(_ id: String, art: String? = nil) throws -> Int64 { -(try store.file([remote(id, art: art)], from: "youtubeMusic")[0].id) }
    private func here(_ title: String, art: String? = nil) throws -> Int64 {
        try store.add(Track(title: title, artist: "Marlow Vane", durationMs: 200_000, fileName: "\(title).flac", artName: art, format: "FLAC")).id
    }
    private func titles(_ playlist: Int64) throws -> [String] { try store.songs(in: playlist).map(\.song.title) }
    private func made(_ name: String = "Late Drives", with tracks: [Int64] = []) async throws -> Int64 {
        let id = try await syncer.makePlaylist(name, with: tracks)
        return try XCTUnwrap(id)
    }

    func testAPlaylistIsMadeNamedAndRenamed() async throws {
        let long = String(repeating: "a", count: 130)
        let blank = try await syncer.makePlaylist("  \n", with: [])
        XCTAssertNil(blank, "it needs a name")
        let id = try await made("  Late Drives ")
        var playlist = try XCTUnwrap(try store.playlists().first)
        XCTAssertEqual(playlist.name, "Late Drives")
        XCTAssertTrue(playlist.isOwn)
        XCTAssertFalse(playlist.isOn, "kept on this phone only once the listener says so")
        XCTAssertNotNil(playlist.syncedAt, "there is nothing to read")
        XCTAssertEqual(playlist.count, 0)

        try await syncer.rename(id, to: " ")
        XCTAssertEqual(try store.playlists().first?.name, "Late Drives")
        try await syncer.rename(id, to: long)
        playlist = try XCTUnwrap(try store.playlists().first)
        XCTAssertEqual(playlist.name.count, 100, "as long as Android's")

        // A service's playlist is the service's: neither renamed, nor added to, nor removed.
        try store.list(Remote([RemotePlaylist(id: "p", name: "Night Drive", count: 0)], isComplete: true), kind: .playlist, of: "spotify", at: later)
        let theirs = try XCTUnwrap(try store.playlists().first { !$0.isOwn }).id
        try await syncer.rename(theirs, to: "Mine")
        try await syncer.save([streaming("a")], to: theirs)
        try await syncer.removePlaylist(theirs)
        XCTAssertEqual(try store.playlists().first { !$0.isOwn }?.name, "Night Drive")
        XCTAssertEqual(try titles(theirs), [])
    }

    func testAPictureOfTheListenersOwn() async throws {
        let id = try await made(with: [try streaming("a", art: "https://p/a.jpg")])
        func shown() throws -> Playlist { try XCTUnwrap(store.playlists().first { $0.id == id }) }
        XCTAssertEqual(try shown().artURL, "https://p/a.jpg", "its first song's")
        XCTAssertFalse(try shown().hasPicture)
        let none = try await syncer.setPicture(id, "one.jpg")
        XCTAssertNil(none)
        XCTAssertEqual(try shown().artName, "one.jpg")
        XCTAssertNil(try shown().artURL, "the song's would go before it")
        XCTAssertTrue(try shown().hasPicture)
        let first = try await syncer.setPicture(id, "two.jpg")
        XCTAssertEqual(first, "one.jpg", "its file can go")
        let second = try await syncer.setPicture(id, nil)
        XCTAssertEqual(second, "two.jpg")
        XCTAssertEqual(try shown().artURL, "https://p/a.jpg")
        // A service's playlist keeps the service's.
        try store.list(Remote([RemotePlaylist(id: "p", name: "Theirs", artURL: "https://p/t.jpg", count: 0)], isComplete: true), kind: .playlist, of: "spotify", at: Date(timeIntervalSince1970: 500))
        let theirs = try XCTUnwrap(store.playlists().first { $0.name == "Theirs" })
        _ = try await syncer.setPicture(theirs.id, "mine.jpg")
        XCTAssertEqual(try store.playlists().first { $0.name == "Theirs" }?.artURL, "https://p/t.jpg")
    }

    func testLikesFromOnePlace() throws {
        func song(_ id: Int64, isLiked: Bool = false) -> Track { Track(id: id, title: "Song \(id)", artist: "A", durationMs: 1, fileName: "", likedAt: isLiked ? Date(timeIntervalSince1970: Double(id)) : nil) }
        let songs = [song(1, isLiked: true), song(2, isLiked: true), song(3), song(4), song(5)], likes: [String: [Int64]] = ["spotify": [4, 2, 4], "youtubeMusic": [3, 4]]
        XCTAssertEqual(songs.liked(and: likes, from: .all).map(\.id), [2, 1, 4, 3])
        XCTAssertEqual(songs.liked(and: likes, from: .stash).map(\.id), [2, 1])
        XCTAssertEqual(songs.liked(and: likes, from: .spotify).map(\.id), [4, 2], "in the service's order, also one that is liked in Stash too")
        XCTAssertEqual(songs.liked(and: likes, from: .youtubeMusic).map(\.id), [3, 4])
        XCTAssertEqual(LikedFrom.offered(hasOwn: true, services: ["spotify"]), [.all, .stash, .spotify])
        XCTAssertEqual(LikedFrom.offered(hasOwn: false, services: ["spotify", "youtubeMusic"]), [.all, .spotify, .youtubeMusic])
        XCTAssertEqual(LikedFrom.offered(hasOwn: false, services: ["spotify"]), [], "there is nothing to choose")
    }

    func testSongsGoToTheEndAndOneThatIsInItMovesThere() async throws {
        let a = try streaming("a"), b = try here("Here"), c = try streaming("c")
        let id = try await made(with: [a, b])
        try await syncer.save([c], to: id)
        XCTAssertEqual(try titles(id), ["Song a", "Here", "Song c"])
        try await syncer.save([a], to: id)
        XCTAssertEqual(try titles(id), ["Here", "Song c", "Song a"], "as on Android, it isn't in it twice")
        try await syncer.save([b, 999, -999], to: id)
        XCTAssertEqual(try titles(id), ["Song c", "Song a", "Here"], "a song that is gone is passed over")

        let songs = try store.songs(in: id)
        XCTAssertEqual(songs.map(\.trackID), [nil, nil, b])
        let playlist = try XCTUnwrap(try store.playlists().first)
        XCTAssertEqual(playlist.count, 3)
        XCTAssertEqual(playlist.onPhone, 1)

        try await syncer.take(songs[0].id, from: id)
        XCTAssertEqual(try titles(id), ["Song a", "Here"])
        try await syncer.save([c], to: id)
        XCTAssertEqual(try titles(id), ["Song a", "Here", "Song c"])
    }

    func testASongWithAFileIsOneSongWhereverItCameFrom() async throws {
        let track = try here("Here")
        let id = try await made(with: [track])
        XCTAssertEqual(try store.songs(in: id).map(\.service), ["file"])
        // A service turns out to have it too: added again, from that service, it is still the same song.
        let song = try store.file([remote("a")], from: "spotify")[0].id
        try store.link(song, to: track)
        try await syncer.save([-song], to: id)
        XCTAssertEqual(try store.songs(in: id).map(\.service), ["spotify"])
        try await syncer.save([track], to: id)
        XCTAssertEqual(try store.songs(in: id).map(\.id), [song], "the service's comes first: it can still stream once the file is gone")
        try store.remove(track)
        XCTAssertEqual(try store.songs(in: id).map(\.trackID), [nil])
    }

    func testAFileThatGoesLeavesThePlaylistUnlessAServiceHasTheSong() async throws {
        let only = try here("Only here"), both = try here("Both")
        let id = try await made(with: [only, both])
        let song = try store.file([remote("a")], from: "spotify")[0].id
        try store.link(song, to: both)
        try store.remove(only)
        try store.remove(both)
        XCTAssertEqual(try store.songs(in: id).map(\.id), [song], "in the place its file had")
        XCTAssertEqual(try store.db.query("SELECT COUNT(*) FROM songs WHERE service = 'file'") { $0.int(0) }, [0])
    }

    func testAPlaylistKeptOnThePhoneWantsItsSongs() async throws {
        let a = try streaming("a"), b = try here("Here")
        let id = try await made(with: [a, b])
        var waiting = try await queue.waiting().map(\.song.song.title)
        XCTAssertEqual(waiting, [])
        try await syncer.setOn([id], true)
        waiting = try await queue.waiting().map(\.song.song.title)
        XCTAssertEqual(waiting, ["Song a"], "an audio file has nothing to download")
        try await queue.cancel(-a)
        try await syncer.save([try streaming("c"), a], to: id)
        waiting = try await queue.waiting().map(\.song.song.title)
        XCTAssertEqual(waiting, ["Song c", "Song a"], "added again, it is wanted again")
    }

    func testRemovingAPlaylistKeepsItsSongsOnThePhone() async throws {
        let a = try here("Here")
        // One a mix found, which nothing else holds.
        let find = try store.file([remote("a")], from: LibraryStore.found)[0].id
        let id = try await made(with: [a, -find])
        try store.dropLooseFinds()
        XCTAssertEqual(try titles(id).count, 2)
        XCTAssertEqual(try store.streams().map(\.id), [-find], "it is in the library now")
        try await syncer.removePlaylist(id)
        XCTAssertEqual(try store.playlists(), [])
        XCTAssertEqual(try store.tracks().map(\.id), [a])
        XCTAssertEqual(try store.streams([find]), [])
    }

    /// "Recently added" goes by when a song came into the library, not by when a playlist was made.
    func testASongIsAsOldAsItsPlaceInTheLibrary() async throws {
        let id = try await made()
        let new = try streaming("new")
        try store.save([new], to: id, at: later)
        try store.list(Remote([RemotePlaylist(id: "p", name: "Theirs", count: 1)], isComplete: true), kind: .playlist, of: "youtubeMusic", at: Date(timeIntervalSince1970: 500))
        let theirs = try XCTUnwrap(try store.playlists().first { !$0.isOwn })
        _ = try store.fill(theirs, with: Remote([remote("old")], isComplete: true), at: Date(timeIntervalSince1970: 500))
        let old = try streaming("old")
        try store.save([old], to: id, at: later)
        let dates = Dictionary(uniqueKeysWithValues: try store.streams().map { ($0.id, $0.addedAt) })
        XCTAssertEqual(dates, [new: later, old: Date(timeIntervalSince1970: 500)])
    }

    func testItWearsTheCoverOfItsFirstSongThatHasOne() async throws {
        let plain = try here("Plain"), covered = try here("Covered", art: "abc.jpg"), streamed = try streaming("a", art: "https://example.com/a.jpg")
        let id = try await made(with: [plain])
        XCTAssertNil(try store.playlists()[0].artName)
        XCTAssertNil(try store.playlists()[0].artURL)
        try await syncer.save([covered, streamed], to: id)
        XCTAssertEqual(try store.playlists()[0].artName, "abc.jpg")
        XCTAssertNil(try store.playlists()[0].artURL)
        try await syncer.save([covered], to: id)
        XCTAssertEqual(try store.playlists()[0].artURL, "https://example.com/a.jpg")
        XCTAssertNil(try store.playlists()[0].artName)
    }

    /// "Undo last sync" puts back what the sync did, not what the listener did after it.
    func testUndoLeavesThemAlone() async throws {
        let a = try streaming("a"), b = try streaming("b")
        let before = try await made("Before", with: [a])
        try store.keepForUndo(at: later)
        try await syncer.save([b], to: before)
        let after = try store.makePlaylist("After", with: [a], at: later.addingTimeInterval(60))
        XCTAssertNil(try store.undoPoint(), "the sync changed nothing")
        try store.list(Remote([RemotePlaylist(id: "p", name: "Night Drive", count: 0)], isComplete: true), kind: .playlist, of: "spotify", at: later)
        XCTAssertEqual(try store.undo(), 1)
        XCTAssertEqual(try store.playlists().map(\.name), ["Before", "After"])
        XCTAssertEqual(try titles(before), ["Song a", "Song b"])
        XCTAssertEqual(try titles(try XCTUnwrap(after)), ["Song a"])
    }
}
