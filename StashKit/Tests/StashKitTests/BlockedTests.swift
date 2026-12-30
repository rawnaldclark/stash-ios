import XCTest
@testable import StashKit

/// Blocked songs: from Android's BlocklistGuardTest and DiffWorkerBlocklistTest, as far as the iPhone's library has the same.
final class BlockedTests: XCTestCase {
    private var path = ""
    private var store: LibraryStore!
    private let day = Date(timeIntervalSince1970: 1_798_000_000)

    override func setUpWithError() throws {
        path = NSTemporaryDirectory() + UUID().uuidString + ".db"
        store = try LibraryStore(path: path)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: path) }

    private func remote(_ id: String, _ title: String, _ by: String = "Marlow Vane") -> RemoteTrack { RemoteTrack(id: id, title: title, artists: [by], album: "Album", durationMs: 200_000) }
    /// A playlist of Spotify's as a sync leaves it, picked.
    @discardableResult
    private func sync(_ songs: [RemoteTrack], _ ref: String = "p") throws -> Playlist {
        _ = try store.list(Remote([RemotePlaylist(id: ref, name: ref, count: songs.count)], isComplete: false), kind: .playlist, of: "spotify", at: day)
        let list = try XCTUnwrap(try store.playlists().first { $0.ref == ref })
        try store.setOn(list.id, true)
        try store.fill(list, with: Remote(songs, isComplete: true, revision: "r"), at: day)
        return try XCTUnwrap(try store.playlists().first { $0.ref == ref })
    }
    private func titles(_ list: Int64) throws -> [String] { try store.songs(in: list).map(\.song.title) }
    private func revision(_ list: Int64) throws -> String? { try store.db.query("SELECT revision FROM playlists WHERE id = \(list)") { $0.text(0) }.first ?? nil }
    private func waiting() throws -> [String] { try store.waiting(limit: 50).map(\.song.song.title) }
    private func add(_ title: String, _ by: String = "Marlow Vane") throws -> Track { try store.add(Track(title: title, artist: by, durationMs: 200_000, fileName: "\(title).flac", addedAt: day)) }

    func testABlockedSongLeavesTheLibraryAndEverySync() throws {
        let songs = [remote("1", "Glass Hours"), remote("2", "Paper Lanterns")], list = try sync(songs)
        let one = try XCTUnwrap(try store.finish(store.songs(in: list.id)[0].id, with: Track(title: "Glass Hours", artist: "Marlow Vane", durationMs: 200_000, fileName: "one.flac"), at: day))
        try store.setLiked(one.id, at: day)
        let mine = try XCTUnwrap(try store.makePlaylist("Mine", with: [one.id, -store.songs(in: list.id)[1].id], at: day))

        try store.block([one], at: day)
        XCTAssertEqual(try store.blocked(), [BlockedSong(id: SongWords.key("Marlow Vane", "Glass Hours"), title: "Glass Hours", artist: "Marlow Vane", at: day)])
        XCTAssertTrue(try store.tracks().isEmpty)
        XCTAssertEqual(try store.streams().map(\.title), ["Paper Lanterns"])
        XCTAssertEqual(try titles(list.id), ["Paper Lanterns"])
        XCTAssertEqual(try titles(mine), ["Paper Lanterns"], "Delete takes it out of the listener's own too")
        XCTAssertTrue(try store.likedOnServices().isEmpty)
        XCTAssertEqual(try waiting(), ["Paper Lanterns"])
        XCTAssertNil(try revision(list.id), "the next sync reads it in full")

        try sync(songs)
        XCTAssertEqual(try titles(list.id), ["Paper Lanterns"])
        XCTAssertEqual(try waiting(), ["Paper Lanterns"])
    }

    func testItIsTheSongAndNotOneServicesCopyOfIt() throws {
        let list = try sync([remote("1", "Glass Hours"), remote("2", "Paper Lanterns")])
        try store.block([Track(streaming: store.songs(in: list.id)[0])], at: day)
        try sync([remote("9", "Glass Hours (Remastered 2011)"), remote("8", "Glass Hours (Live)"), remote("7", "Glass Hours", "Someone Else"), remote("6", "Glass Houses")], "q")
        XCTAssertEqual(try titles(XCTUnwrap(store.playlists().first { $0.ref == "q" }).id), ["Glass Hours", "Glass Houses"])
        XCTAssertEqual(try store.streams().map(\.artist).sorted(), ["Marlow Vane", "Marlow Vane", "Someone Else"])
    }

    func testAVersionTheListenerHoldsStaysOnThePhoneAndIsHidden() throws {
        let live = try add("Glass Hours (Live)"), studio = try add("Glass Hours")
        let mine = try XCTUnwrap(try store.makePlaylist("Mine", with: [live.id, studio.id], at: day))
        try store.setLiked(live.id, at: day)
        try store.block([studio], at: day)
        XCTAssertTrue(try store.tracks().isEmpty)
        XCTAssertTrue(try titles(mine).isEmpty)
        XCTAssertEqual(try store.everyTrack().map(\.fileName), ["Glass Hours (Live).flac"])

        try store.unblock(try XCTUnwrap(try store.blocked().first))
        XCTAssertEqual(try store.tracks().map(\.title), ["Glass Hours (Live)"])
        XCTAssertNotNil(try store.tracks().first?.likedAt)
        XCTAssertEqual(try titles(mine), ["Glass Hours (Live)"])
    }

    func testUnblockingLetsTheNextSyncBringItAgain() throws {
        let songs = [remote("1", "Glass Hours"), remote("2", "Paper Lanterns")], list = try sync(songs)
        try store.block([Track(streaming: store.songs(in: list.id)[0])], at: day)
        try sync(songs)
        try store.unblock(try XCTUnwrap(try store.blocked().first))
        XCTAssertTrue(try store.blocked().isEmpty)
        XCTAssertNil(try revision(list.id))
        try sync(songs)
        XCTAssertEqual(try titles(list.id), ["Glass Hours", "Paper Lanterns"])
        XCTAssertEqual(try waiting(), ["Glass Hours", "Paper Lanterns"], "and it is downloaded again")
    }

    func testNothingAddsABlockedSong() throws {
        let list = try sync([remote("1", "Glass Hours"), remote("2", "Paper Lanterns")]), songs = try store.songs(in: list.id)
        let mine = try XCTUnwrap(try store.makePlaylist("Mine", with: [-songs[1].id], at: day))
        try store.block([Track(streaming: songs[0])], at: day)

        XCTAssertEqual(try store.pick([remote("v1", "Glass Hours"), remote("v2", "Small Fires")], at: day), 1)
        XCTAssertEqual(try waiting(), ["Paper Lanterns", "Small Fires"])
        try store.save([-songs[0].id], to: mine, at: day)
        XCTAssertEqual(try titles(mine), ["Paper Lanterns"])
        // One that was on its way when it was blocked.
        XCTAssertNil(try store.finish(songs[0].id, with: Track(title: "Glass Hours", artist: "Marlow Vane", durationMs: 200_000, fileName: "late.flac"), at: day))
        XCTAssertEqual(try store.blocked().count, 1)
        // A file of the listener's own is another matter.
        _ = try add("Glass Hours")
        XCTAssertEqual(try store.tracks().map(\.title), ["Glass Hours"])
        XCTAssertTrue(try store.blocked().isEmpty)
    }

    func testANameThatSaysNothingBlocksNothingElse() throws {
        let list = try sync([RemoteTrack(id: "1", title: "", artists: [""]), RemoteTrack(id: "2", title: "", artists: [""])])
        try store.block([Track(streaming: store.songs(in: list.id)[0])], at: day)
        XCTAssertTrue(try store.blocked().isEmpty)
        XCTAssertEqual(try store.songs(in: list.id).count, 1)
    }

    func testAnUndoDoesNotBringItBack() throws {
        let list = try sync([remote("1", "Glass Hours"), remote("2", "Paper Lanterns")]), songs = try store.songs(in: list.id)
        try store.db.run("INSERT INTO undo_songs (playlist_id, position, song_id) VALUES (?, 0, ?), (?, 1, ?)", [.int(list.id), .int(songs[0].id), .int(list.id), .int(songs[1].id)])
        try store.block([Track(streaming: songs[0])], at: day)
        XCTAssertEqual(try store.db.query("SELECT song_id FROM undo_songs") { $0.int(0) }, [songs[1].id])
    }

    func testABackupCarriesThemAndAMergeKeepsWhatIsHere() throws {
        let otherPath = NSTemporaryDirectory() + UUID().uuidString + ".db"
        defer { try? FileManager.default.removeItem(atPath: otherPath) }
        let other = try LibraryStore(path: otherPath)
        _ = try other.list(Remote([RemotePlaylist(id: "p", name: "p", count: 3)], isComplete: true), kind: .playlist, of: "spotify", at: day)
        let list = try other.playlists()[0]
        try other.fill(list, with: Remote([remote("1", "Glass Hours"), remote("2", "Paper Lanterns"), remote("3", "Small Fires"), remote("4", "Low Tide")], isComplete: true), at: day)
        try other.setOn(list.id, true)
        let theirs = try other.songs(in: list.id)
        try other.block([Track(streaming: theirs[1]), Track(streaming: theirs[2])], at: day)

        // Here: "Glass Hours" is blocked, and "Small Fires" is in the library.
        let gone = try add("Glass Hours")
        try store.block([gone], at: day)
        _ = try add("Small Fires")
        _ = try store.bring(from: other, replacing: false)
        XCTAssertEqual(Set(try store.blocked().map(\.title)), ["Glass Hours", "Paper Lanterns"])
        XCTAssertEqual(try store.tracks().map(\.title), ["Small Fires"])
        XCTAssertEqual(try titles(XCTUnwrap(store.playlists().first).id), ["Low Tide"])

        _ = try store.bring(from: other, replacing: true)
        XCTAssertEqual(Set(try store.blocked().map(\.title)), ["Paper Lanterns", "Small Fires"])
        XCTAssertEqual(Set(try titles(XCTUnwrap(store.playlists().first).id)), ["Glass Hours", "Low Tide"])
        XCTAssertTrue(try store.tracks().isEmpty, "its file stays on the phone, and shows again once it is unblocked")
        XCTAssertEqual(try store.everyTrack().count, 1)
    }

    func testMixesLeaveItOut() throws {
        let mix = try store.addMix(MixForm(), at: day)
        try store.block([Track(streaming: SyncedSong(id: 77, service: "spotify", song: remote("1", "Glass Hours"), trackID: nil))], at: day)
        XCTAssertEqual(try store.add([.init(artist: "Marlow Vane", title: "Glass Hours"), .init(artist: "Marlow Vane", title: "Low Tide")], to: mix, aDay: 5, at: day), 1)
        XCTAssertEqual(try store.streams(store.finds(of: mix).map { -$0 }).map(\.title), ["Low Tide"])
    }
}
