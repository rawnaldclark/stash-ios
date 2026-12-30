import StashKit
import XCTest
@testable import Stash

/// One song fading into the next, on the real audio engine, with songs of two seconds: FLAC and ALAC at one rate, and a WAV of one second at another.
@MainActor
final class CrossfadeTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var player: Player!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        watchForStandingStill()
        say("begins \(name)")
        library = Library(folder: folder)
        player = Player(library: library, rule: PlaybackTests.rule)
        await library.add(try ["tagged.flac", "tagged.m4a", "Someone - Untagged.wav"].map { try XCTUnwrap(Bundle(for: Self.self).url(forResource: $0, withExtension: nil), $0) })
        player.setCrossfade(0.8)
    }

    override func tearDown() async throws {
        player.pause()
        try? FileManager.default.removeItem(at: folder)
    }

    private func play(_ titles: String...) throws { try play(titles) }
    private func play(_ titles: [String]) throws {
        player.play(try titles.map { title in try XCTUnwrap(library.tracks.first { $0.title == title }, title) })
        XCTAssertTrue(player.isPlaying, library.message ?? "")
    }

    private func wait(_ seconds: Double = 12, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else {
                let words = "Waited \(seconds) s for: \(what); at \(player.position), heard \(player.heard) of \(player.duration), playing \(player.isPlaying), buffering \(player.isBuffering), levels \(String(describing: player.levels)), up next \(player.queue.upNext.map(\.track.title)), \(player.engineWords)"
                say(words)
                return XCTFail(words)
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Plays them until the second one comes up under the first. A Mac that stood still for the whole fade, and saw only its end, plays them again.
    private func playToTheFade(_ titles: String...) async throws {
        for _ in 0..<4 {
            try play(titles)
            var last = ProcessInfo.processInfo.systemUptime, longest = 0.0
            try await wait(for: "the fade") {
                let now = ProcessInfo.processInfo.systemUptime
                (longest, last) = (max(longest, now - last), now)
                return player.levels != nil || player.current?.title != titles[0]
            }
            print("TEST up to the fade the app stood still for \(Int(longest * 1000)) ms at most")
            if player.levels != nil, player.current?.title == titles[0] { return }
        }
        XCTFail("Four fades went by unseen")
    }

    func testTheNextSongComesUpUnderTheLast() async throws {
        try play("Flac Song", "ALAC Song")
        let began = ProcessInfo.processInfo.systemUptime
        var seen: [(out: Float, in: Float)] = []
        try await wait(for: "the second song") {
            if let levels = player.levels { seen.append(levels) }
            return player.current?.title == "ALAC Song"
        }
        XCTAssertGreaterThan(seen.count, 5)
        XCTAssertGreaterThan(seen.first?.out ?? 0, 0.8)
        XCTAssertLessThan(seen.first?.in ?? 1, 0.6)
        XCTAssertLessThan(seen.last?.out ?? 1, 0.4)
        XCTAssertGreaterThan(seen.last?.in ?? 0, 0.9)
        for (out, into) in seen { XCTAssertEqual(out * out + into * into, 1, accuracy: 0.08, "as loud as one song") }
        // It has been playing all along: it goes on from where the fade brought it.
        XCTAssertGreaterThan(player.heard, 0.5)
        XCTAssertLessThan(player.heard, 1.3)
        try await wait(for: "the end of the fade") { player.levels == nil }
        XCTAssertTrue(player.isPlaying)
        try await wait(for: "the end") { !player.isPlaying }
        // No less than that is asked for: a Mac without a speaker now and then plays faster than it should.
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, 3.8, "two songs of two seconds, 0.8 of them together")
        XCTAssertEqual(player.current?.title, "ALAC Song")
        XCTAssertEqual(player.position, 0, accuracy: 0.05)
        let plays = try LibraryStore(path: folder.appending(path: "library.db").path(percentEncoded: false)).plays()
        XCTAssertEqual(plays.map(\.title), ["ALAC Song", "Flac Song"])
    }

    /// A song of another rate and one second long, which is too short to be faded out of.
    func testSongsOfTwoFormatsAndAShortOne() async throws {
        try play("Flac Song", "Untagged", "ALAC Song")
        try await wait(for: "the short song") { player.current?.title == "Untagged" }
        XCTAssertGreaterThan(player.heard, 0.4, "it came up under the one before")
        try await wait(for: "the rise to end") { player.levels == nil }
        try await wait(for: "the third song") {
            XCTAssertNil(player.levels)
            return player.current?.title == "ALAC Song"
        }
        XCTAssertLessThan(player.heard, 0.3, "it begins where the short one ended")
        try await wait(for: "the end") { !player.isPlaying }
    }

    func testASkipCutsAndAPauseStays() async throws {
        try await playToTheFade("Flac Song", "ALAC Song", "Untagged")
        player.pause()
        XCTAssertNil(player.levels)
        XCTAssertEqual(player.current?.title, "Flac Song")
        let place = player.position
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(player.current?.title, "Flac Song", "a pause isn't a skip")
        XCTAssertEqual(player.position, place, accuracy: 0.01)
        player.resume()
        player.next()
        XCTAssertEqual(player.current?.title, "ALAC Song")
        XCTAssertNil(player.levels)
        XCTAssertEqual(player.position, 0, accuracy: 0.05, "from its start, not from where the fade had brought it")
        try await wait(for: "the second song to begin") { player.heard > 0.05 }
    }

    func testBackToTheStartDuringTheFade() async throws {
        try await playToTheFade("Flac Song", "ALAC Song")
        player.seek(to: 0.2)
        XCTAssertNil(player.levels)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(player.current?.title, "Flac Song")
        XCTAssertTrue(player.isPlaying)
        XCTAssertLessThan(player.heard, 1)
        try await wait(for: "the second song after all") { player.current?.title == "ALAC Song" }
    }

    func testAnotherSongPutNextDuringTheFade() async throws {
        try await playToTheFade("Flac Song", "ALAC Song")
        player.playNext(try XCTUnwrap(library.tracks.first { $0.title == "Untagged" }))
        XCTAssertNil(player.levels)
        say("the other song is in the queue")
        try await wait(for: "the next song") { player.current?.title != "Flac Song" }
        say("the next song is on")
        XCTAssertEqual(player.current?.title, "Untagged")
        try await wait(for: "the one after it") { player.current?.title == "ALAC Song" }
    }

    func testNothingFadesIntoItselfNorUnderTheSleepTimer() async throws {
        player.setRepeat(.one)
        try play("Flac Song", "ALAC Song")
        var faded = false
        try await wait(for: "the song to come round") {
            faded = faded || player.levels != nil
            return player.position > 1.5
        }
        try await wait(for: "its start again") {
            faded = faded || player.levels != nil
            return player.position < 1
        }
        XCTAssertFalse(faded)
        player.setRepeat(.off)
        let sleep = Sleep(player: player, fade: 0.3)
        sleep.startAtEndOfSong()
        try await wait(for: "the timer to pause it") {
            faded = faded || player.levels != nil
            return !player.isPlaying
        }
        XCTAssertFalse(faded)
        XCTAssertEqual(player.current?.title, "Flac Song")
        XCTAssertFalse(player.endsWithSong)
    }

    func testItComesAndGoesInTheMiddleOfASong() async throws {
        try play("Flac Song", "ALAC Song")
        try await wait(for: "the song to begin") { player.heard > 0.2 }
        for seconds in [0, 0.8] {
            let before = player.heard
            player.setCrossfade(seconds)
            XCTAssertTrue(player.isPlaying)
            XCTAssertEqual(player.position, before, accuracy: 0.4, "it goes on where it was")
            try await wait(for: "the song to go on") { player.heard > before + 0.1 }
        }
        player.setSpeed(1.1)
        try await wait(for: "a fade at another speed") { player.levels != nil }
        try await wait(for: "the second song") { player.current?.title == "ALAC Song" }
        try await wait(for: "the end") { !player.isPlaying }
    }

    func testTheChoiceIsKept() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "crossfade-tests"))
        defaults.removePersistentDomain(forName: "crossfade-tests")
        let first = Crossfading(player: player, defaults: defaults)
        XCTAssertFalse(first.isOn)
        XCTAssertEqual(first.seconds, 6)
        first.isOn = true
        first.seconds = 9
        let second = Crossfading(player: player, defaults: defaults)
        XCTAssertTrue(second.isOn)
        XCTAssertEqual(second.seconds, 9)
        defaults.set(400, forKey: "crossfadeSeconds")
        second.read()
        XCTAssertEqual(second.seconds, 6)
    }
}
