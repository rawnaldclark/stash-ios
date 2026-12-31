import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StashKit

final class SavedAlbumsTests: XCTestCase {
    private func recorded(_ name: String) throws -> JSON {
        try XCTUnwrap(JSON(Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")))))
    }

    func testSpotifysAnswers() throws {
        let page = try XCTUnwrap(SpotifyClient.albumsPage(try recorded("spotify-saved-albums")))
        XCTAssertEqual(page.items.map(\.id), ["FakeAlb1xxxxxxxxxxxxxx", "FakeAlb2xxxxxxxxxxxxxx", "FakeAlb3xxxxxxxxxxxxxx"].map { "album:spotify:" + $0 })
        XCTAssertEqual(page.items[0], RemotePlaylist(id: "album:spotify:FakeAlb1xxxxxxxxxxxxxx", name: "Album 1", artURL: "https://i.scdn.co/fake/url3", revision: "2001-02-27T12:00:00Z"))
        XCTAssertEqual([page.raw, page.total], [3, 3])
        XCTAssertFalse(page.isDamaged || page.isUnsure)
        let songs = try XCTUnwrap(SpotifyClient.albumTracks(try recorded("spotify-album")))
        XCTAssertEqual(songs.items.map(\.title), ["Track 1", "Track 2", "Track 3"])
        XCTAssertEqual(songs.items[0], RemoteTrack(id: "FakeTra1xxxxxxxxxxxxxx", title: "Track 1", artists: ["Artist 1"], album: "Album 1", artURL: "https://i.scdn.co/fake/url3", durationMs: 181_000, explicit: false))
        XCTAssertFalse(songs.isDamaged)
        XCTAssertNil(SpotifyClient.albumTracks(.object(["data": .object([:])])))
    }

    // MARK: In the library

    /// Answers as the test says, and tells what was read.
    private actor Service: MusicService {
        var saved: [(id: String, songs: [String])] = []
        private(set) var read: [String] = []
        func set(_ albums: [(String, [String])]) { saved = albums.map { (id: $0.0, songs: $0.1) } }
        func clear() { read = [] }
        func profile() -> AccountProfile { AccountProfile(id: "a", name: "A") }
        func playlists() -> Remote<RemotePlaylist> { Remote([RemotePlaylist(id: "p", name: "P", revision: "1")], isComplete: true) }
        func mixes() -> Remote<RemotePlaylist> { Remote([], isComplete: true) }
        func likedSongs() -> Remote<RemoteTrack> { Remote([], isComplete: true) }
        func albums() -> Remote<RemotePlaylist> { Remote(saved.map { RemotePlaylist(id: "album:spotify:" + $0.id, name: $0.id, revision: "saved") }, isComplete: true) }
        func tracks(of playlist: String) -> Remote<RemoteTrack> {
            read.append(playlist)
            let songs = saved.first { "album:spotify:" + $0.id == playlist }?.songs ?? []
            return Remote(songs.map { RemoteTrack(id: $0, title: $0, artists: ["Ann", "Guest"], album: playlist, durationMs: 200_000) }, isComplete: true, revision: playlist == "p" ? "1" : nil)
        }
    }

    func testASyncBringsThemAndReadsEachOnce() async throws {
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db", syncer = try Syncer(path: path), service = Service()
        await service.set([("First", ["One", "Two"]), ("Second", ["Three"])])
        // Offline nothing is read but what is kept.
        _ = try await syncer.sync(service, named: "spotify")
        var read = await service.read
        XCTAssertEqual(read, [])
        var albums = try await syncer.savedAlbums()
        XCTAssertEqual(albums.map(\.playlist.name), ["First", "Second"])
        XCTAssertEqual(SavedAlbum.cards(albums, isOnline: true), [], "not without their songs")
        // Online they all are, after the playlists.
        let report = try await syncer.sync(service, named: "spotify", all: true)
        read = await service.read
        XCTAssertEqual(read, ["liked", "p", "album:spotify:First", "album:spotify:Second"].filter { $0 != "liked" })
        XCTAssertEqual(report.newSongs, 0, "songs of saved albums aren't news")
        XCTAssertEqual(report.playlists, 1)
        albums = try await syncer.savedAlbums()
        XCTAssertEqual(albums.map(\.artist), ["Ann", "Ann"])
        XCTAssertEqual(albums.map(\.songs.count), [2, 1])
        XCTAssertEqual(SavedAlbum.cards(albums, isOnline: true).map(\.playlist.name), ["First", "Second"])
        XCTAssertEqual(SavedAlbum.cards(albums, isOnline: false), [], "none of them is on the phone")
        await service.clear()
        _ = try await syncer.sync(service, named: "spotify", all: true)
        read = await service.read
        XCTAssertEqual(read, [], "nothing has changed")
        // No longer saved there; and one that the listener took out stays out.
        await service.set([("Second", ["Three"])])
        _ = try await syncer.sync(service, named: "spotify", all: true)
        albums = try await syncer.savedAlbums()
        XCTAssertEqual(albums.map(\.playlist.name), ["Second"])
        try await syncer.forget(albums.map(\.playlist))
        _ = try await syncer.sync(service, named: "spotify", all: true)
        albums = try await syncer.savedAlbums()
        XCTAssertEqual(albums, [])
    }

    func testOneCardForAllCopies() throws {
        let store = try LibraryStore(path: NSTemporaryDirectory() + "stash-\(UUID().uuidString).db")
        func page(_ id: String, _ title: String, _ artist: String, _ songs: [String], explicit: Bool? = nil) -> AlbumPage {
            AlbumPage(album: FoundAlbum(id: id, title: title, artist: artist), songs: songs.map { RemoteTrack(id: id + $0, title: $0, artists: [artist], album: title, durationMs: 200_000, explicit: explicit) })
        }
        let blue = page("MPREb_blue", "Weezer", "Weezer", ["Undone", "Buddy Holly", "Say It Ain't So"]), green = page("MPREb_green", "Weezer", "Weezer", ["Photograph", "Island in the Sun"])
        XCTAssertNil(SavedAlbum.saved(blue, in: try store.savedAlbums()))
        _ = try store.add(blue.link, at: Date())
        _ = try store.add(green.link, at: Date())
        // YouTube Music's own list has the first one too.
        try store.list(Remote([RemotePlaylist(id: "MPREb_blue", name: "Weezer (Blue Album)")], isComplete: true), kind: .album, of: "youtubeMusic", at: Date())
        let all = try store.savedAlbums(), cards = SavedAlbum.cards(all, isOnline: true)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(cards.map(\.songs.count).sorted(), [2, 3], "two albums share a name, and one is saved twice")
        XCTAssertEqual(cards.map(\.copies.count).sorted(), [1, 2])
        XCTAssertEqual(SavedAlbum.saved(blue, in: all)?.playlist.albumKey, "youtube:MPREb_blue")
        // Another edition of the same songs is the same album, by name and songs.
        XCTAssertEqual(SavedAlbum.saved(page("MPREb_other", "Weezer", "Weezer", ["Photograph", "Island In The Sun", "Hash Pipe"]), in: all)?.songs.count, 2)
        XCTAssertNil(SavedAlbum.saved(page("MPREb_red", "Weezer", "Weezer", ["Pork and Beans"]), in: all))
        // The explicit edition is the one to show.
        _ = try store.add(page("MPREb_e", "Weezer", "Weezer", ["Photograph", "Island in the Sun"], explicit: true).link, at: Date())
        try store.forget(cards.flatMap(\.copies))
        XCTAssertEqual(try store.savedAlbums(), [])
        XCTAssertEqual(try store.playlists().filter(\.isAlbum), [])
    }
}
