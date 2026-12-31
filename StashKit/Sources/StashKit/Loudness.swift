import Foundation

/// How loud a song is as a whole, in LUFS, and its highest true peak, in dBFS: what Android asks ffmpeg's ebur128 for.
public struct Loudness: Codable, Equatable, Sendable {
    public let lufs, peak: Double
    public init(lufs: Double, peak: Double) { self.lufs = lufs; self.peak = peak }

    /// What every song is brought to.
    public static let target = -14.0

    /// By how many decibels it is turned to sound as loud as any other (Android's computeGain): 15 down and 12 up at most, and never up past a peak
    /// of -1 dBFS.
    public var gain: Double { min(min(12, max(-15, Self.target - lufs)), -1 - peak) }
    /// The same as what a sample is multiplied by.
    public var factor: Float { Float(pow(10, gain / 20)) }
}

/// How loud a song that streams is, by the word of its service (Android's StatedLevel): only files on this phone are measured. It is about that service's own copy, so it stays with
/// the stream and is never kept for the song.
extension Loudness {
    /// What a recording can be: anything outside is a number that means something else, or nothing.
    private static let believable = -60.0...0, believablePeak = -60.0...12

    /// [peak] nil: the service doesn't say. The song is taken to reach full scale then, as a mastered one does: it is turned down, and never up.
    static func stated(_ lufs: Double, peak: Double?) -> Loudness? {
        guard believable.contains(lufs) else { return nil }
        return Loudness(lufs: lufs, peak: peak.flatMap { believablePeak.contains($0) ? $0 : nil } ?? 0)
    }

    /// YouTube's `loudnessDb`: how far a song is over -14 LUFS, or under it.
    static func youTube(_ db: Double?) -> Loudness? { db.flatMap { stated(-14 + $0, peak: nil) } }

    /// Tidal's: the decibels that would bring the song to -18 LUFS, and its peak as a share of full scale. Both 0 is a song that was never measured.
    static func replayGain(_ db: Double?, peak: Double?) -> Loudness? {
        guard let db, db != 0 || peak ?? 0 != 0 else { return nil }
        return stated(-18 - db, peak: peak.flatMap { $0 > 0 ? 20 * log10($0) : nil })
    }
}

/// How much louder than the phone goes everything plays, in whole decibels (Android's boostDb); 0 is off. It has nothing to do with the above: either works without the other.
public enum VolumeBoost {
    /// To the ear about twice as loud. Past it a song hardly gets louder: its peaks are already as high as they go.
    public static let most = 10
    public static func within(_ db: Int) -> Int { min(most, max(0, db)) }
    /// "Off", "+6 dB".
    public static func words(_ db: Int) -> String { db > 0 ? "+\(db) dB" : "Off" }
    public static func factor(_ db: Int) -> Float { db > 0 ? Float(pow(10, Double(db) / 20)) : 1 }
}

/// Measures that as a song goes through it, as ITU-R BS.1770-4 and EBU R 128 say.
public struct LoudnessMeter {
    private struct Biquad {
        let b0, b1, b2, a1, a2: Double
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        init(_ b0: Double, _ b1: Double, _ b2: Double, _ a1: Double, _ a2: Double) { (self.b0, self.b1, self.b2, self.a1, self.a2) = (b0, b1, b2, a1, a2) }

        @inline(__always) mutating func pass(_ x: Double) -> Double {
            let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            (x2, x1, y2, y1) = (x1, x, y1, y)
            return y
        }
    }

    private struct Channel {
        var head, low: Biquad
        let weight: Double
        /// The last samples, for the peaks between them.
        var line = [Float](repeating: 0, count: 24)
        var at = 0
    }

    private var channels: [Channel]
    /// A tenth of a second, in samples.
    private let step: Int
    private let findsPeaksBetween: Bool
    private var filled = 0
    private var energy = 0.0
    /// The energy of each tenth of a second.
    private var tenths: [Double] = []
    private var peak: Float = 0

    public init(rate: Double, channels count: Int) {
        // The two filters that stand for a head and an ear, worked out for any rate.
        var k = tan(.pi * 1681.974450955533 / rate), q = 0.7071752369554196
        let high = pow(10, 3.999843853973347 / 20), band = pow(high, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        let head = Biquad((high + band * k / q + k * k) / a0, 2 * (k * k - high) / a0, (high - band * k / q + k * k) / a0, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0)
        (k, q) = (tan(.pi * 38.13547087602444 / rate), 0.5003270373238773)
        a0 = 1 + k / q + k * k
        let low = Biquad(1, -2, 1, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0)
        // In 5.1 the fourth is the bass alone, which doesn't count, and those behind count more.
        channels = (0..<count).map { Channel(head: head, low: low, weight: count >= 6 && $0 == 3 ? 0 : count >= 5 && $0 >= count - 2 ? 1.41 : 1) }
        step = max(1, Int((rate / 10).rounded()))
        findsPeaksBetween = rate < 96_000
    }

    /// The next piece of the song, a list of samples for each channel.
    public mutating func take(_ pieces: [UnsafeBufferPointer<Float>]) {
        guard let count = pieces.map(\.count).min() else { return }
        var from = 0
        while from < count {
            let to = min(count, from + step - filled)
            for (index, piece) in pieces.enumerated() where index < channels.count {
                let sum = Self.measure(piece, from..<to, in: &channels[index], between: findsPeaksBetween, highest: &peak)
                energy += channels[index].weight * sum
            }
            filled += to - from
            from = to
            if filled == step {
                tenths.append(energy / Double(step))
                (filled, energy) = (0, 0)
            }
        }
    }

    private static func measure(_ piece: UnsafeBufferPointer<Float>, _ range: Range<Int>, in channel: inout Channel, between: Bool, highest peak: inout Float) -> Double {
        var sum = 0.0, highest = peak, head = channel.head, low = channel.low, at = channel.at
        channel.line.withUnsafeMutableBufferPointer { line in
            phases.withUnsafeBufferPointer { phases in
                for n in range {
                    let x = piece[n], y = low.pass(head.pass(Double(x)))
                    sum += y * y
                    highest = max(highest, abs(x))
                    guard between else { continue }
                    // Kept twice over, so that the last twelve always lie in a row.
                    line[at] = x
                    line[at + 12] = x
                    at = at == 11 ? 0 : at + 1
                    // Between two samples that are far below the song's highest there's nothing to find.
                    guard max(abs(line[at + 5]), abs(line[at + 6])) > highest * 0.5 else { continue }
                    for phase in 0..<4 {
                        var value: Float = 0
                        for tap in 0..<12 { value += line[at + tap] * phases[phase * 12 + 11 - tap] }
                        highest = max(highest, abs(value))
                    }
                }
            }
        }
        (channel.head, channel.low, channel.at, peak) = (head, low, at, highest)
        return sum
    }

    /// Nil for silence, and for what is too short to say.
    public var result: Loudness? {
        // Blocks of four tenths, each beginning a tenth after the last. First without the silent ones, then without those ten below the rest.
        guard tenths.count >= 4, peak > 0 else { return nil }
        let blocks: [Double] = (4...tenths.count).map { end in tenths[(end - 4)..<end].reduce(0, +) / 4 }
        let silence = pow(10, (-70 + 0.691) / 10)
        func mean(above gate: Double) -> Double? {
            let loud = blocks.filter { $0 > gate }
            return loud.isEmpty ? nil : loud.reduce(0, +) / Double(loud.count)
        }
        guard let first = mean(above: silence), let all = mean(above: max(silence, first / 10)) else { return nil }
        return Loudness(lufs: -0.691 + 10 * log10(all), peak: 20 * log10(Double(peak)))
    }

    /// BS.1770-4's own filter for the three points between two samples, and the sample itself.
    private static let phases: [Float] = {
        let first: [Float] = [0.0017089843750, 0.0109863281250, -0.0196533203125, 0.0332031250000, -0.0594482421875, 0.1373291015625,
                              0.9721679687500, -0.1022949218750, 0.0476074218750, -0.0266113281250, 0.0148925781250, -0.0083007812500]
        let second: [Float] = [-0.0291748046875, 0.0292968750000, -0.0517578125000, 0.0891113281250, -0.1665039062500, 0.4650878906250,
                               0.7797851562500, -0.2003173828125, 0.1015625000000, -0.0582275390625, 0.0330810546875, -0.0189208984375]
        return first + second + second.reversed() + first.reversed()
    }()
}

extension LibraryStore {
    static let loudnessSchema = ["lufs REAL", "peak REAL", "measured_at REAL"].map { "ALTER TABLE tracks ADD COLUMN \($0)" }
}

/// The loudness of the songs on this phone, beside the library in its file.
public actor LoudnessBook {
    private let db: Database

    public init(path: String) throws { db = try Database(path: path) }

    /// Every song's that is known.
    public func all() throws -> [Int64: Loudness] {
        let rows = try db.query("SELECT id, lufs, peak FROM tracks WHERE lufs IS NOT NULL AND peak IS NOT NULL") { ($0.int(0), Loudness(lufs: $0.real(1) ?? 0, peak: $0.real(2) ?? 0)) }
        return Dictionary(rows, uniquingKeysWith: { a, _ in a })
    }

    /// The next song nobody has measured, after [id].
    public func next(after id: Int64) throws -> (id: Int64, file: String)? {
        try db.query("SELECT id, file_name FROM tracks WHERE measured_at IS NULL AND id > ? ORDER BY id LIMIT 1", [.int(id)]) { ($0.int(0), $0.text(1) ?? "") }.first
    }

    public func isMeasured(_ id: Int64) throws -> Bool { try !db.query("SELECT 1 FROM tracks WHERE id = ? AND measured_at IS NOT NULL", [.int(id)]) { $0.int(0) }.isEmpty }

    /// How many songs there are, and how many of them wait.
    public func counts() throws -> (all: Int, left: Int) {
        try db.query("SELECT COUNT(*), COUNT(*) - COUNT(measured_at) FROM tracks") { (Int($0.int(0)), Int($0.int(1))) }.first ?? (0, 0)
    }

    /// Nil: it has been tried, and there is nothing to say. It isn't tried again.
    public func keep(_ loudness: Loudness?, for id: Int64, at date: Date = Date()) throws {
        try db.run("UPDATE tracks SET lufs = ?, peak = ?, measured_at = ? WHERE id = ?",
                   [loudness.map { .real($0.lufs) } ?? .null, loudness.map { .real($0.peak) } ?? .null, .real(date.timeIntervalSince1970), .int(id)])
    }
}
