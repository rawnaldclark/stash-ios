import XCTest
@testable import StashKit

/// What becomes of songs that a playlist no longer has on its service, and of their downloads.
final class LeavingTests: XCTestCase {
    private var path = ""
    private var store: LibraryStore!
    private var syncer: Syncer!

    override func setUpWithError() throws {
        path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        store = try LibraryStore(path: path)
        syncer = try Syncer(path: path)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: path) }

    private func song(_ id: String) -> RemoteTrack { RemoteTrack(id: id, title: id, artists: ["A"], album: "Al", durationMs: 5) }
    private func whole(_ ids: String, _ revision: String? = nil) -> Remote<RemoteTrack> { Remote(ids.map { song(String($0)) }, isComplete: true, revision: revision) }
    private func playlist(_ ref: String) throws -> Playlist { try XCTUnwrap(store.playlists().first { $0.ref == ref }, ref) }
    private func has(_ ref: String) throws -> String { try store.songs(in: playlist(ref).id).map(\.song.id).joined() }
    private func file(_ name: String) -> Track { Track(id: 0, title: name, artist: "A", album: "Al", durationMs: 5, fileName: name + ".m4a", artName: nil, format: "m4a", addedAt: Date(), likedAt: nil, playCount: 0) }
    /// Downloads the song [ref].
    @discardableResult
    private func download(_ ref: String) throws -> Int64 {
        let id = try XCTUnwrap(store.db.query("SELECT id FROM songs WHERE ref = ?", [.text(ref)]) { $0.int(0) }.first)
        return try XCTUnwrap(store.finish(id, with: file(ref), at: Date())).id
    }

    func testASongThatStaysKeepsItsPlace() {
        func kept(_ read: [Int64], _ before: [Int64]) -> [Int64] { LibraryStore.merged(read, keeping: before) }
        XCTAssertEqual(kept([1, 2, 3], [1, 2, 3]), [1, 2, 3])
        // Behind the one it stood behind, however the others moved.
        XCTAssertEqual(kept([4, 3, 1], [1, 2, 3, 4]), [4, 3, 1, 2])
        // New ones come at the end of a playlist, and on top of Liked Songs.
        XCTAssertEqual(kept([1, 5], [1, 2, 3]), [1, 2, 3, 5])
        XCTAssertEqual(kept([9, 8, 3], [1, 2, 3]), [9, 8, 1, 2, 3])
        // Emptied, or filled with others.
        XCTAssertEqual(kept([], [1, 2]), [1, 2])
        XCTAssertEqual(kept([7], [1, 2]), [7, 1, 2])
        // A song that is in the playlist twice brings those behind it once.
        XCTAssertEqual(kept([1, 1], [1, 2]), [1, 2, 1])
    }

    func testAccumulateKeepsAndRefreshLetsGo() async throws {
        let service = FakeService([RemotePlaylist(id: "p", name: "Mine", revision: "1")])
        let first = whole("abc", "1"), likes = whole("xy"), week = whole("qr")
        await service.set {
            $0.songs = ["p": first, "m": week]
            $0.liked = likes
            $0.mixed = Remote([RemotePlaylist(id: "m", name: "Daily Mix 1", isMix: true)], isComplete: true)
        }
        try await syncer.sync(service, named: "spotify", all: true, mode: .accumulate)
        let second = whole("cad", "2"), fewer = whole("zy"), next = whole("st")
        await service.set {
            $0.lists = Remote([RemotePlaylist(id: "p", name: "Mine", revision: "2")], isComplete: true)
            $0.songs = ["p": second, "m": next]
            $0.liked = fewer
        }
        let report = try await syncer.sync(service, named: "spotify", all: true, mode: .accumulate)
        XCTAssertEqual(try has("p"), "cabd")
        XCTAssertEqual(try has("liked"), "zxy")
        // A mix has its own switch, which is off.
        XCTAssertEqual(try has("m"), "st")
        XCTAssertEqual(report.newSongs, 4)
        // The same again changes nothing.
        try await syncer.sync(service, named: "spotify", all: true, mode: .accumulate)
        XCTAssertEqual(try has("p"), "cabd")
        // Switched to Refresh: the playlist hasn't changed, and is read all the same.
        try await syncer.readAgain("spotify")
        try await syncer.sync(service, named: "spotify", all: true, mode: .refresh)
        XCTAssertEqual(try has("p"), "cad")
        XCTAssertEqual(try has("liked"), "zy")
    }

    func testAReadThatIsNotWholeTakesNothingAway() async throws {
        let service = FakeService([RemotePlaylist(id: "p", name: "Mine")])
        let first = whole("abc"), part = Remote([song("a")], isComplete: false)
        await service.set { $0.songs = ["p": first] }
        try await syncer.sync(service, named: "spotify", all: true)
        await service.set { $0.songs = ["p": part] }
        try await syncer.sync(service, named: "spotify", all: true, mode: .refresh)
        XCTAssertEqual(try has("p"), "abc")
    }

    func testOnlyDownloadsThatNothingHoldsGo() async throws {
        let service = FakeService([RemotePlaylist(id: "p", name: "Mine"), RemotePlaylist(id: "q", name: "Off")])
        let first = whole("abcdefg"), other = whole("b")
        await service.set { $0.songs = ["p": first, "q": other] }
        try await syncer.sync(service, named: "spotify", all: true)
        var files: [String: Int64] = [:]
        for ref in "abcdefg" { files[String(ref)] = try download(String(ref)) }
        XCTAssertEqual(try store.clearLeft(), [])
        // d is liked, e is in a playlist of the listener's own, f plays now, g is a file they had already.
        try store.setLiked(XCTUnwrap(files["d"]), at: Date())
        XCTAssertNotNil(try store.makePlaylist("Own", with: [XCTUnwrap(files["e"])], at: Date()))
        try store.db.run("UPDATE songs SET downloaded_at = NULL WHERE ref = 'g'")
        let fewer = whole("a")
        await service.set { $0.songs = ["p": fewer, "q": other] }
        try await syncer.sync(service, named: "spotify", all: true)
        let gone = try store.clearLeft(sparing: [XCTUnwrap(files["f"])])
        XCTAssertEqual(gone.map(\.title), ["c"])
        XCTAssertEqual(try store.everyTrack().map(\.title).sorted(), ["a", "b", "d", "e", "f", "g"])
        // Back in the playlist, it is waited for again.
        let back = whole("ac")
        await service.set { $0.songs = ["p": back, "q": other] }
        try await syncer.sync(service, named: "spotify", all: true)
        try store.setOn(playlist("p").id, true)
        XCTAssertEqual(try store.waiting(limit: 9).map(\.song.song.id), ["c"])
    }
}
