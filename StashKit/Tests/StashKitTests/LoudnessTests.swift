import XCTest
@testable import StashKit

final class LoudnessTests: XCTestCase {
    private func measured(_ seconds: Double, rate: Double = 48_000, channels: Int = 2, _ wave: (Double) -> Double) -> Loudness? {
        var meter = LoudnessMeter(rate: rate, channels: channels)
        let samples = (0..<Int(seconds * rate)).map { Float(wave(Double($0) / rate)) }
        // In pieces of an odd size, as a file is read.
        for from in stride(from: 0, to: samples.count, by: 4_099) {
            samples[from..<min(samples.count, from + 4_099)].withUnsafeBufferPointer { piece in meter.take(Array(repeating: piece, count: channels)) }
        }
        return meter.result
    }
    private func tone(_ hz: Double, _ decibels: Double) -> (Double) -> Double { { pow(10, decibels / 20) * sin(2 * .pi * hz * $0) } }

    /// EBU Tech 3341's first signals.
    func testATonesLoudnessIsItsLevel() throws {
        for rate in [44_100.0, 48_000, 96_000, 192_000] {
            let loud = try XCTUnwrap(measured(4, rate: rate, tone(1000, -23)))
            XCTAssertEqual(loud.lufs, -23, accuracy: 0.1, "at \(rate) Hz")
            XCTAssertEqual(loud.peak, -23, accuracy: 0.2)
        }
        XCTAssertEqual(try XCTUnwrap(measured(4, tone(1000, -33))).lufs, -33, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(measured(4, channels: 1, tone(1000, -23))).lufs, -26, accuracy: 0.1, "one channel is half the sound")
    }

    func testQuietPartsDontCount() throws {
        // Tech 3341's third: 10 s at -36, 60 s at -23, 10 s at -36.
        let song = try XCTUnwrap(measured(40, rate: 44_100) { t in tone(1000, t < 5 || t >= 35 ? -36 : -23)(t) })
        XCTAssertEqual(song.lufs, -23, accuracy: 0.1)
        let withSilence = try XCTUnwrap(measured(20) { t in t < 10 ? 0 : tone(1000, -20)(t) })
        XCTAssertEqual(withSilence.lufs, -20, accuracy: 0.1)
    }

    func testAPeakBetweenTwoSamplesIsFound() throws {
        // A quarter of the rate, an eighth of a turn late: no sample is above 0.707.
        let loud = try XCTUnwrap(measured(2) { t in sin(2 * .pi * 12_000 * t + .pi / 4) })
        XCTAssertEqual(loud.peak, 0, accuracy: 0.35)
    }

    func testSilenceAndASnippetHaveNone() {
        XCTAssertNil(measured(5) { _ in 0 })
        XCTAssertNil(measured(0.3, tone(1000, -10)))
    }

    /// Android's computeGain.
    func testTheGainKeepsToItsLimits() {
        XCTAssertEqual(Loudness(lufs: -8, peak: 0).gain, -6)
        XCTAssertEqual(Loudness(lufs: -20, peak: -12).gain, 6)
        XCTAssertEqual(Loudness(lufs: -20, peak: -3).gain, 2, "its peak stays under -1")
        XCTAssertEqual(Loudness(lufs: -40, peak: -30).gain, 12)
        XCTAssertEqual(Loudness(lufs: 5, peak: 0).gain, -15)
        XCTAssertEqual(Loudness(lufs: -14, peak: 0.5).gain, -1.5, "one that is over the top comes down for it")
        XCTAssertEqual(Loudness(lufs: -20, peak: -12).factor, 1.9953, accuracy: 0.0001)
    }

    func testEachSongIsMeasuredOnce() async throws {
        let path = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).db").path(percentEncoded: false)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let store = try LibraryStore(path: path)
        let songs = try store.addAll((1...3).map { Track(title: "\($0)", artist: "Ann", durationMs: 1000, fileName: "\($0).flac") })
        let book = try LoudnessBook(path: path)
        let first = try await book.next(after: 0)
        XCTAssertEqual(first?.file, "1.flac")
        try await book.keep(Loudness(lufs: -9.5, peak: -0.1), for: songs[0].id)
        try await book.keep(nil, for: songs[1].id)
        let next = try await book.next(after: 0), after = try await book.next(after: songs[2].id), counts = try await book.counts(), all = try await book.all()
        XCTAssertEqual(next?.id, songs[2].id)
        XCTAssertNil(after)
        XCTAssertEqual(counts.all, 3)
        XCTAssertEqual(counts.left, 1)
        XCTAssertEqual(all, [songs[0].id: Loudness(lufs: -9.5, peak: -0.1)])
        let isTried = try await book.isMeasured(songs[1].id)
        XCTAssertTrue(isTried)
        XCTAssertEqual(try store.tracks().count, 3)
    }

    func testHowLongASongTakes() {
        let noise = (0..<44_100 * 30).map { _ in Float.random(in: -0.8...0.8) }, start = Date()
        var meter = LoudnessMeter(rate: 44_100, channels: 2)
        noise.withUnsafeBufferPointer { meter.take([$0, $0]) }
        print("TEST thirty seconds took", Date().timeIntervalSince(start), meter.result as Any)
    }
}
