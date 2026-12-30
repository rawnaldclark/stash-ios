@testable import Stash
import StashKit
import XCTest

@MainActor
final class LinksTests: XCTestCase {
    private struct NoSignIns: SignInStore {
        func read(_ name: String) -> Data? { nil }
        func save(_ data: Data, as name: String) {}
        func remove(_ name: String) {}
    }

    /// A link is read, brought in, kept on this phone, and known when it is pasted again.
    func testALinkBecomesAPlaylistOfOnesOwn() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        let sync = SyncModel(folder: library.folder, accounts: Accounts(store: NoSignIns(), isFresh: false) { _, _ in fatalError("nobody signs in here") },
                             defaults: try XCTUnwrap(UserDefaults(suiteName: "links-tests")), client: { _ in nil })
        let links = try XCTUnwrap(DebugLaunch.links()), link = try XCTUnwrap(MusicLink.find(in: "Listen https://open.spotify.com/playlist/0000000000000000000000?si=1"))
        let found = try await links.read(link)
        XCTAssertEqual(found.songs.count, 14)
        var before = await sync.playlist(of: found)
        XCTAssertNil(before)

        var added = await sync.add(found, keeps: true)
        XCTAssertEqual(added?.songs, 14)
        before = await sync.playlist(of: found)
        let playlist = try XCTUnwrap(before)
        XCTAssertEqual(playlist.id, added?.playlist)
        XCTAssertTrue(playlist.isOwn)
        XCTAssertTrue(playlist.isOn, "Download was on")
        XCTAssertEqual(playlist.name, "Songs for the drive home")
        XCTAssertEqual(sync.own, [playlist])

        added = await sync.add(found, keeps: false)
        XCTAssertEqual(added?.songs, 0)
        XCTAssertEqual(sync.own.map(\.isOn), [true], "it goes on being kept")
    }

    /// Saved from its page an album stands among the albums, and not among the playlists.
    func testAnAlbumIsSavedFromItsPageAndTakenOutAgain() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        let sync = SyncModel(folder: library.folder, accounts: Accounts(store: NoSignIns(), isFresh: false) { _, _ in fatalError("nobody signs in here") },
                             defaults: try XCTUnwrap(UserDefaults(suiteName: "links-tests")), client: { _ in nil })
        let songs = ["Reckoner", "Nude"].map { RemoteTrack(id: "video" + $0, title: $0, artists: ["Radiohead"], album: "In Rainbows", durationMs: 290_000) }
        let page = AlbumPage(album: FoundAlbum(id: "MPREb_rainbows", title: "In Rainbows", artist: "Radiohead"), songs: songs)
        XCTAssertNil(SavedAlbum.saved(page, in: sync.albums))
        let added = await sync.add(page.link, keeps: false)
        XCTAssertEqual(added?.songs, 2)
        let saved = try XCTUnwrap(SavedAlbum.saved(page, in: sync.albums))
        XCTAssertEqual(saved.artist, "Radiohead")
        XCTAssertEqual(saved.playlist.isOn, false, "nothing is downloaded by that")
        XCTAssertEqual(sync.shown, [])
        XCTAssertEqual(SavedAlbum.cards(sync.albums, isOnline: true).map(\.playlist.name), ["In Rainbows"])
        let gone = await sync.forget(saved)
        XCTAssertTrue(gone)
        XCTAssertEqual(sync.albums, [])
        XCTAssertEqual(sync.own, [])
    }

    func testAPrivatePlaylistSaysSo() async throws {
        let links = try XCTUnwrap(DebugLaunch.links())
        do {
            _ = try await links.read(.spotify(.playlist, "B000000000000000000000"))
            XCTFail("it can't be read")
        } catch let trouble as LinkTrouble { XCTAssertEqual(trouble, .isPrivate) }
    }
}
