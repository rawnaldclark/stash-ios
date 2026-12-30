@testable import Stash
import StashKit
import XCTest

@MainActor
final class PlaylistOrderTests: XCTestCase {
    private struct NoSignIns: SignInStore {
        func read(_ name: String) -> Data? { nil }
        func save(_ data: Data, as name: String) {}
        func remove(_ name: String) {}
    }

    /// Songs are moved, the playlist says so, and goes back.
    func testAnOrderOfOnesOwn() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        let sync = SyncModel(folder: library.folder, accounts: Accounts(store: NoSignIns(), isFresh: false) { _, _ in fatalError("nobody signs in here") },
                             defaults: try XCTUnwrap(UserDefaults(suiteName: "order-tests")), client: { _ in nil })
        guard case .songs(let found) = try PlaylistFile.open(PretendLinks.file("songs")) else { return XCTFail() }
        _ = await sync.add(found, keeps: false)
        let list = try XCTUnwrap(sync.own.first), songs = await sync.songs(in: list.id)
        XCTAssertFalse(list.isReordered)

        var isDone = await sync.move(songs[39], in: list, before: songs[0], after: nil)
        XCTAssertTrue(isDone)
        XCTAssertTrue(sync.current(list).isReordered)
        var now = await sync.songs(in: list.id)
        XCTAssertEqual(now.prefix(2).map(\.song.title), ["Song 40", "Song 1"])

        isDone = await sync.forgetOrder(of: list)
        XCTAssertTrue(isDone)
        XCTAssertFalse(sync.current(list).isReordered)
        now = await sync.songs(in: list.id)
        XCTAssertEqual(now, songs)
    }

    func testEachPlaylistKeepsItsSort() throws {
        let name = UUID().uuidString, defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        func list(_ service: String, _ ref: String) -> Playlist { Playlist(id: 1, service: service, ref: ref, name: "", kind: .playlist, artURL: nil, count: 0, onPhone: 0, isOn: false, syncedAt: nil) }
        let one = list("spotify", "a"), two = list("own", "a")
        PlaylistSort.title.keep(for: one, in: defaults)
        XCTAssertEqual(PlaylistSort.kept(for: one, in: defaults), .title)
        XCTAssertEqual(PlaylistSort.kept(for: two, in: defaults), .listed)
        PlaylistSort.listed.keep(for: one, in: defaults)
        XCTAssertEqual(PlaylistSort.kept(for: one, in: defaults), .listed)
        XCTAssertEqual(one.itsOrder, "Use Spotify order")
        XCTAssertEqual(two.itsOrder, "Use original order")
        PlaylistSort.artist.keep(for: list("own", "album:spotify:1"), in: defaults)
        XCTAssertEqual(PlaylistSort.kept(for: list("own", "album:spotify:1"), in: defaults), .listed, "an album has only its own order")
    }
}
