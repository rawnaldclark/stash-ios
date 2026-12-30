import XCTest
@testable import StashKit

final class TuningTests: XCTestCase {
    private let english = Locale(identifier: "en_US"), german = Locale(identifier: "de_DE")

    func testAPitchIsKeptToATenthWithinItsRange() {
        XCTAssertEqual(Tuning.sane(431.55), 431.6)
        XCTAssertEqual(Tuning.sane(100), 392)
        XCTAssertEqual(Tuning.sane(1_000), 494)
        XCTAssertEqual(Tuning.sane(.nan), 440)
        XCTAssertFalse(Tuning.isRetuned(440.04))
        XCTAssertTrue(Tuning.isRetuned(440.1))
        XCTAssertEqual(Tuning.cents(432), -31.77, accuracy: 0.01)
        XCTAssertEqual(Tuning.cents(444), 15.67, accuracy: 0.01)
    }

    func testASongIsMovedFromItsOwnTuning() {
        let sharp = SongTuning.off(7.85)
        XCTAssertEqual(sharp.hz, 442, accuracy: 0.01)
        XCTAssertEqual(Tuning.shift(to: 432, from: sharp), -39.62, accuracy: 0.01)
        XCTAssertEqual(Tuning.shift(to: 432, from: .off(-31.77)), 0, accuracy: 0.01)
        // One that isn't known counts as a standard recording. At standard nothing is moved.
        XCTAssertEqual(Tuning.shift(to: 432, from: .unmeasured), -31.77, accuracy: 0.01)
        XCTAssertEqual(Tuning.shift(to: 432, from: .none), -31.77, accuracy: 0.01)
        XCTAssertEqual(Tuning.shift(to: 440, from: sharp), 0)
        XCTAssertEqual(SongTuning.of(12, 0.2, isMeasured: true), .none)
        XCTAssertEqual(SongTuning.of(nil, nil, isMeasured: true), .none)
        XCTAssertEqual(SongTuning.of(nil, nil, isMeasured: false), .unmeasured)
        XCTAssertEqual(SongTuning.of(12, 0.4, isMeasured: true), .off(12))
    }

    func testTheWords() {
        XCTAssertEqual(Tuning.name(440, english), "Standard")
        XCTAssertEqual(Tuning.name(432, english), "A = 432 Hz")
        XCTAssertEqual(Tuning.name(431.5, german), "A = 431,5 Hz")
        XCTAssertEqual(Tuning.offset(432, english), "31.8 cents lower")
        XCTAssertEqual(Tuning.offset(494, english), "200.4 cents higher")
        XCTAssertEqual(Tuning.offset(440, english), "Standard pitch, as recorded")
        XCTAssertEqual(Tuning.presets.map { Tuning.label($0, english) }, ["440 · Standard", "432", "444 · C = 528", "442", "415 · Baroque"])
        XCTAssertNil(SongTuning.unmeasured.line(at: 440))
        XCTAssertNil(SongTuning.none.line(at: 440))
        XCTAssertEqual(SongTuning.off(7.85).line(at: 440, english), "This song was recorded at A = 442 Hz.")
        XCTAssertEqual(SongTuning.off(7.85).line(at: 432, english), "This song was recorded at A = 442 Hz. Shifted 39.6 cents lower.")
        XCTAssertEqual(SongTuning.off(-31.6).line(at: 432, english), "This song is already at A = 432 Hz. Not shifted.")
        XCTAssertTrue(SongTuning.unmeasured.line(at: 432)?.contains("hasn't been measured yet") == true)
        XCTAssertTrue(SongTuning.none.line(at: 432)?.contains("couldn't be measured") == true)
    }

    func testAValueOfOnesOwn() {
        for fine in ["", "4", "432", "431.5", "431,5", "432.", "٤٣٢", "431٫5"] { XCTAssertEqual(Tuning.typed(fine), fine) }
        for wrong in ["4321", "431.55", "4a", "-4", "4.3.2", " "] { XCTAssertNil(Tuning.typed(wrong), wrong) }
        XCTAssertEqual(Tuning.parse("431,5", english).sets, 431.5)
        XCTAssertEqual(Tuning.parse("٤٣٢", english).sets, 432)
        XCTAssertEqual(Tuning.parse("431.5", english).note, "33.8 cents lower")
        XCTAssertNil(Tuning.parse("", english).sets)
        XCTAssertEqual(Tuning.parse("", english).note, "Any value from 392 to 494 Hz")
        XCTAssertNil(Tuning.parse(".", english).sets)
        XCTAssertEqual(Tuning.parse(".", english).note, "Type a number, like 432 or 431.5")
        XCTAssertEqual(Tuning.parse("100", english).sets, 392)
        XCTAssertEqual(Tuning.parse("100", english).note, "Sets 392 Hz, the lowest")
        XCTAssertEqual(Tuning.parse("999", english).note, "Sets 494 Hz, the highest")
    }

    func testWhatLeavesStash() throws {
        func out(_ cents: Double, _ sure: Double = 1, at hz: Double = 432) -> OutputTuning? { OutputTuning(.init(cents: cents, confidence: sure, peaks: 9), at: hz) }
        let right = try XCTUnwrap(out(-30))
        XCTAssertTrue(right.isRight)
        XCTAssertEqual(right.line(english), "Measured at the output: A = 432.4 Hz")
        let wrong = try XCTUnwrap(out(0))
        XCTAssertFalse(wrong.isRight)
        XCTAssertEqual(wrong.line(english), "Measured at the output: A = 440 Hz, 31.8 cents off")
        // A tuning is known only within a semitone: 49 and -49 are two apart.
        XCTAssertEqual(try XCTUnwrap(out(49, at: 427.6)).off, 49 - Tuning.cents(427.6) - 100, accuracy: 0.01)
        XCTAssertNil(out(-30, 0.2))
        XCTAssertNil(out(-30, at: 440))
    }

    func testWhatIsMeasuredIsKept() async throws {
        let path = NSTemporaryDirectory() + "stash-\(UUID().uuidString).db"
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try LibraryStore(path: path)
        func file(_ n: Int) throws -> Int64 { try store.add(Track(title: "\(n)", artist: "A", durationMs: 1, fileName: "\(n).m4a", format: "m4a", addedAt: Date())).id }
        let (a, b, c) = (try file(1), try file(2), try file(3)), song = try store.file(RemoteTrack(id: "s", title: "S", artists: ["A"]), of: "spotify")
        let book = try TuningBook(path: path)
        var next = try await book.next(after: 0)
        XCTAssertEqual(next, a)
        var now = try await book.keep(.init(cents: -31.8, confidence: 0.9, peaks: 5), for: a)
        XCTAssertEqual(now, .off(-31.8))
        now = try await book.keep(nil, for: b)
        XCTAssertEqual(now, .none)
        try await book.keep(.init(cents: 12, confidence: 0.1, peaks: 5), for: -song)
        next = try await book.next(after: 0)
        XCTAssertEqual(next, c)
        let all = try await TuningBook(path: path).all()
        XCTAssertEqual(all, [a: .off(-31.8), b: .none, -song: .none])
    }
}

/// The measuring, with made music whose tuning is known (Android's own cases).
final class TuningMeterTests: XCTestCase {
    private let rate = 22_050
    private func cents(_ hz: Double) -> Double { 1200 * log2(hz / 440) }
    private func apart(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 100)
        return d > 50 ? 100 - d : d
    }
    private func read(_ samples: [Float], _ rate: Int? = nil) -> TuningMeter.Reading {
        let meter = TuningMeter(rate: Double(rate ?? self.rate))
        meter.take(samples)
        return meter.reading
    }
    private func check(_ name: String, _ hz: Double, _ samples: [Float], within: Double, line: UInt = #line) {
        let found = read(samples)
        XCTAssertLessThan(apart(found.cents, cents(hz)), within, "\(name) at \(hz)", line: line)
        XCTAssertTrue(found.isSure, "\(name) at \(hz): \(found.confidence)", line: line)
    }

    func testATone() { for hz in [428.0, 432, 440, 444.5, 452] { check("tone", hz, Synth(rate, hz, 1).tone(8), within: 2) } }
    func testASong() { for hz in [428.0, 432, 436, 440, 442, 452] { check("song", hz, Synth(rate, hz, 2).song(10), within: 2) } }

    func testDrumsVibratoAndPianoStrings() {
        for hz in [428.0, 442] {
            var synth = Synth(rate, hz, 3)
            check("with drums and noise", hz, Synth.mix(synth.song(10), Synth.mix(synth.drums(10), synth.noise(10), 0.06), 0.8), within: 5)
            check("a voice with vibrato", hz, Synth(rate, hz, 4, vibrato: 25).song(10), within: 5)
            check("stretched partials", hz, Synth(rate, hz, 5, stiffness: 0.0004).song(10), within: 5)
        }
    }

    func testOtherSampleRates() {
        for rate in [44_100, 96_000] {
            let found = read(Synth(rate, 432, 7).song(6), rate)
            XCTAssertLessThan(apart(found.cents, cents(432)), 2, "\(rate)")
            XCTAssertTrue(found.isSure, "\(rate): \(found.confidence)")
        }
    }

    func testPieceByPieceItReadsTheSame() {
        let song = Synth(rate, 436, 12).song(9), meter = TuningMeter(rate: Double(rate))
        XCTAssertFalse(meter.reading.isSure)
        for at in stride(from: 0, to: song.count, by: 1_000) { meter.take(Array(song[at..<min(at + 1_000, song.count)])) }
        XCTAssertEqual(meter.reading, read(song))
        XCTAssertEqual(meter.seconds, 9, accuracy: 0.01)
    }

    func testASemitoneDownIsOnTheGrid() { XCTAssertLessThan(apart(read(Synth(rate, 415.3047, 8).song(10)).cents, 0), 2) }

    func testWhatHasNoPitchIsNotMeasured() {
        var synth = Synth(rate, 440, 9)
        for (name, sound) in [("noise", synth.noise(12)), ("drums", synth.drums(12)), ("a slide", synth.slide(12))] { XCTAssertFalse(read(sound).isSure, name) }
        XCTAssertEqual(read([Float](repeating: 0, count: rate * 3)).confidence, 0)
        XCTAssertEqual(read([Float](repeating: 0.5, count: 100)).confidence, 0)
        // Two seconds of a song are too few to be believed.
        XCTAssertFalse(read(Synth(rate, 432, 10).song(1)).isSure)
    }
}

/// Made sound on an even grid at a pitch.
private struct Synth {
    let rate: Int, a: Double
    var vibrato = 0.0, stiffness = 0.0
    private var seed: UInt64

    init(_ rate: Int, _ a: Double, _ seed: UInt64, vibrato: Double = 0, stiffness: Double = 0) {
        self.rate = rate; self.a = a; self.seed = seed; self.vibrato = vibrato; self.stiffness = stiffness
    }

    private mutating func random() -> Double {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
    private func pitch(_ note: Int) -> Double { a * pow(2, Double(note - 69) / 12) }
    private func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * Double(rate))) }

    private mutating func note(_ out: inout [Float], _ hz: Double, at: Double, for length: Double, _ gain: Double, partials: Int = 5, decay: Double = 1.5, vibrato: Double = 0) {
        let from = Int(at * Double(rate)), count = min(Int(length * Double(rate)), out.count - from), wave = 5 + random()
        let phases = (0..<partials).map { _ in random() * 2 * .pi }
        guard count > 0 else { return }
        out.withUnsafeMutableBufferPointer { out in
            for h in 1...partials {
                let f = hz * Double(h) * (1 + stiffness * Double(h * h)).squareRoot(), strength = gain / pow(Double(h), 1.2)
                guard f < Double(rate) / 2.2 else { break }
                var turn = phases[h - 1]
                for i in 0..<count {
                    let t = Double(i) / Double(rate)
                    let bend = vibrato == 0 ? 1 : pow(2, vibrato * sin(2 * .pi * wave * t) / 1200)
                    turn += 2 * .pi * f * bend / Double(rate)
                    let shape = min(1, t / 0.02) * exp(-decay * t / length) * min(1, (length - t) / 0.03)
                    out[from + i] += Float(sin(turn) * shape * strength)
                }
            }
        }
    }

    func tone(_ seconds: Double) -> [Float] {
        var copy = self, out = silence(seconds)
        copy.note(&out, pitch(69), at: 0, for: seconds, 0.5, partials: 1, decay: 0)
        return out
    }

    /// Four chords round and round, a bass below and a melody above, in some major key.
    func song(_ seconds: Double) -> [Float] {
        var me = self, out = silence(seconds)
        let key = 48 + Int(me.random() * 12), scale = [0, 2, 4, 5, 7, 9, 11], degrees = [0, 5, 3, 4]
        var bar = 0
        while Double(bar) * 2 < seconds {
            let t = Double(bar) * 2, d = degrees[bar % 4], root = scale[d]
            for step in [0, 2, 4] { me.note(&out, pitch(key + 12 + scale[(d + step) % 7] + (d + step >= 7 ? 12 : 0)), at: t, for: 2, 0.12) }
            for beat in 0..<4 { me.note(&out, pitch(key - 12 + root), at: t + Double(beat) / 2, for: 0.45, 0.2, partials: 4) }
            for beat in 0..<8 where me.random() > 0.25 {
                me.note(&out, pitch(key + 24 + scale[Int(me.random() * 7)]), at: t + Double(beat) / 4, for: 0.25, 0.1, partials: 4, vibrato: vibrato)
            }
            bar += 1
        }
        return out
    }

    mutating func noise(_ seconds: Double) -> [Float] { silence(seconds).map { _ in Float(random() * 2 - 1) * 0.5 } }

    /// A burst of noise that dies away, twice a second.
    mutating func drums(_ seconds: Double) -> [Float] {
        var out = silence(seconds)
        for i in out.indices {
            let t = (Double(i) / Double(rate)).truncatingRemainder(dividingBy: 0.5)
            out[i] = Float((random() * 2 - 1) * exp(-t * 30) * 0.7)
        }
        return out
    }

    /// A tone that never holds still: up two octaves and down again every four seconds.
    func slide(_ seconds: Double) -> [Float] {
        var out = silence(seconds), turn = 0.0
        for i in out.indices {
            let t = Double(i) / Double(rate)
            turn += 2 * .pi * 220 * pow(2, 1 + sin(2 * .pi * t / 4)) / Double(rate)
            out[i] = Float(sin(turn) * 0.4)
        }
        return out
    }

    static func mix(_ a: [Float], _ b: [Float], _ gain: Float) -> [Float] { zip(a, b).map { $0 + $1 * gain } }
}
