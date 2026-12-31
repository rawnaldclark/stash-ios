import AVFoundation
import StashKit
import XCTest
@testable import Stash

/// The concert pitch that songs are brought to, on the real audio engine.
@MainActor
final class TuningPlayerTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var player: Player!
    private var defaults: UserDefaults!

    override func setUp() async throws {
        folder = .temporaryDirectory.appending(path: UUID().uuidString)
        library = Library(folder: folder)
        player = Player(library: library, rule: PlaybackTests.rule)
        defaults = UserDefaults(suiteName: "tuning-tests")
        defaults.removePersistentDomain(forName: "tuning-tests")
    }

    override func tearDown() async throws {
        player.pause()
        try? FileManager.default.removeItem(at: folder)
    }

    /// A song that is one long note, at [hz].
    private func add(_ title: String, _ hz: Double, seconds: Double) async throws {
        let rate = 44_100.0, frames = AVAudioFrameCount(seconds * rate)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)), song = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        song.frameLength = frames
        for channel in 0..<2 { for i in 0..<Int(frames) { song.floatChannelData![channel][i] = Float(0.3 * sin(2 * .pi * hz * Double(i) / rate)) } }
        let place = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let file = place.appending(path: "Someone - \(title).wav")
        try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16,
                                                     AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]).write(from: song)
        await library.add([file])
        try? FileManager.default.removeItem(at: place)
    }

    private func song(_ title: String) throws -> Track { try XCTUnwrap(library.tracks.first { $0.title == title }, title) }
    private func play(_ titles: String...) throws { player.play(try titles.map(song)) }

    private func wait(_ seconds: Double = 12, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// What a test's readings are, and what was asked for.
    @MainActor private final class Said { var known = SongTuning.unmeasured, piece = SongTuning.unmeasured, pause = 0.0, asked = 0 }

    func testASongIsMovedFromItsOwnPitchAndStaysThereToItsEnd() async throws {
        try await add("Sharp", 442, seconds: 4)
        let said = Said()
        said.known = .off(7.85)
        player.setReadings({ _ in said.known }, piece: { _ in nil })
        try play("Sharp")
        XCTAssertFalse(player.isMixed, "at standard the sound goes past the stage")
        XCTAssertNil(player.playedAs)
        try await wait(for: "the song to sound") { player.heard > 0.2 }
        let before = player.heard
        player.setTuning(432)
        XCTAssertTrue(player.isPlaying)
        XCTAssertTrue(player.isMixed)
        XCTAssertEqual(player.heard, before, accuracy: 0.2)
        try await wait(for: "the song to go on") { player.playedAs == .off(7.85) && player.heard > before + 0.1 }
        XCTAssertEqual(player.pitches.0, -39.62, accuracy: 0.01)
        // Another reading comes while it plays, and the listener looks for a place in it: still the same play.
        said.known = .off(-10)
        player.seek(to: 1.5)
        try await wait(for: "the song to be there") { player.heard > 1.55 }
        XCTAssertEqual(player.playedAs, .off(7.85))
        XCTAssertEqual(player.pitches.0, -39.62, accuracy: 0.01)
        player.setTuning(444)
        XCTAssertEqual(player.pitches.0, 7.82, accuracy: 0.01)
        XCTAssertTrue(player.isPlaying)
        try play("Sharp")
        try await wait(for: "its next play") { player.playedAs == .off(-10) }
        XCTAssertEqual(player.pitches.0, 25.67, accuracy: 0.01)
        player.setTuning(440)
        XCTAssertFalse(player.isMixed)
        XCTAssertNil(player.playedAs)
    }

    func testASongThatNobodyMeasuredWaitsALittleForAPieceOfIt() async throws {
        try await add("First", 440, seconds: 3)
        let said = Said()
        (said.piece, said.pause) = (.off(12), 0.1)
        player.setReadings({ _ in said.known }, piece: { _ in
            said.asked += 1
            try? await Task.sleep(for: .seconds(said.pause))
            return said.piece
        })
        player.setTuning(432)
        try play("First")
        XCTAssertTrue(player.isBuffering)
        try await wait(for: "the song") { player.heard > 0.1 }
        XCTAssertEqual(player.playedAs, .off(12))
        XCTAssertEqual(player.pitches.0, -43.77, accuracy: 0.01)
        XCTAssertEqual(said.asked, 1)
        // Too slow: it begins as a standard recording, and stays one.
        said.pause = 2
        let began = Date()
        try play("First")
        try await wait(for: "the song") { player.heard > 0.1 }
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.9)
        XCTAssertEqual(player.playedAs, .unmeasured)
        try await Task.sleep(for: .seconds(1.6))
        XCTAssertEqual(player.playedAs, .unmeasured)
        XCTAssertEqual(player.pitches.0, -31.77, accuracy: 0.01)
    }

    func testEachSongHasItsOwnPitchAlsoWhileOneFadesIntoTheNext() async throws {
        try await add("Low", 432, seconds: 3)
        try await add("High", 445, seconds: 3)
        let low = try song("Low").id
        player.setReadings({ $0.id == low ? .off(-31.77) : .off(19.56) }, piece: { _ in nil })
        player.setTuning(432)
        try play("Low", "High")
        try await wait(for: "the first song") { player.heard > 0.5 }
        XCTAssertEqual(player.pitches.0, 0, accuracy: 0.01)
        try await wait(for: "the second song") { player.current?.title == "High" && player.heard > 0.1 }
        XCTAssertEqual(player.pitches.0, -51.33, accuracy: 0.01)
        XCTAssertEqual(player.playedAs, .off(19.56))

        player.setCrossfade(1)
        try play("Low", "High")
        try await wait(for: "the fade") { player.levels != nil }
        XCTAssertEqual(player.pitches.0, 0, accuracy: 0.01)
        XCTAssertEqual(player.pitches.1, -51.33, accuracy: 0.01)
        try await wait(for: "the second song") { player.current?.title == "High" && player.levels == nil }
        XCTAssertEqual(player.pitches.0, -51.33, accuracy: 0.01)
    }

    /// From the file to the sound that leaves Stash: a note at 445 Hz comes out at 432.
    func testWhatLeavesStashIsWhereItShouldBe() async throws {
        try await add("Note", 445, seconds: 24)
        let tuner = Tuner(player: player, library: library, defaults: defaults) { true }
        let id = try song("Note").id
        tuner.catchUp()
        try await wait(90, for: "the file to be measured") { tuner.known[id] != nil }
        guard case .off(let cents) = try XCTUnwrap(tuner.known[id]) else { return XCTFail("\(String(describing: tuner.known[id]))") }
        XCTAssertEqual(cents, 19.56, accuracy: 1)
        try play("Note")
        XCTAssertEqual(tuner.line, "This song was recorded at A = \(Tuning.number(SongTuning.off(cents).hz)) Hz.")
        XCTAssertTrue(tuner.canMeasure)
        tuner.hz = 432
        tuner.look(true)
        try await wait(60, for: "a reading of what sounds") { tuner.output != nil }
        let output = try XCTUnwrap(tuner.output)
        XCTAssertEqual(output.off, 0, accuracy: 3)
        XCTAssertTrue(output.isRight, output.line())
        XCTAssertTrue(tuner.line?.hasSuffix("cents lower.") == true, tuner.line ?? "no line")
        // Without anybody looking nothing is measured.
        tuner.look(false)
        XCTAssertNil(tuner.output)
        // Measured once more, the same comes out.
        tuner.measureAgain()
        XCTAssertTrue(tuner.isMeasuring)
        try await wait(90, for: "that to end") { !tuner.isMeasuring }
        XCTAssertEqual(tuner.known[id], .off(cents))
        // It is all still there after a restart.
        let again = Tuner(player: Player(library: library, rule: PlaybackTests.rule), library: library, defaults: defaults) { false }
        XCTAssertEqual(again.hz, 432)
        try await wait(for: "what was measured") { again.known[id] == .off(cents) }
    }

    func testTheChoiceIsKeptWithinItsRange() {
        let tuner = Tuner(player: player, library: library, defaults: defaults) { false }
        XCTAssertEqual(tuner.hz, 440)
        XCTAssertNil(tuner.line)
        XCTAssertFalse(tuner.canMeasure)
        tuner.hz = 431.55
        XCTAssertEqual(tuner.hz, 431.6)
        XCTAssertEqual(defaults.double(forKey: "tuning"), 431.6)
        tuner.hz = 1_000
        XCTAssertEqual(tuner.hz, 494)
        defaults.set(415.0, forKey: "tuning")
        tuner.read()
        XCTAssertEqual(tuner.hz, 415)
        XCTAssertEqual(PlayerAction.speed(1, 440), "Playback speed")
        XCTAssertEqual(PlayerAction.speed(1.25, 440), "Playback speed · 1.25x")
        XCTAssertEqual(PlayerAction.speed(1.25, 432), "Playback speed · 1.25x · A432")
        XCTAssertEqual(PlayerAction.speed(1, 432), "Playback speed · A432")
    }
}
