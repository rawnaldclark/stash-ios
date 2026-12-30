@testable import Stash
import StashKit
import XCTest

@MainActor
final class PlaylistFilesTests: XCTestCase {
    private struct NoSignIns: SignInStore {
        func read(_ name: String) -> Data? { nil }
        func save(_ data: Data, as name: String) {}
        func remove(_ name: String) {}
    }

    /// A file is read, brought in, known when it is picked again, and goes out again as text.
    func testAFileBecomesAPlaylistAndGoesOutAgain() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        let sync = SyncModel(folder: library.folder, accounts: Accounts(store: NoSignIns(), isFresh: false) { _, _ in fatalError("nobody signs in here") },
                             defaults: try XCTUnwrap(UserDefaults(suiteName: "files-tests")), client: { _ in nil })
        let file = PretendLinks.file("songs")
        guard case .songs(let found) = try file.lent({ try PlaylistFile.open($0) }) else { return XCTFail("it names its songs") }
        XCTAssertEqual(found.name, "Road trip")
        XCTAssertEqual(found.songs.count, 40)
        XCTAssertEqual(found.songs.first?.durationMs, 150_000)

        let added = await sync.add(found, keeps: false)
        XCTAssertEqual(added?.songs, 40)
        let again = await sync.add(found, keeps: false)
        XCTAssertEqual(again?.playlist, added?.playlist)
        XCTAssertEqual(again?.songs, 0)
        XCTAssertEqual(sync.own.map(\.name), ["Road trip"])

        let songs = await sync.songs(in: try XCTUnwrap(added).playlist), text = TextFile(PlaylistExport.of(songs.map { Track(streaming: $0) }))
        XCTAssertEqual(text.text.split(separator: "\n").count, 40)
        XCTAssertTrue(text.text.hasPrefix("\(PretendRadio.artists[0]) - Song 1\n"))
    }

    func testAFileThatIsGone() {
        XCTAssertThrowsError(try URL.temporaryDirectory.appending(path: "\(UUID().uuidString).csv").lent { try PlaylistFile.open($0) })
    }
}
