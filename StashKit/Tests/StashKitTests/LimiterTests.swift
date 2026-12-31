import Foundation
import XCTest
@testable import StashKit

/// Android's own checks of its limiter.
final class LimiterTests: XCTestCase {
    private let rate = 44_100

    private func limiter(_ rate: Double = 44_100, channels: Int = 1) -> Limiter {
        let limiter = Limiter()
        limiter.configure(rate: rate, channels: channels)
        return limiter
    }

    /// What comes out for [sound], a list for each channel, in pieces of [piece] frames, with the limiter's delay of silence behind it.
    private func run(_ limiter: Limiter, _ sound: [[Float]], piece: Int = 480) -> [[Float]] {
        let frames = sound[0].count + limiter.delay
        let all = sound.map { channel -> UnsafeMutablePointer<Float> in
            let all = UnsafeMutablePointer<Float>.allocate(capacity: frames)
            all.initialize(repeating: 0, count: frames)
            for (n, value) in channel.enumerated() { all[n] = value }
            return all
        }
        defer { all.forEach { $0.deallocate() } }
        for at in stride(from: 0, to: frames, by: piece) { limiter.process(frames: min(piece, frames - at)) { all[$0] + at } }
        return all.map { Array(UnsafeBufferPointer(start: $0, count: frames)) }
    }

    private func tone(_ size: Float, _ hz: Double, frames: Int? = nil) -> [Float] { (0..<(frames ?? rate)).map { size * Float(sin(2 * .pi * hz * Double($0) / Double(rate))) } }

    private func db(_ ratio: Float) -> Double { 20 * log10(Double(ratio)) }

    func testUnderTheCeilingItIsADelayBitForBit() {
        let limiter = limiter(), sound = tone(0.88, 997), out = run(limiter, [sound])[0]
        XCTAssertGreaterThan(limiter.delay, 0)
        XCTAssertEqual(Array(out[limiter.delay...]), sound)
        XCTAssertEqual(Array(out[..<limiter.delay]), [Float](repeating: 0, count: limiter.delay))
    }

    /// Android's volume boost: everything that much louder, and what doesn't fit is the limiter's.
    func testABoostMakesItLouderAndNeverClips() {
        let quiet = limiter(channels: 2), sound = tone(0.1, 440)
        quiet.boost(to: VolumeBoost.factor(10))
        let out = run(quiet, [sound, sound.map { -$0 }]), late = quiet.delay
        XCTAssertEqual(Array(out[0][..<late]), [Float](repeating: 0, count: late))
        // Whole after 120 ms, on both sides alike.
        for n in stride(from: rate / 5, to: rate - 1, by: 97) {
            XCTAssertEqual(out[0][n + late], sound[n] * 3.1623, accuracy: 0.0001)
            XCTAssertEqual(out[1][n + late], -out[0][n + late])
        }
        // It got there without a step.
        XCTAssertLessThan(zip(out[0].dropFirst(late), out[0].dropFirst(late + 1)).prefix(rate / 5).map { abs($1 - $0) }.max()!, 0.1 * 3.17 * Float(2 * .pi * 440 / Double(rate)) * 1.05)

        let loud = limiter()
        loud.boost(to: VolumeBoost.factor(10))
        let most = run(loud, [tone(0.9, 440)])[0]
        XCTAssertLessThanOrEqual(most.map(abs).max()!, Limiter.ceiling)
        XCTAssertGreaterThan(most[(rate / 2)...].map(abs).max()!, Limiter.ceiling * 0.97)
    }

    func testABoostHoldsFromSongToSongAndLeavesNothingBehind() {
        let limiter = limiter(), sound = tone(0.1, 440)
        limiter.boost(to: 2)
        _ = run(limiter, [sound])
        // Another song, of another rate: it begins as loud as the last one was.
        limiter.configure(rate: 48_000, channels: 1)
        var out = run(limiter, [sound])[0]
        for n in stride(from: 1, to: 2000, by: 7) { XCTAssertEqual(out[n + limiter.delay], sound[n] * 2, accuracy: 0.00001) }
        // Off again, not a sample is touched.
        limiter.boost(to: 1)
        _ = run(limiter, [sound])
        limiter.reset()
        out = run(limiter, [sound])[0]
        XCTAssertEqual(Array(out[limiter.delay...]), sound)
        // Out of the way for a while, and back with another boost: up from where the song was, and not down from the last one.
        limiter.boost(to: 3)
        _ = run(limiter, [sound])
        limiter.comesIn()
        limiter.boost(to: 1.5)
        limiter.reset()
        out = run(limiter, [[Float](repeating: 0.1, count: rate)])[0]
        XCTAssertEqual(out[limiter.delay + 1], 0.1, accuracy: 0.0002)
        XCTAssertEqual(out[(limiter.delay + 1)...].max()!, 0.15, accuracy: 0.00001)
    }

    func testTheSizeOfThePiecesChangesNothing() {
        let sound = tone(1.6, 220)
        XCTAssertEqual(run(limiter(), [sound], piece: 1), run(limiter(), [sound], piece: 2048))
        for rate in [44_100.0, 192_000] { XCTAssertEqual(Double(limiter(rate).delay) * 1000 / rate, 5, accuracy: 1) }
    }

    func testNothingComesOutOverTheCeiling() {
        // Quiet, then full scale times four from one sample to the next: the hardest thing to catch.
        let sound = zip(tone(0.1, 440), tone(4, 440)).enumerated().map { $0.offset < rate / 2 ? $0.element.0 : $0.element.1 }
        let out = run(limiter(), [sound])[0]
        XCTAssertLessThanOrEqual(out.map(abs).max()!, Limiter.ceiling)
        // It isn't clipped to get there, and it stays as loud as it may be.
        let loud = out[(rate * 3 / 4)..<rate]
        let flat = loud.filter { abs($0) > Limiter.ceiling * 0.999 }.count
        XCTAssertLessThan(flat, loud.count / 10)
        XCTAssertGreaterThan(loud.map(abs).max()!, Limiter.ceiling * 0.97)
    }

    func testOneHitIsOneShortDip() {
        var sound = [Float](repeating: 0.5, count: rate * 3)
        sound[rate / 2] = 1.782
        let limiter = limiter(), out = run(limiter, [sound])[0], at = rate / 2 + limiter.delay
        XCTAssertEqual(out[at], Limiter.ceiling, accuracy: 0.001)
        // It glides down to the hit and back, and hadn't begun a look-ahead before it.
        let around = ((at - rate / 10)..<(out.count - 1 - limiter.delay)).filter { $0 != at && $0 + 1 != at }
        let steps = around.map { n -> Float in abs(out[n + 1] - out[n]) }
        XCTAssertLessThan(steps.max()!, 0.25 / Float(limiter.delay / 4))
        XCTAssertEqual(out[at - limiter.delay - 8], 0.5)
        XCTAssertGreaterThan(db(out[at + rate / 10] / 0.5), -1.5)
        XCTAssertGreaterThan(db(out[at + rate * 2] / 0.5), -0.15)
    }

    func testHitsThatKeepComingAreTurnedDownAndLeftThere() {
        var sound = [Float](repeating: 0.5, count: rate * 2)
        for at in stride(from: 0, to: sound.count, by: rate * 60 / 1000) { sound[at] = 1.41 }
        let limiter = limiter(), out = run(limiter, [sound])[0]
        let between = ((rate * 3 / 2 + limiter.delay)..<(rate * 2)).filter { sound[$0 - limiter.delay] == 0.5 }.map { db(out[$0] / 0.5) }
        XCTAssertLessThan(between.max()!, -1)
        XCTAssertLessThan(between.max()! - between.min()!, 3)
        XCTAssertLessThanOrEqual(out.map(abs).max()!, Limiter.ceiling)
    }

    func testItLooksBetweenTheSamples() {
        // A quarter of the rate, 45 degrees off: every sample is 0.707 of the wave's real height.
        let sound = (0..<rate).map { n -> Float in 1.2 * Float(sin(Double(n) * .pi / 2 + .pi / 4)) }
        XCTAssertLessThan(sound.map(abs).max()!, Limiter.ceiling)
        let out = run(limiter(), [sound])[0]
        let height = out[(rate / 2)..<(rate / 2 + 2000)].map(abs).max()! * Float(2).squareRoot()
        XCTAssertEqual(db(height / Limiter.ceiling), 0, accuracy: 0.5)
    }

    func testBothSidesAreTurnedDownTogether() {
        let limiter = limiter(channels: 2), out = run(limiter, [tone(1.6, 300), [Float](repeating: 0.2, count: rate)])
        XCTAssertLessThan(out[1][rate / 2 + limiter.delay], 0.2 * 0.7)
        XCTAssertLessThanOrEqual(out.joined().map(abs).max()!, Limiter.ceiling)
    }

    func testAResetEmptiesIt() {
        let limiter = limiter()
        _ = run(limiter, [[Float](repeating: 2, count: rate)])
        limiter.reset()
        let out = run(limiter, [[Float](repeating: 0.25, count: 10)])[0]
        XCTAssertEqual(out, [Float](repeating: 0, count: limiter.delay) + [Float](repeating: 0.25, count: 10))
    }

    func testWhatIsNoNumberIsSilence() {
        var sound = [Float](repeating: 0.3, count: 2000)
        sound[1000] = .nan
        sound[1001] = .infinity
        let limiter = limiter(), out = run(limiter, [sound])[0]
        XCTAssertTrue(out.allSatisfy(\.isFinite))
        XCTAssertEqual(out[1000 + limiter.delay], 0)
    }

    func testLoudMusicLeavesNothingBehind() {
        let limiter = limiter(), loud = tone(3, 97)
        for _ in 0..<5 { _ = run(limiter, [loud]) }
        let out = run(limiter, [[Float](repeating: 0.4, count: rate * 14)])[0]
        XCTAssertTrue(out[(rate * 13)..<(rate * 14)].allSatisfy { $0 == 0.4 })
    }
}
