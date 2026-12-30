import Foundation

/// Tuning (Android's TuningMath): the concert pitch that everything Stash plays is brought to, as the frequency of the A above middle C. Standard is
/// 440 Hz; at 432 every note sounds about a third of a semitone lower, at the same speed. A value is kept to a tenth of a hertz.
public enum Tuning {
    public static let standard = 440.0
    /// About two semitones to either side.
    public static let range = 392.0...494.0
    /// Settings' choices, and the player's short list.
    public static let presets = [440.0, 432, 444, 442, 415], quick = [440.0, 432, 444]

    /// [hz] as it is kept. What isn't a number is standard.
    public static func sane(_ hz: Double) -> Double { hz.isFinite ? (min(max(hz, range.lowerBound), range.upperBound) * 10).rounded() / 10 : standard }
    public static func isRetuned(_ hz: Double) -> Bool { sane(hz) != standard }
    /// How far that is from standard, in hundredths of a semitone: 432 Hz is 31.77 lower.
    public static func cents(_ hz: Double) -> Double { 1200 * log2(sane(hz) / standard) }

    /// How far a song is moved, in cents, to come from its own tuning to [hz]. At standard nothing is moved, whatever the song's own tuning.
    public static func shift(to hz: Double, from song: SongTuning) -> Double { isRetuned(hz) ? cents(hz) - song.cents : 0 }

    // MARK: In words

    /// "432", "431.5": with a decimal only where there is one, as the language writes numbers.
    public static func number(_ hz: Double, _ locale: Locale = .current) -> String { written(hz, 0, locale) }

    private static func written(_ value: Double, _ least: Int, _ locale: Locale) -> String {
        let format = NumberFormatter()
        format.locale = locale
        format.numberStyle = .decimal
        format.usesGroupingSeparator = false
        (format.minimumFractionDigits, format.maximumFractionDigits) = (least, 1)
        let tenths = (value * 10).rounded() / 10
        return format.string(from: NSNumber(value: tenths)) ?? String(tenths)
    }

    /// "Standard", "A = 432 Hz".
    public static func name(_ hz: Double, _ locale: Locale = .current) -> String { isRetuned(hz) ? "A = \(number(sane(hz), locale)) Hz" : "Standard" }

    /// "31.8 cents lower".
    public static func offset(_ hz: Double, _ locale: Locale = .current) -> String {
        guard isRetuned(hz) else { return "Standard pitch, as recorded" }
        let cents = cents(hz)
        return "\(written(abs(cents), 1, locale)) cents \(cents < 0 ? "lower" : "higher")"
    }

    /// What a chip in Settings says: "440 · Standard", "444 · C = 528".
    public static func label(_ hz: Double, _ locale: Locale = .current) -> String {
        let meaning = [440.0: "Standard", 444: "C = \(number(528, locale))", 415: "Baroque"][hz]
        return number(hz, locale) + (meaning.map { " · " + $0 } ?? "")
    }

    // MARK: A value of one's own

    /// What the field takes after a keystroke, or nil to refuse it: up to three digits and one decimal. As it was typed: any script's digits count,
    /// and a point, a comma or the Arabic decimal mark.
    public static func typed(_ text: String) -> String? {
        let parts = plain(text).split(separator: ".", omittingEmptySubsequences: false)
        let isFine = !parts.isEmpty && parts.count <= 2 && parts[0].count <= 3 && (parts.count < 2 || parts[1].count <= 1) && parts.allSatisfy { $0.allSatisfy { ("0"..."9").contains($0) } }
        return isFine ? text : nil
    }

    private static func plain(_ text: String) -> String {
        String(text.map { c in
            if let digit = c.wholeNumberValue, (0...9).contains(digit) { return Character(String(digit)) }
            return c == "," || c == "\u{066B}" ? "." : c
        })
    }

    /// What the field asks for: [sets] is what Set keeps, nil when that is nothing. [note] stands under the field.
    public static func parse(_ text: String, _ locale: Locale = .current) -> (sets: Double?, note: String) {
        let text = plain(text.trimmingCharacters(in: .whitespaces))
        guard !text.isEmpty else { return (nil, anyValue(locale)) }
        guard let hz = Double(text), hz.isFinite else { return (nil, "Type a number, like \(number(432, locale)) or \(number(431.5, locale))") }
        let sets = sane(hz)
        if hz < range.lowerBound { return (sets, "Sets \(number(sets, locale)) Hz, the lowest") }
        if hz > range.upperBound { return (sets, "Sets \(number(sets, locale)) Hz, the highest") }
        return (sets, offset(sets, locale))
    }

    public static func anyValue(_ locale: Locale = .current) -> String { "Any value from \(number(range.lowerBound, locale)) to \(number(range.upperBound, locale)) Hz" }
}

/// What is known of a recording's own tuning (Android's SongTuning).
public enum SongTuning: Equatable, Sendable {
    /// Nobody has measured it.
    case unmeasured
    /// Measured, and there was none to read: speech, drums, two tunings at once, or a file that can't be read. The same would come out again.
    case none
    /// How far its notes sit from those at 440 Hz, in cents: from -50 until 50.
    case off(Double)

    /// What it is moved by, on its way to 440. One that isn't known counts as a standard recording.
    public var cents: Double { if case .off(let cents) = self { min(max(cents, -50), 50) } else { 0 } }
    /// Its own concert pitch.
    public var hz: Double { Tuning.standard * pow(2, cents / 1200) }

    /// What was measured, as it is kept. Below [TuningMeter.sure] it isn't believed.
    static func of(_ cents: Double?, _ confidence: Double?, isMeasured: Bool) -> SongTuning {
        guard isMeasured else { return .unmeasured }
        guard let cents, let confidence, cents.isFinite, confidence >= TuningMeter.sure else { return .none }
        return .off(min(max(cents, -50), 50))
    }

    /// The line under the player's choices, about the song that is on. Nil: there is nothing to say.
    public func line(at hz: Double, _ locale: Locale = .current) -> String? {
        let own = "This song was recorded at A = \(Tuning.number(self.hz, locale)) Hz."
        guard Tuning.isRetuned(hz) else { if case .off = self { return own } else { return nil } }
        switch self {
        case .unmeasured: return "This song hasn't been measured yet. This play is shifted as a standard recording."
        case .none: return "This song's tuning couldn't be measured. Shifted as a standard recording."
        case .off:
            let shift = Tuning.shift(to: hz, from: self)
            if abs(shift) < 0.5 { return "This song is already at A = \(Tuning.number(Tuning.sane(hz), locale)) Hz. Not shifted." }
            return "\(own) Shifted \(Tuning.number(abs(shift), locale)) cents \(shift < 0 ? "lower" : "higher")."
        }
    }
}

/// What the sound that leaves Stash measures as (Android's OutputTuningLine).
public struct OutputTuning: Equatable, Sendable {
    public let hz: Double
    /// How far that is from the wanted pitch, in cents.
    public let off: Double
    /// Within what the measuring itself can be out by.
    public var isRight: Bool { abs(off) <= 5 }

    /// Nil at standard, and for sound without a steady pitch.
    public init?(_ reading: TuningMeter.Reading, at wanted: Double) {
        guard Tuning.isRetuned(wanted), reading.isSure else { return nil }
        let far = reading.cents - Tuning.cents(wanted)
        off = far - 100 * (far / 100 + 0.5).rounded(.down)
        hz = Tuning.sane(wanted) * pow(2, off / 1200)
    }

    public func line(_ locale: Locale = .current) -> String {
        "Measured at the output: A = \(Tuning.number(hz, locale)) Hz" + (isRight ? "" : ", \(Tuning.number(abs(off), locale)) cents off")
    }
}

extension LibraryStore {
    /// On both: a song can be measured while it streams, too.
    static let tuningSchema = ["tracks", "songs"].flatMap { table in ["tuning REAL", "tuning_sure REAL", "tuned_at REAL"].map { "ALTER TABLE \(table) ADD COLUMN \($0)" } }
}

/// The tuning of the songs, beside the library in its file. Songs go by a `Track`'s id: one that only streams has its song's, below zero.
public actor TuningBook {
    private let db: Database

    public init(path: String) throws { db = try Database(path: path) }

    /// Every song's that was measured.
    public func all() throws -> [Int64: SongTuning] {
        let rows = try db.query("""
            SELECT id, tuning, tuning_sure FROM tracks WHERE tuned_at IS NOT NULL UNION ALL SELECT -id, tuning, tuning_sure FROM songs WHERE tuned_at IS NOT NULL
            """) { ($0.int(0), SongTuning.of($0.real(1), $0.real(2), isMeasured: true)) }
        return Dictionary(rows, uniquingKeysWith: { a, _ in a })
    }

    /// The next file nobody has measured, after [id].
    public func next(after id: Int64) throws -> Int64? {
        try db.query("SELECT id FROM tracks WHERE tuned_at IS NULL AND id > ? ORDER BY id LIMIT 1", [.int(id)]) { $0.int(0) }.first
    }

    /// Nil: it was tried, and can't be read. Returns what the song counts as from now on.
    @discardableResult
    public func keep(_ reading: TuningMeter.Reading?, for id: Int64, at date: Date = Date()) throws -> SongTuning {
        try db.run("UPDATE \(id < 0 ? "songs" : "tracks") SET tuning = ?, tuning_sure = ?, tuned_at = ? WHERE id = ?",
                   [reading.map { .real($0.cents) } ?? .null, reading.map { .real($0.confidence) } ?? .null, .real(date.timeIntervalSince1970), .int(abs(id))])
        return SongTuning.of(reading?.cents, reading?.confidence, isMeasured: true)
    }
}
