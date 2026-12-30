import Foundation

/// Measures a song's own tuning from its sound (Android's TuningEstimator): how far its notes sit from the twelve-note grid at A = 440 Hz, and how
/// sure that is.
///
/// The sound is brought down to about 11 kHz, and the peaks in the spectrum of each short frame are found to a fraction of a hertz. Only the steady
/// ones count: one that holds its pitch for about half a second, which a played note does, and drums, speech and a singer's slides don't. The
/// distance of each from the nearest note of the grid goes into a round histogram. Music piles up at one distance, the song's tuning; all else
/// spreads evenly. How far the pile stands above the rest, and whether another rivals it, is the confidence. A tuning is known only within a
/// semitone: a song that is a whole one down reads as on the grid, which it is.
///
/// One at a time: it isn't to be shared. It keeps about three kilobytes for each second it has heard.
public final class TuningMeter {
    public struct Reading: Equatable, Sendable {
        /// From -50 until 50; 432 Hz is -31.77.
        public let cents: Double
        /// From 0 to 1.
        public let confidence: Double
        /// How many steady peaks it rests on.
        public let peaks: Int
        public var isSure: Bool { confidence >= TuningMeter.sure }
        public init(cents: Double, confidence: Double, peaks: Int) { self.cents = cents; self.confidence = confidence; self.peaks = peaks }
    }

    /// Below this a song counts as one without a tuning. A piece of a song has to be surer than that to stand for the whole of it: then it is within
    /// three cents (measured by Android's author with 19 songs).
    public static let sure = 0.35, sureOfPiece = 0.7
    /// Such a piece: how many seconds it has, and where in a song it begins.
    public static let piece = 20.0
    public static func pieceStart(of seconds: Double) -> Double { seconds > 0 ? seconds / 4 : 60 }

    private static let lowest = 110.0, highest = 2_000.0
    private static let bins = 400

    private let step: Int, rate: Double, size: Int, hop: Int, low: Int, high: Int
    /// What passes before every [step]th sample is kept, and the last samples that came, as a ring.
    private let taps: [Double]
    private var ring: [Float], heard = 0
    private var frame: [Float], filled = 0
    private let window: [Double], turns: (cos: [Double], sin: [Double])
    private var real: [Double], imaginary: [Double], sizes: [Double]

    private struct Peak { let cents, strength: Double, isOverheard: Bool }
    /// Each frame's strongest peaks, and how strong the strongest was.
    private var frames: [(peaks: [Peak], top: Double)] = []

    public init(rate given: Double) {
        let given = max(1, given)
        step = max(1, Int(given) / 11_025)
        rate = given / Double(step)
        let wanted = max(1_024, Int(rate * 0.4))
        var size = 1
        while size * 2 <= wanted { size *= 2 }
        self.size = size
        hop = size / 8
        let n = Double(size)
        window = (0..<size).map { 0.5 - 0.5 * cos(2 * .pi * Double($0) / n) }
        turns = ((0..<(size / 2)).map { cos(2 * .pi * Double($0) / n) }, (0..<(size / 2)).map { -sin(2 * .pi * Double($0) / n) })
        (real, imaginary, sizes) = ([Double](repeating: 0, count: size), [Double](repeating: 0, count: size), [Double](repeating: 0, count: size / 2))
        low = max(2, Int(Self.lowest * n / rate))
        high = min(size / 2 - 2, Int(Self.highest * n / rate))
        // A windowed sinc: it keeps what is below the highest note that counts, and takes out what would fold back onto it.
        let half = 8 * step, cutoff = 0.4 / Double(step), width = Double(2 * half)
        var taps: [Double] = []
        for i in 0...(2 * half) {
            let x = Double(i - half), turn = 2 * .pi * Double(i) / width
            let sinc = x == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * x) / (.pi * x)
            taps.append(sinc * (0.42 - 0.5 * cos(turn) + 0.08 * cos(2 * turn)))
        }
        let sum = taps.reduce(0, +)
        self.taps = taps.map { $0 / sum }
        ring = [Float](repeating: 0, count: taps.count)
        frame = [Float](repeating: 0, count: size)
    }

    /// How many seconds it has heard.
    public var seconds: Double { Double(heard) / (rate * Double(step)) }

    /// Takes in what comes next: one channel.
    public func take(_ samples: UnsafeBufferPointer<Float>) {
        let count = taps.count, half = count / 2
        for sample in samples {
            guard step > 1 else { heard += 1; push(sample); continue }
            ring[heard % count] = sample
            heard += 1
            // One for every [step] that come in, once the filter has that one in its middle.
            guard heard >= count, (heard - 1 - half) % step == 0 else { continue }
            var value = 0.0, at = heard % count
            taps.withUnsafeBufferPointer { taps in
                ring.withUnsafeBufferPointer { ring in
                    for tap in 0..<count {
                        value += Double(ring[at]) * taps[tap]
                        at += 1
                        if at == count { at = 0 }
                    }
                }
            }
            push(Float(value))
        }
    }

    public func take(_ samples: [Float]) { samples.withUnsafeBufferPointer { take($0) } }

    private func push(_ sample: Float) {
        frame[filled] = sample
        filled += 1
        guard filled == size else { return }
        analyse()
        frame.withUnsafeMutableBufferPointer { frame in for i in 0..<(size - hop) { frame[i] = frame[i + hop] } }
        filled = size - hop
    }

    private func analyse() {
        for i in 0..<size { (real[i], imaginary[i]) = (Double(frame[i]) * window[i], 0) }
        transform()
        var top = 0.0
        for k in (low - 1)...(high + 1) {
            let size = (real[k] * real[k] + imaginary[k] * imaginary[k]).squareRoot()
            sizes[k] = size
            if k >= low, k <= high, size > top { top = size }
        }
        guard top > 0 else { return frames.append(([], 0)) }
        var found: [(hz: Double, size: Double)] = []
        for k in low...high {
            let here = sizes[k]
            // Within about 30 dB of the strongest.
            guard here >= top * 0.03, here > sizes[k - 1], here >= sizes[k + 1] else { continue }
            // Where the peak really is, between two bins: a parabola through the logarithms.
            let a = log(sizes[k - 1] + 1e-12), b = log(here + 1e-12), c = log(sizes[k + 1] + 1e-12), bend = a - 2 * b + c
            let aside = bend == 0 ? 0 : min(max(0.5 * (a - c) / bend, -0.5), 0.5)
            found.append(((Double(k) + aside) * rate / Double(size), here))
        }
        found.sort { $0.size > $1.size }
        let strongest = Array(found.prefix(16))
        frames.append((strongest.map { peak in Peak(cents: 1200 * log2(peak.hz / 440), strength: peak.size / top, isOverheard: Self.isOffGrid(peak, among: strongest)) }, top))
    }

    /// Whether [peak] is one of the overtones of a lower note that sit beside the grid: the third is 2 cents sharp, the fifth 14 flat, the seventh 31
    /// flat. They would pull the answer. Octaves are on it.
    private static func isOffGrid(_ peak: (hz: Double, size: Double), among all: [(hz: Double, size: Double)]) -> Bool {
        for other in all where other.hz < peak.hz * 0.6 && other.size >= peak.size * 0.5 {
            let ratio = peak.hz / other.hz
            for h in [3.0, 5, 6, 7, 9, 10, 11, 12, 13, 14, 15] where abs(ratio - h) < 0.012 * h { return true }
        }
        return false
    }

    /// The Fourier transform of [real] and [imaginary], in place.
    private func transform() {
        let n = size
        real.withUnsafeMutableBufferPointer { re in
            imaginary.withUnsafeMutableBufferPointer { im in
                turns.cos.withUnsafeBufferPointer { cosines in
                    turns.sin.withUnsafeBufferPointer { sines in
                        var j = 0
                        for i in 1..<n {
                            var bit = n >> 1
                            while j & bit != 0 { j ^= bit; bit >>= 1 }
                            j ^= bit
                            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
                        }
                        var length = 2
                        while length <= n {
                            let half = length / 2, stride = n / length
                            var start = 0
                            while start < n {
                                var turn = 0
                                for a in start..<(start + half) {
                                    let b = a + half, c = cosines[turn], s = sines[turn]
                                    let x = re[b] * c - im[b] * s, y = re[b] * s + im[b] * c
                                    re[b] = re[a] - x
                                    im[b] = im[a] - y
                                    re[a] += x
                                    im[a] += y
                                    turn += stride
                                }
                                start += length
                            }
                            length *= 2
                        }
                    }
                }
            }
        }
    }

    // MARK: The answer

    /// What was heard so far reads as. More can follow.
    public var reading: Reading {
        let nothing = Reading(cents: 0, confidence: 0, peaks: 0)
        guard let loudest = frames.map(\.top).max(), loudest > 0, frames.count > 4 else { return nothing }
        var histogram = [Double](repeating: 0, count: Self.bins), peaks = 0, steady = 0
        for f in 2..<(frames.count - 2) {
            // One that is far quieter than the loudest is a gap, or a note dying away: mostly noise.
            guard frames[f].top >= loudest * 0.02 else { continue }
            var counted = false
            for peak in frames[f].peaks where !peak.isOverheard && isSteady(peak.cents, f) {
                let offset = peak.cents - 100 * (peak.cents / 100 + 0.5).rounded(.down)
                histogram[min(max(Int((offset + 50) * 4), 0), Self.bins - 1)] += peak.strength.squareRoot()
                peaks += 1
                counted = true
            }
            if counted { steady += 1 }
        }
        return peaks == 0 ? nothing : Self.read(histogram, peaks, steady)
    }

    /// Whether a peak has one within four cents of it in each of the two frames before and after.
    private func isSteady(_ cents: Double, _ f: Int) -> Bool {
        for other in [f - 2, f - 1, f + 1, f + 2] where !frames[other].peaks.contains(where: { abs($0.cents - cents) < 4 }) { return false }
        return true
    }

    private static func around(_ i: Int) -> Int { ((i % bins) + bins) % bins }

    private static func read(_ histogram: [Double], _ peaks: Int, _ steady: Int) -> Reading {
        // Smoothed by a cent and a half before its top is taken.
        let kernel = (-18...18).map { exp(-0.5 * pow(Double($0) / 6, 2)) }
        var smooth = [Double](repeating: 0, count: bins)
        for b in 0..<bins {
            var value = 0.0
            for j in -18...18 { value += histogram[around(b + j)] * kernel[j + 18] }
            smooth[b] = value
        }
        var best = 0
        for b in 1..<bins where smooth[b] > smooth[best] { best = b }
        // Then the mean of what lies within six cents of it.
        var weight = 0.0, moment = 0.0
        for j in -24...24 {
            let value = histogram[around(best + j)]
            weight += value
            moment += value * Double(j)
        }
        var cents = (Double(best) + (weight > 0 ? moment / weight : 0) + 0.5) / 4 - 50
        if cents >= 50 { cents -= 100 }
        if cents < -50 { cents += 100 }
        // How far it stands above the middle one: speech and noise read about 1, real songs from 5.7 to 70.
        let median = smooth.sorted()[bins / 2]
        let standing = min(max(((median > 0 ? smooth[best] / median : .greatestFiniteMagnitude) - 2) / 4, 0), 1)
        // Another, more than 15 cents away and nearly as high: the song has two tunings, and neither is believed.
        var rival = 0.0
        for j in 60...(bins - 60) { rival = max(rival, smooth[around(best + j)]) }
        let alone = min(max((0.9 - rival / smooth[best]) / 0.3, 0), 1)
        // Fewer than about four seconds of steady notes say less.
        let enough = min(Double(steady) / 80, 1)
        return Reading(cents: cents, confidence: standing * alone * enough, peaks: peaks)
    }
}
