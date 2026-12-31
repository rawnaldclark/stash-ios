import AVFoundation
import StashKit
import XCTest
@testable import Stash

/// What the equalizer does to sound, measured on iOS's own filters without a speaker.
@MainActor
final class SoundTests: XCTestCase {
    /// How many decibels [shaper] raises each of [places] (in Hz): what comes out for one click.
    private func measured(_ shaper: SoundShaper, at places: [Double], rate: Double = 48_000) throws -> [Double] {
        let click = try out(of: shaper, rate: rate, frames: 48_000) { $0 == 0 ? 0.1 : 0 }
        return places.map { hz in
            var (re, im) = (0.0, 0.0)
            for (n, x) in click.enumerated() where x != 0 {
                let w = 2 * Double.pi * hz * Double(n) / rate
                re += Double(x) * cos(w)
                im -= Double(x) * sin(w)
            }
            return 20 * log10((re * re + im * im).squareRoot() / 0.1)
        }
    }

    /// What comes out for [wave], a sample at a time.
    private func out(of shaper: SoundShaper, rate: Double, frames: Int, _ wave: (Int) -> Float) throws -> [Float] {
        let engine = AVAudioEngine(), node = AVAudioPlayerNode(), format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        engine.attach(node)
        engine.attach(shaper.filters)
        engine.attach(shaper.limiter)
        engine.connect(node, to: shaper.filters, format: format)
        engine.connect(shaper.filters, to: shaper.limiter, format: format)
        engine.connect(shaper.limiter, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let song = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        song.frameLength = song.frameCapacity
        for n in 0..<frames { for channel in 0..<2 { song.floatChannelData![channel][n] = wave(n) } }
        node.scheduleBuffer(song)
        try engine.start()
        node.play()
        var all: [Float] = []
        let piece = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        while all.count < frames {
            XCTAssertEqual(try engine.renderOffline(1024, to: piece), .success)
            all += UnsafeBufferPointer(start: piece.floatChannelData![0], count: Int(piece.frameLength))
        }
        engine.stop()
        return all
    }

    private let places = Equalizer.centres.dropLast() + [90, 180, 700, 3000, 6000, 10_000]

    func testWhatIsHeardIsWhatTheSlidersSay() throws {
        for look in Equalizer.builtIn {
            var eq = Equalizer()
            eq.on = true
            eq.pick(look.id)
            let shaper = SoundShaper()
            shaper.set(eq, comparing: false, rate: 48_000)
            let heard = try measured(shaper, at: Array(places)), wanted = places.map { Equalizer.response(eq.filters, at: $0) }
            print("TEST measured", look.id, zip(places, zip(heard, wanted)).map { "\(Int($0)): \(($1.0 * 100).rounded() / 100) for \(($1.1 * 100).rounded() / 100)" })
            for (hz, (h, w)) in zip(places, zip(heard, wanted)) { XCTAssertEqual(h, w, accuracy: 0.05, "\(look.name) at \(hz) Hz") }
        }
    }

    func testBassAndTreble() throws {
        for (bass, treble) in [(6.0, 0.0), (-6, 0), (0, 6), (0, -6), (3, 3)] {
            var eq = Equalizer()
            eq.on = true
            eq.setBass(bass)
            eq.setTreble(treble)
            let shaper = SoundShaper()
            shaper.set(eq, comparing: false, rate: 48_000)
            let heard = try measured(shaper, at: Array(places)), wanted = places.map { Equalizer.response(eq.filters, at: $0) }
            print("TEST measured bass \(bass) treble \(treble)", zip(places, zip(heard, wanted)).map { "\(Int($0)): \(($1.0 * 100).rounded() / 100) for \(($1.1 * 100).rounded() / 100)" })
            for (hz, (h, w)) in zip(places, zip(heard, wanted)) { XCTAssertEqual(h, w, accuracy: 0.05, "Bass \(bass), Treble \(treble) at \(hz) Hz") }
        }
    }

    func testComparingPlaysTheSongFlatAndAsLoud() throws {
        var eq = Equalizer()
        eq.on = true
        eq.pick("bass")
        let shaper = SoundShaper()
        shaper.set(eq, comparing: true, rate: 48_000)
        for heard in try measured(shaper, at: Array(places)) { XCTAssertEqual(heard, eq.compareLevel, accuracy: 0.1) }
    }

    /// A loud song with everything up stays within what a phone can play, and a quiet one isn't touched by the limiter.
    func testABoostDoesntClip() throws {
        var eq = Equalizer()
        eq.on = true
        for band in 0..<10 { eq.setBand(band, 12) }
        let shaper = SoundShaper()
        shaper.set(eq, comparing: false, rate: 48_000)
        let loud = try out(of: shaper, rate: 48_000, frames: 48_000) { 0.9 * sin(2 * .pi * 500 * Float($0) / 48_000) }
        let peak = loud.dropFirst(4800).map(abs).max() ?? 0
        print("TEST measured peak", peak)
        XCTAssertLessThanOrEqual(peak, Limiter.ceiling)
        XCTAssertGreaterThan(peak, 0.85)
    }

    /// The volume boost works alone: the equalizer is off, and whatever it is set to isn't heard.
    func testTheVolumeBoostWithoutTheEqualizer() throws {
        var eq = Equalizer()
        eq.pick("bass")
        eq.on = false
        let song = { (n: Int) -> Float in 0.1 * sin(2 * .pi * 500 * Float(n % 96) / 48_000) }
        for (db, times) in [(6, Float(1.9953)), (10, 3.1623)] {
            let shaper = SoundShaper()
            shaper.set(eq, comparing: false, boost: db, rate: 48_000)
            let heard = try out(of: shaper, rate: 48_000, frames: 48_000, song), late = Int((shaper.limiter.auAudioUnit.latency * 48_000).rounded())
            print("TEST boost \(db) dB:", heard.dropFirst(9600).map(abs).max() ?? 0, "from 0.1")
            for n in stride(from: 9600, to: 47_000, by: 7) { XCTAssertEqual(heard[n + late], song(n) * times, accuracy: 0.001) }
        }
        let shaper = SoundShaper()
        shaper.set(eq, comparing: false, boost: 10, rate: 48_000)
        let loud = try out(of: shaper, rate: 48_000, frames: 48_000) { song($0) * 9 }
        XCTAssertLessThanOrEqual(loud.map(abs).max() ?? 2, Limiter.ceiling)
    }

    func testASongIsLeftAloneWhereNothingIsTooLoud() throws {
        let shaper = SoundShaper()
        shaper.set(Equalizer(), comparing: false, rate: 48_000)
        let song = { (n: Int) -> Float in 0.8 * sin(2 * .pi * 500 * Float(n % 96) / 48_000) }
        let heard = try out(of: shaper, rate: 48_000, frames: 48_000, song), late = Int((shaper.limiter.auAudioUnit.latency * 48_000).rounded())
        XCTAssertEqual(late, 245)
        for n in stride(from: 4800, to: 47_000, by: 7) { XCTAssertEqual(heard[n + late], song(n), accuracy: 0.0005) }
    }

    func testASongOfALowRateHasNoHighestBands() throws {
        var eq = Equalizer()
        eq.on = true
        eq.setBand(9, 12)
        let shaper = SoundShaper()
        shaper.set(eq, comparing: false, rate: 22_050)
        XCTAssertEqual(shaper.filters.bands.map(\.bypass), [Bool](repeating: false, count: 9) + [true, false, false])
        for heard in try measured(shaper, at: [100, 1000, 8000], rate: 22_050) { XCTAssertEqual(heard, 0, accuracy: 1.5) }
    }

    // MARK: In the player

    private func wait(_ seconds: Double = 12, for what: String, _ met: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !met() {
            guard Date() < end else { return XCTFail("Waited \(seconds) s for: \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testTheSongGoesOnWhenTheBoostComesAndGoes() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), library = Library(folder: folder), player = Player(library: library, rule: PlaybackTests.rule)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "boost-tests"))
        defaults.removePersistentDomain(forName: "boost-tests")
        let sound = Sound(player: player, defaults: defaults)
        defer {
            player.pause()
            try? FileManager.default.removeItem(at: folder)
        }
        await library.add([try XCTUnwrap(Bundle(for: Self.self).url(forResource: "tagged.flac", withExtension: nil))])
        XCTAssertEqual(sound.boost, 0, "off at first")
        player.play(library.tracks)
        try await wait(for: "the song to begin") { player.heard > 0.2 }
        XCTAssertFalse(player.isShaped)
        // A finger goes up, down to 0 and lets go there: only then does the song leave the way through the boost.
        sound.setBoost(4, isHeld: true)
        XCTAssertTrue(player.isShaped && player.isPlaying)
        sound.setBoost(0, isHeld: true)
        XCTAssertTrue(player.isShaped)
        sound.setBoost(0)
        XCTAssertFalse(player.isShaped)
        // The equalizer's switch and its Reset leave it alone.
        sound.setBoost(14)
        XCTAssertEqual(sound.boost, 10)
        sound.setOn(true)
        sound.edit { $0.reset() }
        sound.setOn(false)
        XCTAssertEqual(sound.boost, 10)
        XCTAssertTrue(player.isShaped && player.isPlaying)
        try await wait(for: "the song to go on") { player.heard > 0.6 }
        try await wait(for: "the end") { !player.isPlaying }
        XCTAssertEqual(Sound(player: player, defaults: defaults).boost, 10, "the next run has it")
    }

    func testTheSongGoesOnWhenTheEqualizerComesAndGoes() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), library = Library(folder: folder), player = Player(library: library, rule: PlaybackTests.rule)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "sound-tests"))
        defaults.removePersistentDomain(forName: "sound-tests")
        let sound = Sound(player: player, defaults: defaults)
        defer {
            player.pause()
            try? FileManager.default.removeItem(at: folder)
        }
        await library.add(try ["tagged.flac", "tagged.m4a"].map { try XCTUnwrap(Bundle(for: Self.self).url(forResource: $0, withExtension: nil), $0) })
        XCTAssertFalse(sound.equalizer.on)
        player.play(library.tracks)
        let first = try XCTUnwrap(player.current?.title)
        try await wait(for: "the song to begin") { player.heard > 0.3 }
        // Changing anything turns it on.
        sound.edit { $0.pick("bass") }
        XCTAssertTrue(sound.equalizer.on && player.isPlaying)
        XCTAssertGreaterThan(player.heard, 0.25)
        try await wait(for: "the song to go on with it") { player.heard > 0.7 }
        sound.compare(true)
        XCTAssertTrue(sound.isComparing)
        player.setSpeed(1.25)
        sound.setOn(false)
        XCTAssertFalse(sound.isComparing)
        XCTAssertTrue(player.isPlaying)
        XCTAssertEqual(player.current?.title, first)
        // Off, there is nothing to compare.
        sound.compare(true)
        XCTAssertFalse(sound.isComparing)
        sound.setOn(true)
        try await wait(for: "the next song") { player.current?.title != first && player.position > 0.1 }
        try await wait(for: "the end") { !player.isPlaying }

        // The next run has it as it was.
        sound.edit { $0.save(as: "Mine") }
        let next = Sound(player: player, defaults: defaults)
        XCTAssertEqual(next.equalizer, sound.equalizer)
        XCTAssertEqual(next.equalizer.savedLook?.name, "Mine")
        next.rename(try XCTUnwrap(next.equalizer.look), "Ours")
        XCTAssertEqual(next.equalizer.savedLook?.name, "Ours")
        next.delete(try XCTUnwrap(next.equalizer.look))
        XCTAssertEqual(next.equalizer.look, "bass")
    }
}
