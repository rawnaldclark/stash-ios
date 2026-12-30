import StashKit
import XCTest
@testable import Stash

/// "Delete & Block": the song goes, and no sync brings it back until it is unblocked.
@MainActor
final class BlockingTests: XCTestCase {
    private struct Service: MusicService {
        func profile() -> AccountProfile { AccountProfile(id: "a", name: "A") }
        func playlists() -> Remote<RemotePlaylist> { Remote([RemotePlaylist(id: "p", name: "Road", count: 3)], isComplete: true) }
        func mixes() -> Remote<RemotePlaylist> { Remote([], isComplete: true) }
        func likedSongs() -> Remote<RemoteTrack> { Remote([], isComplete: true) }
        func tracks(of playlist: String) -> Remote<RemoteTrack> {
            Remote([("1", "Flac Song", "Test Artist"), ("2", "Low Tide", "Ines Okoro"), ("3", "Salt Flats", "Halden Row")].map { RemoteTrack(id: $0.0, title: $0.1, artists: [$0.2], durationMs: 2000) }, isComplete: true)
        }
    }
    private struct SignIns: SignInStore {
        func read(_ name: String) -> Data? { nil }
        func save(_ data: Data, as name: String) {}
        func remove(_ name: String) {}
    }
    private var folder: URL!

    override func setUp() async throws { folder = .temporaryDirectory.appending(path: UUID().uuidString) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func names(_ place: String) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: place).path(percentEncoded: false)) }

    func testABlockedSongAndItsFileAreGoneAndSyncsLeaveItOut() async throws {
        let library = Library(folder: folder)
        await library.add([try XCTUnwrap(Bundle(for: Self.self).url(forResource: "tagged.flac", withExtension: nil))])
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "blocking-tests"))
        defaults.removePersistentDomain(forName: "blocking-tests")
        let accounts = Accounts(store: SignIns(), isFresh: false) { _, _ in fatalError("nobody signs in here") }
        let sync = SyncModel(folder: folder, accounts: accounts, defaults: defaults, client: { $0 == .spotify ? Service() : nil })
        sync.isOnline = { true }
        sync.start()
        await sync.finish()
        let list = try XCTUnwrap(sync.playlists.first { $0.ref == "p" })
        var songs = await sync.songs(in: list.id)
        XCTAssertEqual(songs.count, 3)
        var changes = 0
        library.message = nil
        library.onDelete = { changes += 1 }

        // A file, and a song that only streams.
        library.block([try XCTUnwrap(library.tracks.first), Track(streaming: songs[1])])
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(library.tracks.isEmpty)
        XCTAssertEqual(Set(library.blocked.map(\.title)), ["Flac Song", "Low Tide"])
        XCTAssertEqual(try names("Music"), [])
        XCTAssertEqual(try names("Covers"), [])
        XCTAssertNil(library.message)
        sync.start()
        await sync.finish()
        songs = await sync.songs(in: list.id)
        XCTAssertEqual(songs.map(\.song.title), ["Salt Flats"])
        XCTAssertEqual(Library(folder: folder).blocked, library.blocked, "still so after a restart")

        library.unblock(try XCTUnwrap(library.blocked.first { $0.title == "Low Tide" }))
        XCTAssertEqual(library.blocked.map(\.title), ["Flac Song"])
        sync.start()
        await sync.finish()
        songs = await sync.songs(in: list.id)
        XCTAssertEqual(songs.map(\.song.title), ["Low Tide", "Salt Flats"])

        // The listener's own file of it is wanted.
        await library.add([try XCTUnwrap(Bundle(for: Self.self).url(forResource: "tagged.flac", withExtension: nil))])
        XCTAssertEqual(library.tracks.map(\.title), ["Flac Song"])
        XCTAssertTrue(library.blocked.isEmpty)
    }
}
