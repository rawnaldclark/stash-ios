import Foundation

/// Android's limiter, for what the equalizer's boosts take over full scale: it sees a peak coming and has the sound turned down by the time it arrives, so nothing is clipped, and it
/// looks between the samples too. Under the ceiling it is a short delay and nothing else, bit for bit.
///
/// In front of it everything can be made louder, by `boost(to:)`: Android's volume boost, whose peaks are the limiter's then.
///
/// All its memory is taken by `configure`; `process` takes none and waits for nothing, so it can run where iOS asks for the sound.
public final class Limiter {
    /// −1 dBFS: room for what a phone draws between the samples, and for Bluetooth.
    public static let ceiling: Float = 0.891

    /// How long the boost takes to a new value: a rise the ear can follow, also when the slider's end is tapped.
    private static let glideMs = 120.0
    private static let lookAheadMs = 5.0, fastReleaseMs = 50.0, slowAttackMs = 80.0, slowReleaseMs = 800.0
    /// Up to this rate the peaks between samples are looked for at four times the rate, up to twice this at twice, above not.
    private static let oversampleUpTo = 48_000.0
    private static let tapCount = 12, almostOne = 0.99999, rest = Int.max

    /// How many frames what comes out is behind what goes in; 0 until `configure`.
    public private(set) var delay = 0
    public private(set) var channels = 0

    private var half = 1, window = 2, detectDelay = 0, phases = 0, settled = 0
    /// For each point between two samples, how much each of the last samples counts.
    private var taps: UnsafeMutablePointer<Float>?
    private var history: UnsafeMutablePointer<Float>?, historyAt = 0, sinceLoud = 0
    /// The sound on its way through, a channel after the other.
    private var line: UnsafeMutablePointer<Float>?, lineAt = 0
    // The lowest of the last `window` envelopes: values that can still become the lowest, oldest first.
    private var queueValue: UnsafeMutablePointer<Float>?, queueFrame: UnsafeMutablePointer<Int>?, queueHead = 0, queueCount = 0, frame = 0
    private var meanA: UnsafeMutablePointer<Float>?, meanB: UnsafeMutablePointer<Float>?, meanAt = 0, sumA = 0.0, sumB = 0.0
    private var fast = 1.0, slow = 1.0, fastRelease = 0.0, slowAttack = 0.0, slowRelease = 0.0
    /// Frames since the sound last had to be turned down; `rest` once it goes through untouched again.
    private var quiet = Limiter.rest
    /// What the boost is to come to: written by whoever sets it, and read where the sound is made.
    private let wanted: UnsafeMutablePointer<Float>
    /// Where it is, where it is on its way to, and how far it goes with each frame.
    private var gain: Float = 1, target: Float = 1, step: Float = 0, glide: Float = 1

    public init() {
        wanted = .allocate(capacity: 1)
        wanted.initialize(to: 1)
    }

    deinit {
        release()
        wanted.deallocate()
    }

    /// Everything that comes in from here on is multiplied by [factor], once it has glided there. A song that begins, or another place in it, finds the boost as it is.
    public func boost(to factor: Float) { wanted.pointee = factor }
    /// The sound goes through here from now on, and didn't before: it comes in as loud as it was. Nothing may be going through while this is called.
    public func comesIn() { (gain, target) = (1, 1) }

    private func release() {
        for part in [taps, history, line, queueValue, meanA, meanB] { part?.deallocate() }
        queueFrame?.deallocate()
        (taps, history, line, queueValue, meanA, meanB, queueFrame) = (nil, nil, nil, nil, nil, nil, nil)
        delay = 0
    }

    public func configure(rate: Double, channels: Int) {
        release()
        self.channels = channels
        half = max(2, Int((rate * Self.lookAheadMs / 1000 / 2).rounded()))
        window = 2 * half
        phases = rate <= Self.oversampleUpTo ? 4 : rate <= 2 * Self.oversampleUpTo ? 2 : 1
        detectDelay = phases > 1 ? Self.tapCount / 2 : 0
        settled = window + 2 * half
        glide = Float(max(1, rate * Self.glideMs / 1000))
        // On its way still: from here on in the frames of this rate.
        step = (target - gain) / glide
        let coefficient = { (ms: Double) in 1 - exp(-1 / (rate * ms / 1000)) }
        fastRelease = coefficient(Self.fastReleaseMs)
        slowAttack = coefficient(Self.slowAttackMs)
        slowRelease = coefficient(Self.slowReleaseMs)
        delay = window - 1 + detectDelay

        let taps = UnsafeMutablePointer<Float>.allocate(capacity: phases * Self.tapCount)
        for phase in 0..<phases {
            for (n, tap) in Self.interpolator(Double(phase) / Double(phases)).enumerated() { taps[phase * Self.tapCount + n] = tap }
        }
        self.taps = taps
        history = .allocate(capacity: channels * Self.tapCount)
        line = .allocate(capacity: channels * delay)
        queueValue = .allocate(capacity: window)
        queueFrame = .allocate(capacity: window)
        meanA = .allocate(capacity: half)
        meanB = .allocate(capacity: half)
        reset()
    }

    /// Back to empty: the next `delay` frames out are silence.
    public func reset() {
        guard delay > 0, let history, let line, let queueValue, let queueFrame, let meanA, let meanB else { return }
        history.update(repeating: 0, count: channels * Self.tapCount)
        line.update(repeating: 0, count: channels * delay)
        queueValue.update(repeating: 1, count: window)
        queueFrame.update(repeating: 0, count: window)
        meanA.update(repeating: 1, count: half)
        meanB.update(repeating: 1, count: half)
        (historyAt, sinceLoud, lineAt, queueHead, queueCount, frame, meanAt) = (0, Self.tapCount, 0, 0, 0, 0, 0)
        (sumA, sumB, fast, slow, quiet) = (Double(half), Double(half), 1, 1, Self.rest)
    }

    /// Limits `frames` frames in place; [samples] gives a channel's. Each comes out `delay` frames later.
    public func process(frames: Int, samples: (Int) -> UnsafeMutablePointer<Float>) {
        guard delay > 0, let line, let queueValue, let queueFrame, let meanA, let meanB else { return }
        let wanted = wanted.pointee
        if wanted != target { (target, step) = (wanted, (wanted - gain) / glide) }
        for at in 0..<frames {
            if gain != target {
                gain += step
                if step >= 0 ? gain >= target : gain <= target { gain = target }
            }
            if gain != 1 { for channel in 0..<channels { samples(channel)[at] *= gain } }
            let envelope = envelope(peak(at, samples))
            // The lowest envelope of the last `window` frames: the one too old goes, then all that this one undercuts.
            if queueCount > 0, queueFrame[queueHead] <= frame - window {
                queueHead = (queueHead + 1) % window
                queueCount -= 1
            }
            while queueCount > 0, queueValue[(queueHead + queueCount - 1) % window] >= envelope { queueCount -= 1 }
            let tail = (queueHead + queueCount) % window
            queueValue[tail] = envelope
            queueFrame[tail] = frame
            queueCount += 1
            frame += 1
            let lowest = queueValue[queueHead]

            if lowest < 1 { quiet = 0 } else if quiet < Self.rest { quiet += 1 }
            var gain: Float = 1
            if quiet >= settled {
                // Nothing to turn down anywhere in reach: exactly 1, and the running means exactly full again.
                if quiet < Self.rest {
                    quiet = Self.rest
                    meanA.update(repeating: 1, count: half)
                    meanB.update(repeating: 1, count: half)
                    (sumA, sumB) = (Double(half), Double(half))
                }
            } else {
                sumA += Double(lowest - meanA[meanAt])
                meanA[meanAt] = lowest
                let a = Float(sumA / Double(half))
                sumB += Double(a - meanB[meanAt])
                meanB[meanAt] = a
                gain = min(1, Float(sumB / Double(half)))
            }
            meanAt = (meanAt + 1) % half

            for channel in 0..<channels {
                let place = channel * delay + lineAt, late = line[place], sound = samples(channel)
                line[place] = sound[at]
                // The gain is already where it has to be; holding it to the ceiling only takes off the last bit of a rounding.
                sound[at] = quiet == Self.rest ? late : min(Self.ceiling, max(-Self.ceiling, late * gain))
            }
            lineAt = lineAt + 1 == delay ? 0 : lineAt + 1
        }
    }

    /// The peak around the frame `detectDelay` before this one, all channels together: that sample, and the points that are drawn between it and the next.
    private func peak(_ at: Int, _ samples: (Int) -> UnsafeMutablePointer<Float>) -> Float {
        guard let history, let taps else { return 0 }
        let count = Self.tapCount
        var peak: Float = 0, isLoud = false
        for channel in 0..<channels {
            let sound = samples(channel)
            if !sound[at].isFinite { sound[at] = 0 }
            let size = abs(sound[at])
            if phases == 1 { peak = max(peak, size) }
            history[channel * count + historyAt] = sound[at]
            if size > Self.ceiling / 2 { isLoud = true }
        }
        if phases == 1 { return peak }
        sinceLoud = isLoud ? 0 : min(count, sinceLoud + 1)
        for channel in 0..<channels {
            let past = history + channel * count
            peak = max(peak, abs(past[(historyAt + count - detectDelay) % count]))
            // Between the samples only where they are near the ceiling: twelve quiet samples can't add up to it.
            if sinceLoud >= count { continue }
            for phase in 1..<phases {
                let taps = taps + phase * count
                var value: Float = 0, from = historyAt
                for n in 0..<count {
                    value += taps[n] * past[from]
                    from = from == 0 ? count - 1 : from - 1
                }
                peak = max(peak, abs(value))
            }
        }
        historyAt = historyAt == count - 1 ? 0 : historyAt + 1
        return peak
    }

    /// How far the sound has to be turned down for this peak. A fast part drops at once and is soon back (one hit, one short dip); a slow one sinks only under hits that keep coming, and
    /// stays there between them.
    private func envelope(_ peak: Float) -> Float {
        let needed = peak > Self.ceiling ? Double(Self.ceiling / peak) : 1
        fast = min(needed, fast + (1 - fast) * fastRelease)
        if needed >= 1, fast > Self.almostOne { fast = 1 }
        slow += (fast - slow) * (fast < slow ? slowAttack : slowRelease)
        if slow > Self.almostOne, fast == 1 { slow = 1 }
        return Float(min(fast, slow))
    }

    /// Reads the sound [fraction] of a sample after the one `tapCount / 2` back.
    private static func interpolator(_ fraction: Double) -> [Float] {
        let middle = Double(tapCount) / 2
        let all = (0..<tapCount).map { n -> Double in
            let d = Double(n) - (middle - fraction)
            return (d == 0 ? 1 : sin(.pi * d) / (.pi * d)) * max(0, 0.5 + 0.5 * cos(.pi * d / middle))
        }
        let sum = all.reduce(0, +)
        return all.map { Float($0 / sum) }
    }
}
