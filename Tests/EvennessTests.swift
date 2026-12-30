import AVFoundation
import StashKit
import XCTest
@testable import Stash

/// Loudness normalization: songs of one tone each, whose loudness is known beforehand.
@MainActor
final class EvennessTests: XCTestCase {
    private var folder: URL!
    private var library: Library!
    private var player: Player!
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        suite = UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        library = Library(folder: folder)
        player = Player(library: library, rule: PlaybackTests.rule)
    }

    override func tearDown() async throws {
        player.pause()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }

    /// A song of 1 kHz at so many decibels, which is as many LUFS in two channels.
    private func add(_ title: String, _ decibels: Double, seconds: Double = 2) async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "Tone - \(title).wav")
        try? FileManager.default.removeItem(at: file)
        let rate = 44_100.0, format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let song = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * rate)))
        song.frameLength = song.frameCapacity
        let height = pow(10, decibels / 20)
        for n in 0..<Int(song.frameLength) { for channel in 0..<2 { song.floatChannelData![channel][n] = Float(height * sin(2 * .pi * 1000 * Double(n) / rate)) } }
        try AVAudioFile(forWriting: file, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24,
                                                     AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false]).write(from: song)
        await library.add([file])
    }

    private func song(_ title: String) throws -> Track { try XCTUnwrap(library.tracks.first { $0.title == title }, title) }

    /// Measuring takes a slow Mac a few seconds for each second of sound, as the tests are built; the app is some hundred times as fast.
    private func wait(_ seconds: Double = 12, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Apple says a volume goes from 0 to 1. The songs that are to come up need more.
    func testTheEngineTurnsUpAsWellAsDown() throws {
        for volume: Float in [0.25, 1, 3.98] {
            let engine = AVAudioEngine(), node = AVAudioPlayerNode(), format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
            let song = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384))
            song.frameLength = song.frameCapacity
            for n in 0..<16_384 { for channel in 0..<2 { song.floatChannelData![channel][n] = 0.1 } }
            node.volume = volume
            node.scheduleBuffer(song)
            try engine.start()
            node.play()
            let piece = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
            for _ in 0..<3 { XCTAssertEqual(try engine.renderOffline(4096, to: piece), .success) }
            let heard = piece.floatChannelData![0][2000]
            print("TEST volume \(volume): \(heard) from 0.1")
            XCTAssertEqual(heard, 0.1 * volume, accuracy: 0.002)
            engine.stop()
        }
    }

    func testSongsAreMeasuredWhileThePhoneChargesAndPlayAsLoudAsEachOther() async throws {
        try await add("Quiet", -30)
        try await add("Loud", -10)
        let evenness = Evenness(player: player, library: library, defaults: defaults) { true }
        XCTAssertTrue(evenness.isOn, "on at first, as on Android")
        evenness.catchUp()
        try await wait(90, for: "both to be measured") { evenness.all == 2 && evenness.left == 0 }

        player.play([try song("Quiet"), try song("Loud")])
        XCTAssertEqual(player.songVolume, 3.981, accuracy: 0.03, "12 decibels up, and no more")
        XCTAssertFalse(player.isMixed, "with nothing in between the song goes straight to the speaker")
        try await wait(for: "the second song") { player.current?.title == "Loud" && player.songVolume < 1 }
        XCTAssertEqual(player.songVolume, 0.631, accuracy: 0.01, "4 decibels down")

        evenness.isOn = false
        XCTAssertEqual(player.songVolume, 1)
        evenness.isOn = true
        XCTAssertEqual(player.songVolume, 0.631, accuracy: 0.01)
        player.setSpeed(1.5)
        XCTAssertTrue(player.isMixed, "behind a unit that changes the sound a volume is only heard by way of a mixer")
        XCTAssertEqual(player.songVolume, 0.631, accuracy: 0.01)
        player.setSpeed(1)
        XCTAssertFalse(player.isMixed)

        let again = Evenness(player: Player(library: library, rule: PlaybackTests.rule), library: library, defaults: defaults) { false }
        try await wait(for: "what is known to be read") { again.all == 2 }
        XCTAssertEqual(again.left, 0, "nothing is measured twice")
    }

    /// iOS gives Stash some time while nobody looks, and takes it back when it likes.
    func testMeasuringThatWasCutOffGoesOnTheNextTime() async throws {
        try await add("One", -20)
        try await add("Two", -20)
        let evenness = Evenness(player: player, library: library, defaults: defaults) { true }
        let time = Task { await evenness.finish() }
        time.cancel()
        await time.value
        XCTAssertNil(evenness.work)
        evenness.catchUp()
        try await wait(90, for: "both to be measured") { evenness.all == 2 && evenness.left == 0 }
    }

    func testOffPowerOnlyWhatPlaysIsMeasured() async throws {
        try await add("One", -20)
        try await add("Two", -20)
        let evenness = Evenness(player: player, library: library, defaults: defaults) { false }
        evenness.catchUp()
        try await wait(for: "the songs to be counted") { evenness.all == 2 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(evenness.left, 2)
        player.play([try song("One")])
        evenness.measureSoon(try song("One"))
        try await wait(60, for: "the song that plays") { evenness.left == 1 }
        XCTAssertEqual(player.songVolume, 1, "it goes on as it began")
        player.play([try song("One")])
        XCTAssertEqual(player.songVolume, 1.995, accuracy: 0.02, "and is brought up the next time")
    }

    func testAFadeEndsAtTheSongsOwnVolume() async throws {
        try await add("Quiet", -30, seconds: 3)
        try await add("Loud", -10, seconds: 3)
        let evenness = Evenness(player: player, library: library, defaults: defaults) { true }
        evenness.catchUp()
        try await wait(90, for: "both to be measured") { evenness.all == 2 && evenness.left == 0 }
        player.setCrossfade(1)
        player.play([try song("Quiet"), try song("Loud")])
        try await wait(for: "the fade") { player.levels != nil }
        try await wait(for: "its end") { player.levels == nil && player.current?.title == "Loud" }
        XCTAssertEqual(player.songVolume, 0.631, accuracy: 0.01)
    }
}
