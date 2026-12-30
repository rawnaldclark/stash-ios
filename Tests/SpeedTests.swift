import MediaPlayer
import StashKit
import XCTest
@testable import Stash

/// How fast songs play, on the real audio engine, with songs of two seconds and one of one.
@MainActor
final class SpeedTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var player: Player!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        library = Library(folder: folder)
        player = Player(library: library, rule: PlaybackTests.rule)
        await library.add(try ["tagged.flac", "tagged.m4a", "Someone - Untagged.wav"].map { try XCTUnwrap(Bundle(for: Self.self).url(forResource: $0, withExtension: nil), $0) })
    }

    override func tearDown() async throws {
        player.pause()
        try? FileManager.default.removeItem(at: folder)
    }

    private func plays() throws -> [Play] { try LibraryStore(path: folder.appending(path: "library.db").path(percentEncoded: false)).plays() }

    private func play(_ titles: String...) throws {
        player.play(try titles.map { title in try XCTUnwrap(library.tracks.first { $0.title == title }, title) })
        XCTAssertTrue(player.isPlaying, library.message ?? "")
    }

    private func wait(_ seconds: Double = 12, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// How many seconds of song go by in a second.
    private func pace(from start: Double, to end: Double) async throws -> Double {
        try await wait(for: "the song to be at \(start)") { player.heard >= start }
        let from = player.heard, began = ProcessInfo.processInfo.systemUptime
        try await wait(for: "the song to be at \(end)") { player.heard >= end }
        return (player.heard - from) / (ProcessInfo.processInfo.systemUptime - began)
    }

    func testTheSongGoesByFasterAndSlower() async throws {
        player.setSpeed(2)
        try play("Flac Song")
        let fast = try await pace(from: 0.3, to: 1.5)
        XCTAssertEqual(fast, 2, accuracy: 0.5)
        player.setSpeed(0.5)
        player.seek(to: 0)
        let slow = try await pace(from: 0.2, to: 0.9)
        XCTAssertEqual(slow, 0.5, accuracy: 0.15)
        player.setSpeed(1)
        player.seek(to: 0)
        let usual = try await pace(from: 0.2, to: 1.2)
        XCTAssertEqual(usual, 1, accuracy: 0.25)
    }

    func testAnotherSpeedGoesOnFromTheSamePlace() async throws {
        try play("Flac Song")
        try await wait(for: "the middle of the song") { player.heard > 0.8 }
        for speed in [1.5, 0.75, 1] {
            let before = player.heard
            player.setSpeed(speed)
            XCTAssertTrue(player.isPlaying)
            XCTAssertEqual(player.heard, before, accuracy: 0.15, "\(speed)")
            try await wait(for: "the song to go on at \(speed)") { player.heard > before + 0.1 }
        }
    }

    func testEverySongPlaysAtThatSpeedUntilTheLast() async throws {
        player.setSpeed(2)
        try play("Flac Song", "ALAC Song", "Untagged")
        let began = ProcessInfo.processInfo.systemUptime
        try await wait(for: "the second song") { player.current?.title == "ALAC Song" && player.position > 0.1 }
        try await wait(for: "the third song") { player.current?.title == "Untagged" && player.position > 0.1 }
        try await wait(for: "the end") { !player.isPlaying }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, 4.5, "five seconds of music")
        XCTAssertEqual(try plays().count, 3)
    }

    /// As on Android. A play's length is written down once it grew by a second, so this song is heard several times over.
    func testAPlayCountsTheSongsOwnSeconds() async throws {
        player.setSpeed(2)
        try play("Flac Song")
        let began = ProcessInfo.processInfo.systemUptime
        for _ in 0..<4 {
            try await wait(for: "most of the song") { player.heard > 1.5 }
            player.seek(to: 0)
        }
        var last = 0.0
        try await wait(for: "the end") {
            if player.isPlaying { last = max(last, player.heard) }
            return !player.isPlaying
        }
        XCTAssertGreaterThan(last, 1.8, "it isn't cut short")
        let clock = ProcessInfo.processInfo.systemUptime - began, plays = try plays()
        XCTAssertEqual(plays.count, 1)
        // Eight seconds of the song in little more than four.
        let heard = Double(plays[0].heardMs ?? 0) / 1000
        XCTAssertGreaterThan(heard, 6)
        XCTAssertLessThanOrEqual(heard, clock * 2)
    }

    func testAPausedSongStaysPausedAndTheLockScreenKeepsTime() async throws {
        func rate() -> Double? { MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double }
        // The first question takes a busy Mac longer than the song.
        _ = rate()
        try play("Flac Song")
        try await wait(for: "the song to begin") { player.heard > 0.3 }
        player.pause()
        let place = player.position
        XCTAssertLessThan(place, 1.5)
        player.setSpeed(1.5)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.position, place, accuracy: 0.05)
        XCTAssertEqual(rate(), 0)
        player.resume()
        XCTAssertEqual(rate(), 1.5)
        player.setSpeed(1)
        XCTAssertEqual(rate(), 1)
        try await wait(for: "the song to go on") { player.heard > place + 0.2 }
    }

    func testOnlySpeedsThatStashPlays() {
        player.setSpeed(9)
        XCTAssertEqual(player.speed, 4)
        player.setSpeed(0)
        XCTAssertEqual(player.speed, 0.1)
    }

    func testTheSleepTimerKnowsWhenAFasterSongEnds() async throws {
        player.setSpeed(2)
        try play("Flac Song", "ALAC Song")
        let sleep = Sleep(player: player, fade: 0.4)
        sleep.startAtEndOfSong()
        try await wait(for: "the pause") { !player.isPlaying }
        XCTAssertEqual(player.current?.title, "Flac Song", "the next song doesn't begin")
        XCTAssertGreaterThan(player.position, 1.2)
    }
}
