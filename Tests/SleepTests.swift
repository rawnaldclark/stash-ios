import StashKit
import XCTest
@testable import Stash

/// The sleep timer on the real audio engine, with two songs of two seconds.
@MainActor
final class SleepTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var player: Player!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        library = Library(folder: folder)
        player = Player(library: library, rule: PlaybackTests.rule)
        await library.add(try ["tagged.flac", "tagged.m4a"].map { try XCTUnwrap(Bundle(for: Self.self).url(forResource: $0, withExtension: nil), $0) })
        player.play(try ["Flac Song", "ALAC Song"].map { title in try XCTUnwrap(library.tracks.first { $0.title == title }) })
        XCTAssertTrue(player.isPlaying, library.message ?? "")
    }

    override func tearDown() async throws {
        player.pause()
        try? FileManager.default.removeItem(at: folder)
    }

    private func wait(_ seconds: Double = 8, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testTheMusicGoesQuietThenPauses() async throws {
        player.setRepeat(.all)
        let sleep = Sleep(player: player, fade: 0.8)
        sleep.start(seconds: 1.2)
        guard case .until = sleep.state else { return XCTFail("it runs") }
        try await wait(for: "the music to go quiet") { player.volume < 0.5 }
        XCTAssertTrue(player.isPlaying)
        try await wait(for: "the pause") { !player.isPlaying }
        try await wait(for: "the timer to be over") { sleep.state == .off }
        XCTAssertEqual(player.volume, 1, "loud again for the next morning")
        XCTAssertNotNil(player.current, "it goes on from there")
    }

    func testItPausesAtTheEndOfTheSong() async throws {
        let sleep = Sleep(player: player, fade: 0.8)
        sleep.startAtEndOfSong()
        try await wait(for: "the pause") { !player.isPlaying }
        XCTAssertEqual(player.current?.title, "Flac Song", "the next song doesn't begin")
        XCTAssertGreaterThan(player.position, 1.4)
        try await wait(for: "the timer to be over") { sleep.state == .off }
    }

    func testAnotherSongOrCancelLetsTheMusicPlayOn() async throws {
        let sleep = Sleep(player: player, fade: 0.1)
        sleep.startAtEndOfSong()
        player.next()
        try await wait(for: "the timer to let go") { sleep.state == .off }
        XCTAssertTrue(player.isPlaying)
        player.setRepeat(.all)
        let long = Sleep(player: player, fade: 5)
        long.start(seconds: 5)
        try await wait(for: "the music to go quiet") { player.volume < 1 }
        long.cancel()
        XCTAssertEqual(long.state, .off)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(player.volume, 1)
        XCTAssertTrue(player.isPlaying)
    }
}
