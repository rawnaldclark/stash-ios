import XCTest
@testable import StashKit

/// Services' songs without a file, as the lists, the queue and the likes have them.
final class StreamSongsTests: XCTestCase {
    private var path: String!
    private var store: LibraryStore!
    private var queue: DownloadQueue!

    override func setUpWithError() throws {
        path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        store = try LibraryStore(path: path)
        queue = try DownloadQueue(path: path)
    }

    private func song(_ id: String, added: Date? = nil) -> RemoteTrack {
        RemoteTrack(id: id, title: "Song \(id)", artists: ["Marlow Vane", "Ines Okoro"], album: "Switchboard", artURL: "https://i.invalid/\(id)", durationMs: 200_000, addedAt: added)
    }

    private struct Service: MusicService {
        var lists: [String: [RemoteTrack]]
        func profile() async throws -> AccountProfile { AccountProfile(id: "x", name: "X") }
        func playlists() async throws -> Remote<RemotePlaylist> { Remote(lists.keys.sorted().map { RemotePlaylist(id: $0, name: $0, artURL: nil, count: 2) }, isComplete: true) }
        func mixes() async throws -> Remote<RemotePlaylist> { Remote([], isComplete: true) }
        func likedSongs() async throws -> Remote<RemoteTrack> { Remote([], isComplete: true) }
        func tracks(of playlist: String) async throws -> Remote<RemoteTrack> { Remote(lists[playlist] ?? [], isComplete: true) }
    }

    func testEveryPlaylistIsReadForAListenerWhoStreams() async throws {
        let syncer = try Syncer(path: path), day = Date(timeIntervalSince1970: 1_700_000_000)
        let service = Service(lists: ["a": [song("1", added: day), song("2")], "b": [song("2"), song("3")]])
        _ = try await syncer.sync(service, named: "spotify")
        var streams = try await syncer.streams()
        XCTAssertEqual(streams, [], "nothing was picked: only the names are known")
        _ = try await syncer.readNew(service, named: "spotify", all: true)
        streams = try await syncer.streams()
        XCTAssertEqual(Set(streams.map(\.title)), ["Song 1", "Song 2", "Song 3"], "each once")
        let one = try XCTUnwrap(streams.first { $0.title == "Song 1" })
        XCTAssertEqual(one.artist, "Marlow Vane, Ines Okoro")
        XCTAssertEqual(one.addedAt, day)
        XCTAssertLessThan(one.id, 0)
        XCTAssertFalse(one.isHere)
        XCTAssertEqual(one.asked?.song.artists, ["Marlow Vane", "Ines Okoro"])
        XCTAssertEqual(one.asked?.song.id, "1")
        XCTAssertGreaterThan(try XCTUnwrap(streams.first { $0.title == "Song 2" }).addedAt.timeIntervalSinceNow, -60, "since its playlist came in")
        let count = try await queue.counts().waiting
        XCTAssertEqual(count, 0, "nothing is downloaded that wasn't picked")
    }

    func testOnePlaylistIsReadWhenItIsOpened() async throws {
        let syncer = try Syncer(path: path), service = Service(lists: ["a": [song("1")], "b": [song("2")]])
        _ = try await syncer.sync(service, named: "spotify")
        let b = try XCTUnwrap(store.playlists().first { $0.name == "b" })
        _ = try await syncer.readNew(service, named: "spotify", only: b.id)
        let read = try await syncer.streams()
        XCTAssertEqual(read.map(\.title), ["Song 2"])
    }

    func testALikeAndThePlaysGoWithTheSongWhereverItsSoundIs() async throws {
        let filed = try store.file([song("1"), song("2")], from: "youtubeMusic"), id = filed[0].id, day = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(try store.streams([id, filed[1].id]).count, 2)
        XCTAssertEqual(try store.streams(), [], "a song that was only looked up isn't in the library")
        try store.setLiked(song: id, at: day)
        try store.countPlay(song: id)
        try store.countPlay(song: id)
        var streamed = try XCTUnwrap(store.streams().first)
        XCTAssertEqual(streamed.likedAt, day)
        XCTAssertEqual(streamed.playCount, 2)

        // It comes to the phone.
        try await queue.want([id])
        let next = try await queue.next()
        XCTAssertEqual(next?.id, id)
        let finished = try await queue.finish(id, with: Track(title: "Song 1", artist: "Marlow Vane", durationMs: 200_000, fileName: "1.m4a", format: "AAC"))
        let here = try XCTUnwrap(finished)
        XCTAssertEqual(here.likedAt, day)
        XCTAssertEqual(here.playCount, 2)
        XCTAssertEqual(try store.tracks().first?.likedAt, day)
        XCTAssertEqual(try store.tracks().first?.playCount, 2)
        XCTAssertEqual(try store.streams(), [])
        XCTAssertEqual(try store.files(of: [id, filed[1].id]), [id: here.id])
        XCTAssertEqual(try store.file([song("1")], from: "youtubeMusic").first?.trackID, here.id)

        // And leaves it again.
        try store.countPlay(here.id)
        try store.remove(here.id)
        streamed = try XCTUnwrap(store.streams().first)
        XCTAssertEqual(streamed.likedAt, day)
        XCTAssertEqual(streamed.playCount, 3)
        try store.setLiked(song: id, at: nil)
        XCTAssertEqual(try store.streams(), [])
    }

    func testTheQueueComesBackWithSongsThatStream() throws {
        let filed = try store.file([song("1"), song("2")], from: "spotify"), streams = try store.streams(filed.map(\.id)).sorted { $0.title < $1.title }
        let own = try store.add(Track(title: "Own", artist: "Me", durationMs: 1000, fileName: "own.mp3", format: "MP3"))
        var queue = PlayQueue(), rng = SystemRandomNumberGenerator()
        queue.play([streams[0], own, streams[1]], from: 2, using: &rng)
        let saved = queue.saved
        XCTAssertEqual(Set(saved.streams), Set(filed.map(\.id)))
        // One of them has come to the phone meanwhile.
        let file = try store.add(Track(title: "Song 2", artist: "Marlow Vane", durationMs: 1000, fileName: "2.flac", format: "FLAC"))
        let back = try XCTUnwrap(PlayQueue.restored(saved, from: [own, file, streams[0]], files: [filed[1].id: file.id]))
        XCTAssertTrue(back.keptSong)
        XCTAssertEqual(back.queue.entries.map(\.track.id), [streams[0].id, own.id, file.id])
        XCTAssertEqual(back.queue.current?.track, file)
        var now = queue
        now.replace(streams[1].id, with: file)
        XCTAssertEqual(now.current?.track, file)
        XCTAssertEqual(now.current?.id, queue.current?.id)
    }
}
