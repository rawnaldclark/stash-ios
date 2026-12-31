import StashKit
import XCTest
@testable import Stash

/// Real files through the real import and the real audio engine, in the simulator.
@MainActor
final class PlaybackTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var player: Player!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        library = Library(folder: folder)
        player = Player(library: library, rule: Self.rule)
    }

    /// Songs as short as these count too.
    static let rule = Listen.Rule(least: 0.2)
    private func plays() throws -> [Play] { try LibraryStore(path: folder.appending(path: "library.db").path(percentEncoded: false)).plays() }

    override func tearDown() async throws {
        player.pause()
        try? FileManager.default.removeItem(at: folder)
    }

    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: nil), name)
    }

    private func wait(_ seconds: Double = 6, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func song(_ title: String) throws -> Track { try XCTUnwrap(library.tracks.first { $0.title == title }, title) }

    func testImportReadsTagsFromEveryFormat() async throws {
        let names = ["tagged.flac", "tagged.mp3", "tagged.m4a", "Someone - Untagged.wav"]
        await library.add(try names.map(fixture) + [try fixture("broken.mp3")])
        XCTAssertEqual(library.tracks.count, 4)
        XCTAssertEqual(library.message, "Added 4 songs · 1 couldn't be read")
        for (title, format) in [("Flac Song", "FLAC"), ("MP3 Song", "MP3"), ("ALAC Song", "ALAC")] {
            let t = try song(title)
            XCTAssertEqual(t.artist, "Test Artist"); XCTAssertEqual(t.album, "Test Album"); XCTAssertEqual(t.format, format)
            XCTAssertEqual(Double(t.durationMs), 2000, accuracy: 120, title)
            let art = try XCTUnwrap(t.artName, "\(title) has no cover")
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appending(path: "Covers/\(art)").path(percentEncoded: false)))
        }
        XCTAssertEqual(try song("Untagged").artist, "Someone")

        await library.add([try fixture("tagged.flac")])
        XCTAssertEqual(library.message, "Added 0 songs · 1 already here")
        let kept = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "Music").path(percentEncoded: false))
        XCTAssertEqual(kept.count, 4, "skipped and broken files are cleaned up")
        XCTAssertEqual(Library(folder: folder).tracks.count, 4, "still there after a restart")
    }

    func testPlaysThroughTheQueueAcrossFormatsAndStopsAtTheEnd() async throws {
        await library.add(try ["tagged.flac", "tagged.m4a", "Someone - Untagged.wav"].map(fixture))
        let list = [try song("Flac Song"), try song("ALAC Song"), try song("Untagged")]
        player.play(list)
        XCTAssertTrue(player.isPlaying, library.message ?? "")
        try await wait(for: "the position to move") { player.position > 0.3 }
        // Same format: handed over. Another sample rate: loaded at the change.
        try await wait(for: "the second song") { player.current?.title == "ALAC Song" && player.position > 0.1 }
        XCTAssertLessThan(player.position, 1.5, "the second song's clock starts at its own beginning")
        try await wait(for: "the third song") { player.current?.title == "Untagged" && player.position > 0.1 }
        try await wait(for: "the end") { !player.isPlaying }
        XCTAssertEqual(player.position, 0)
        XCTAssertEqual(try song("Flac Song").playCount, 1)
        XCTAssertEqual(try song("Untagged").playCount, 1)
        let plays = try plays()
        XCTAssertEqual(plays.map(\.title), ["Untagged", "ALAC Song", "Flac Song"], "each with its date, the latest first")
        XCTAssertEqual(Double(plays[2].heardMs ?? 0), 2000, accuracy: 300)
        XCTAssertLessThan(plays[2].startedAt, plays[1].startedAt)
        XCTAssertEqual(plays[2].track, try song("Flac Song").id)
    }

    func testPauseSeekAndSkip() async throws {
        await library.add(try ["tagged.flac", "tagged.mp3"].map(fixture))
        // The clock is looked at four times a second, and a real iPhone's sound begins a little later: half of these two seconds is soon heard.
        player = Player(library: library, rule: Listen.Rule(least: 1.8))
        player.play([try song("Flac Song"), try song("MP3 Song")])
        try await wait(for: "sound") { player.position > 0.2 }
        player.pause()
        let paused = player.position
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(player.position, paused, "paused stays put")
        player.seek(to: 1.2)
        XCTAssertFalse(player.isPlaying)
        XCTAssertEqual(player.position, 1.2, accuracy: 0.01)
        player.resume()
        try await wait(for: "playing on from 1.2") { player.position > 1.4 }
        player.next()
        XCTAssertEqual(player.current?.title, "MP3 Song")
        XCTAssertTrue(player.isPlaying)
        player.previous()
        XCTAssertEqual(player.current?.title, "Flac Song")
        player.next()
        player.songBefore()
        XCTAssertEqual(player.current?.title, "Flac Song")
        player.songBefore()
        XCTAssertEqual(player.current?.title, "Flac Song", "there is none before it")
        XCTAssertEqual(try song("Flac Song").playCount, 0, "a skipped song isn't a play")
        XCTAssertEqual(try plays(), [])
    }

    func testOnlyTimeInWhichASongSoundsCounts() async throws {
        await library.add(try ["tagged.flac"].map(fixture))
        var started: [String] = []
        library.onStart = { track, _ in started.append(track.title) }
        let song = try song("Flac Song")
        // Jumping to near its end isn't hearing it.
        player.play([song])
        player.seek(to: 1.6)
        try await wait(for: "the end") { !player.isPlaying }
        XCTAssertEqual(try plays(), [])
        XCTAssertEqual(started, ["Flac Song"], "told once, however often it is moved in")
        // A pause doesn't count, and what was heard before it does.
        player.play([song])
        try await wait(for: "some of it") { player.position > 0.7 }
        player.pause()
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(try plays(), [])
        player.resume()
        try await wait(for: "the end") { !player.isPlaying }
        XCTAssertEqual(try plays().count, 1)
        XCTAssertEqual(Double(try plays()[0].heardMs ?? 0), 2000, accuracy: 300)
        // Repeated, each time round is a play.
        player.setRepeat(.one)
        player.play([song])
        try await wait(for: "the third time round") { started.count == 5 }
        XCTAssertEqual(try plays().count, 3)
    }

    func testQueueChangedAfterTheNextSongWasHandedOver() async throws {
        await library.add(try ["tagged.flac", "tagged.m4a", "tagged.mp3"].map(fixture))
        player.play([try song("Flac Song"), try song("ALAC Song")])
        try await wait(for: "sound") { player.position > 0.6 }
        player.playNext(try song("MP3 Song"))
        try await wait(for: "the song put next") { player.current?.title != "Flac Song" }
        XCTAssertEqual(player.current?.title, "MP3 Song")
    }

    func testDeletingThePlayingSongPlaysTheNext() async throws {
        await library.add(try ["tagged.flac", "tagged.mp3"].map(fixture))
        let first = try song("Flac Song")
        player.play([first, try song("MP3 Song")])
        player.forget(first)
        library.delete(first)
        XCTAssertEqual(player.current?.title, "MP3 Song")
        XCTAssertEqual(player.queue.entries.count, 1)
        XCTAssertTrue(player.isPlaying)
        player.forget(try song("MP3 Song"))
        XCTAssertNil(player.current)
        XCTAssertFalse(player.isPlaying)
    }

    func testTheQueueAndPlaceComeBackAfterARestart() async throws {
        await library.add(try ["tagged.flac", "tagged.mp3"].map(fixture))
        player.play([try song("Flac Song"), try song("MP3 Song")], from: 1)
        player.cycleRepeat()
        player.seek(to: 1.1)
        player.pause()
        let place = player.position
        let reopened = Library(folder: folder)
        let again = Player(library: reopened)
        XCTAssertEqual(again.current?.title, "MP3 Song")
        XCTAssertEqual(again.queue.entries.count, 2)
        XCTAssertEqual(again.queue.repeatMode, .all)
        XCTAssertEqual(again.position, place, accuracy: 0.02)
        XCTAssertFalse(again.isPlaying, "it waits to be asked")
        again.resume()
        try await wait(for: "playing on") { again.position > place + 0.2 }
        again.pause()

        again.forget(try song("MP3 Song"))
        again.forget(try song("Flac Song"))
        XCTAssertNil(Player(library: Library(folder: folder)).current, "an emptied queue stays empty")
    }

    func testAMissingFileIsPassedOver() async throws {
        await library.add(try ["tagged.flac", "tagged.mp3"].map(fixture))
        let first = try song("Flac Song")
        try FileManager.default.removeItem(at: library.fileURL(first))
        player.play([first, try song("MP3 Song")])
        XCTAssertEqual(player.current?.title, "MP3 Song")
        XCTAssertEqual(library.message, "Couldn't play Flac Song")
        player.play([first])
        XCTAssertFalse(player.isPlaying)
    }
}
