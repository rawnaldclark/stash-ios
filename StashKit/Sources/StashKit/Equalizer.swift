import Foundation

/// The equalizer's settings: the same record in all of Stash's apps (Android's EqState), and what it comes to in filters.
///
/// Ten bands an octave apart, Bass and Treble. What a band's slider says is what is heard at its centre: the filters overlap, so their own gains are solved from the
/// sliders. Nothing is made quieter for the boosts; what goes over full scale is a limiter's.
public struct Equalizer: Codable, Equatable, Sendable {
    /// Ten values under a name.
    public struct Look: Codable, Equatable, Identifiable, Sendable {
        public let id: String
        public var name: String
        public var bands: [Double]
        public init(id: String, name: String, bands: [Double]) { self.id = id; self.name = name; self.bands = bands }
    }

    public private(set) var v = 2
    public var on = false
    /// Decibels, -12 to 12 by a half.
    public private(set) var bands = Self.flat
    /// Decibels, -6 to 6 by a half.
    public private(set) var bass = 0.0
    public private(set) var treble = 0.0
    /// The look the bands are, built in or the listener's own; nil once a band moved away from it.
    public private(set) var look: String? = "flat"
    /// The listener's own looks.
    public private(set) var looks: [Look] = []

    public init() {}

    /// Within the rules, whatever was read.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        on = (try? c.decode(Bool.self, forKey: .on)) ?? false
        bands = Self.within((try? c.decode([Double].self, forKey: .bands)) ?? [])
        bass = Self.step((try? c.decode(Double.self, forKey: .bass)) ?? 0, Self.toneRange)
        treble = Self.step((try? c.decode(Double.self, forKey: .treble)) ?? 0, Self.toneRange)
        var seen = Set<String>()
        looks = ((try? c.decode([Look].self, forKey: .looks)) ?? []).filter { !$0.id.isEmpty && seen.insert($0.id).inserted }.prefix(Self.mostLooks)
            .map { Look(id: $0.id, name: String($0.name.prefix(Self.longestName)), bands: Self.within($0.bands)) }
        look = Self.shown(bands, chosen: try? c.decode(String.self, forKey: .look), looks)
    }

    // MARK: What the listener does with it

    public static let flat = [Double](repeating: 0, count: 10)
    public static let bandRange = 12.0, toneRange = 6.0
    public static let mostLooks = 12, longestName = 24
    public static let builtIn = [
        Look(id: "flat", name: "Flat", bands: flat),
        Look(id: "bass", name: "Bass", bands: [4.5, 4.5, 3.5, 1.5, 0, 0, 0, 0, 0, 0]),
        Look(id: "warm", name: "Warm", bands: [2, 2, 2, 1.5, 0.5, 0, -0.5, -1, -1.5, -2]),
        Look(id: "bright", name: "Bright", bands: [-0.5, -0.5, 0, 0, 0, 0, 1, 2, 3, 3.5]),
        Look(id: "vocal", name: "Vocal", bands: [-2, -2, -1.5, -0.5, 1, 2.5, 3, 2, 0.5, 0]),
        Look(id: "quiet", name: "Quiet listening", bands: [4, 3.5, 2, 0.5, 0, 0, 0, 1, 2, 2.5]),
    ]

    public mutating func setBand(_ band: Int, _ db: Double) {
        guard bands.indices.contains(band) else { return }
        bands[band] = Self.step(db, Self.bandRange)
        look = Self.shown(bands, chosen: look, looks)
    }
    public mutating func setBass(_ db: Double) { bass = Self.step(db, Self.toneRange) }
    public mutating func setTreble(_ db: Double) { treble = Self.step(db, Self.toneRange) }

    /// A look sets the bands alone: Bass and Treble stay.
    public mutating func pick(_ id: String) {
        guard let picked = Self.find(id, looks) else { return }
        (bands, look) = (picked.bands, picked.id)
    }

    /// Everything flat. The equalizer stays on, and the looks are kept.
    public mutating func reset() { (bands, bass, treble, look) = (Self.flat, 0, 0, "flat") }

    /// The look the listener made that the bands are now.
    public var savedLook: Look? { looks.first { $0.id == look } }
    public var canSave: Bool { looks.count < Self.mostLooks }

    /// Keeps the bands under [name]. False without a name, or with no room for another.
    @discardableResult
    public mutating func save(as name: String, id: String = UUID().uuidString.lowercased()) -> Bool {
        guard canSave, let name = Self.name(name) else { return false }
        looks.append(Look(id: id, name: name, bands: bands))
        look = id
        return true
    }
    public mutating func rename(_ id: String, _ name: String) {
        guard let at = looks.firstIndex(where: { $0.id == id }), let name = Self.name(name) else { return }
        looks[at].name = name
    }
    public mutating func delete(_ id: String) {
        looks.removeAll { $0.id == id }
        look = Self.shown(bands, chosen: look, looks)
    }

    private static func name(_ text: String) -> String? {
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(longestName))
        return name.isEmpty ? nil : name
    }

    static func find(_ id: String, _ saved: [Look]) -> Look? { (builtIn + saved).first { $0.id == id } }
    /// The look shown for [bands]: the one chosen last while it is still that, else the first that is; nil when none is.
    static func shown(_ bands: [Double], chosen: String?, _ saved: [Look]) -> String? {
        if let chosen, find(chosen, saved)?.bands == bands { return chosen }
        return (builtIn + saved).first { $0.bands == bands }?.id
    }

    private static func within(_ bands: [Double]) -> [Double] { flat.indices.map { step(bands.indices.contains($0) ? bands[$0] : 0, bandRange) } }
    /// To the nearest half, never "-0".
    static func step(_ db: Double, _ range: Double) -> Double { db.isNaN ? 0 : (min(max(db, -range), range) * 2).rounded(.toNearestOrAwayFromZero) / 2 + 0 }

    /// "+2", "+2.5", "−0.5", "0".
    public static func words(_ db: Double) -> String {
        let tenths = Int((db * 10).rounded()), size = abs(tenths)
        return tenths == 0 ? "0" : (tenths > 0 ? "+" : "−") + (size % 10 == 0 ? "\(size / 10)" : "\(size / 10).\(size % 10)")
    }

    // MARK: What it comes to

    public struct Filter: Equatable, Sendable {
        public enum Kind: Sendable { case peak, lowShelf, highShelf }
        public let kind: Kind
        public let hz, q, db: Double

        /// How many octaves wide iOS has to be told that this filter is, for it to be the same one in a song of [rate]. iOS widens a filter near the top of what a song can hold; that
        /// is taken out here.
        public func octaves(_ rate: Double) -> Double {
            let w = 2 * Double.pi * hz / rate
            return 2 / log(2) * asinh(1 / (2 * q)) * sin(w) / w
        }

        /// b0, b1, b2, a1, a2 at [rate], as the RBJ cookbook works them out.
        func coefficients(_ rate: Double) -> [Double] {
            let amp = pow(10, db / 40), w = 2 * Double.pi * hz / rate, cos = cos(w), alpha = sin(w) / (2 * q), root = 2 * amp.squareRoot() * alpha, up = amp + 1, down = amp - 1
            let b, a: (Double, Double, Double)
            switch kind {
            case .peak:
                b = (1 + alpha * amp, -2 * cos, 1 - alpha * amp)
                a = (1 + alpha / amp, -2 * cos, 1 - alpha / amp)
            case .lowShelf:
                b = (amp * (up - down * cos + root), 2 * amp * (down - up * cos), amp * (up - down * cos - root))
                a = (up + down * cos + root, -2 * (down + up * cos), up + down * cos - root)
            case .highShelf:
                b = (amp * (up + down * cos + root), -2 * amp * (down + up * cos), amp * (up + down * cos - root))
                a = (up - down * cos + root, 2 * (down - up * cos), up - down * cos - root)
            }
            return [b.0 / a.0, b.1 / a.0, b.2 / a.0, a.1 / a.0, a.2 / a.0]
        }

        /// How many decibels it raises the sound at [at] Hz in a file of [rate].
        func db(at: Double, _ rate: Double) -> Double {
            let c = coefficients(rate), w = 2 * Double.pi * at / rate, sin = sin(w), cos = cos(w)
            func size(_ c0: Double, _ c1: Double, _ c2: Double) -> Double { pow((c0 + c2) * cos + c1, 2) + pow((c0 - c2) * sin, 2) }
            return 10 * log10(size(c[0], c[1], c[2]) / size(1, c[3], c[4]))
        }
    }

    /// The bands' centres, and the rate the curve is worked out at.
    public static let centres = [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16_000]
    static let rate = 48_000.0

    /// Whether it changes nothing: off, or everything at 0.
    public var isFlat: Bool { !on || (bands == Self.flat && bass == 0 && treble == 0) }

    /// The ten bands, Bass and Treble, whether it is on or not. All at 0 dB for a flat one.
    public var filters: [Filter] { Self.filters(Self.solve(bands), bass, treble) }

    static func filters(_ gains: [Double], _ bass: Double, _ treble: Double) -> [Filter] {
        zip(centres, gains).map { Filter(kind: .peak, hz: $0, q: 2.0.squareRoot(), db: $1) }
            + [Filter(kind: .lowShelf, hz: 105, q: 0.71, db: bass), Filter(kind: .highShelf, hz: 6000, q: 0.71, db: treble)]
    }

    /// How many decibels [filters] together raise the sound at [hz].
    public static func response(_ filters: [Filter], at hz: Double) -> Double { filters.reduce(0) { $0 + $1.db(at: hz, rate) } }

    /// The gains that make each slider what is heard at its centre. Eight times over, each moves by how far its centre is off its slider.
    static func solve(_ sliders: [Double]) -> [Double] {
        guard sliders != flat else { return flat }
        var gains = sliders
        for _ in 0..<8 {
            let filters = filters(gains, 0, 0).prefix(10)
            for (i, hz) in centres.enumerated() { gains[i] += sliders[i] - response(Array(filters), at: hz) }
        }
        return gains.map { min(max($0, -18), 18) }
    }

    /// How loud the curve plays music, in decibels: its mean power over the octaves from 20 Hz. "Hold to compare" plays the song as it was made at this level, so louder never
    /// wins by being louder.
    public var compareLevel: Double {
        guard !isFlat else { return 0 }
        let filters = filters
        let power = (0..<120).reduce(0.0) { $0 + pow(10, Self.response(filters, at: 20 * pow(2, Double($1) / 12)) / 10) }
        return min(max(10 * log10(power / 120), -12), 12)
    }
}
