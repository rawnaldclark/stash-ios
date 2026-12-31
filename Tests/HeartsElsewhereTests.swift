import StashKit
import XCTest
@testable import Stash

/// Likes that go to Spotify and YouTube Music too, with services that are made up.
@MainActor
final class HeartsElsewhereTests: XCTestCase {
    private final class Taker: LikeTaker, @unchecked Sendable {
        private let lock = NSLock()
        private var told: [String] = [], isAway = false
        var all: [String] { lock.withLock { told } }
        func goAway(_ away: Bool) { lock.withLock { isAway = away } }
        func isLiked(_ song: String) async -> Bool? { false }
        func setLiked(_ song: String, _ isLiked: Bool) async throws {
            try lock.withLock {
                if isAway { throw URLError(.notConnectedToInternet) }
                told.append((isLiked ? "+" : "-") + song)
            }
        }
        func find(_ song: RemoteTrack) async throws -> String? { song.title }
    }

    private func until(_ what: String, _ isSo: () -> Bool) async throws {
        for _ in 0..<200 where !isSo() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(isSo(), what)
    }

    func testAHeartGoesWhereItIsSwitchedOn() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString), name = "hearts-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }
        let spotify = Taker(), youTube = Taker(), path = folder.appending(path: "library.db").path(percentEncoded: false)
        let model = { HeartsElsewhere(path: path, defaults: defaults, taker: { $0 == .spotify ? spotify : youTube }, known: { _ in ["youtubeMusic": "video"] }) }
        let hearts = model(), song = Track(title: "Late Drives", artist: "Marlow Vane", durationMs: 200_000, fileName: "")
        hearts.hearted(song, true)
        hearts.set(.spotify, true)
        hearts.set(.youtubeMusic, true)
        spotify.goAway(true)
        hearts.hearted(song, true)
        try await until("the one that can be reached") { youTube.all == ["+video"] }
        try await until("the other waits") { hearts.states[.spotify]?.why == .offline }
        XCTAssertEqual(HeartsRow.words(try XCTUnwrap(hearts.states[.spotify]), on: .spotify), "1 waiting for a connection")
        XCTAssertEqual(HeartsRow.words(.init(missing: "Late Drives"), on: .spotify), "Not found on Spotify: Late Drives")
        spotify.goAway(false)
        // The app is opened again.
        let again = model()
        XCTAssertEqual(again.isOn, [.spotify, .youtubeMusic])
        again.open()
        try await until("it has gone") { spotify.all == ["+Late Drives"] && again.states[.spotify]?.why == .upToDate }
        again.set(.spotify, false)
        again.hearted(song, false)
        try await until("taken back where it is on") { youTube.all == ["+video", "-video"] }
        XCTAssertEqual(spotify.all, ["+Late Drives"], "it is switched off there")
    }
}
