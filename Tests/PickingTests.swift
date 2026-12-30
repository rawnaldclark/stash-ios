import StashKit
import SwiftUI
import XCTest
@testable import Stash

/// Picking several songs at once.
@MainActor
final class PickingTests: XCTestCase {
    private func song(_ id: Int64) -> Track { Track(id: id, title: "\(id)", artist: "Ann", durationMs: 1000, fileName: "\(id).flac") }

    func testPickingBeginsAndEndsWithTheSongs() {
        let picking = Picking(), songs = (1...4).map { song($0) }
        XCTAssertFalse(picking.isOn)
        picking.toggle(songs[1])
        picking.toggle(songs[3])
        XCTAssertTrue(picking.isOn)
        XCTAssertTrue(picking.has(songs[1]))
        XCTAssertFalse(picking.has(songs[0]))
        picking.toggle(songs[1])
        picking.toggle(songs[3])
        XCTAssertFalse(picking.isOn, "none left: it is over")
        picking.toggle(songs[0])
        picking.all(of: songs)
        XCTAssertEqual(picking.ids, [1, 2, 3, 4])
        picking.keep(Array(songs.prefix(2)))
        XCTAssertEqual(picking.ids, [1, 2], "what has left the list isn't picked")
        picking.all(of: songs)
        picking.all(of: songs)
        XCTAssertFalse(picking.isOn, "Select all again takes them all back")
        picking.keep([])
        XCTAssertFalse(picking.isOn)
    }

    func testSeveralSongsGoToAPlaylistInTheirOrder() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = Library(folder: folder)
        await library.add(try ["tagged.flac", "tagged.mp3", "tagged.m4a"].map { try XCTUnwrap(Bundle(for: Self.self).url(forResource: $0, withExtension: nil), $0) })
        let sync = SyncModel(folder: folder, accounts: Accounts(store: NoSignIns(), isFresh: false) { _, _ in fatalError("nobody signs in here") },
                             defaults: try XCTUnwrap(UserDefaults(suiteName: "picking-tests")), client: { _ in nil })
        let songs = library.tracks.sorted { $0.title < $1.title }
        XCTAssertEqual(songs.count, 3)
        let made = await sync.make("Late", with: [songs[2]])
        let playlist = try XCTUnwrap(made)
        let isSaved = await sync.save(Array(songs.prefix(2)), to: playlist)
        XCTAssertTrue(isSaved)
        let there = await sync.songs(in: playlist.id)
        XCTAssertEqual(there.map(\.trackID), [songs[2].id, songs[0].id, songs[1].id])
        XCTAssertNil(Saving(nil))
        XCTAssertEqual(Saving(songs[0])?.songs.map(\.id), [songs[0].id])
    }

    private struct NoSignIns: SignInStore {
        func read(_ name: String) -> Data? { nil }
        func save(_ data: Data, as name: String) {}
        func remove(_ name: String) {}
    }
}
