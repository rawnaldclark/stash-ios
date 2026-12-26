import Foundation

/// The answers to the mix builder's questions so far, and what a tap or a typed word changes in them (Android's MixBuilderViewModel).
public struct MixDraft: Equatable, Sendable {
    /// One on the screen at a time.
    public enum Question: Int, CaseIterable, Identifiable, Sendable {
        case genre, feel, when, songs
        public var id: Int { rawValue }
        public var next: Question? { Question(rawValue: rawValue + 1) }
        public var before: Question? { Question(rawValue: rawValue - 1) }
    }

    public var form: MixForm
    /// The "Say it" line as it was typed.
    public private(set) var said = ""
    /// Its words that Stash couldn't place.
    public private(set) var unknown: [String] = []
    private var chips: [SayIt.Chip] = []

    public init(_ form: MixForm = MixForm()) { self.form = form }

    /// A mix is one genre or two: a third takes the place of the first.
    public mutating func toggle(genre: String) { if form.genres.contains(genre) { form.genres.removeAll { $0 == genre } } else { form.genres = (form.genres + [genre]).suffix(2) } }

    public mutating func toggle(mood: Mood) { if form.moods.contains(mood) { form.moods.removeAll { $0 == mood } } else { form.moods.append(mood) } }

    // MARK: Years

    /// The years the slider spans. All of them is any time.
    public static let years = 1950...2029
    public static let decades = Array(stride(from: 1960, through: 2020, by: 10))

    public mutating func set(years: ClosedRange<Int>?) {
        let isAny = years.map { $0.lowerBound <= Self.years.lowerBound && $0.upperBound >= Self.years.upperBound } ?? true
        (form.firstYear, form.lastYear) = isAny ? (nil, nil) : (years?.lowerBound, years?.upperBound)
    }

    /// The first tap picks a decade, and a second one stretches the years to it. A decade at either end comes off again, and so does the only one.
    public mutating func tap(decade start: Int) {
        let end = start + 9
        guard let now = form.years else { return set(years: start...end) }
        let (from, to) = (now.lowerBound, now.upperBound), isWhole = from % 10 == 0 && to % 10 == 9
        if isWhole, from == start, to == end { set(years: nil) } else if isWhole, from == start { set(years: start + 10...to) } else if isWhole, to == end { set(years: from...start - 1) }
        else if start < from { set(years: start...to) } else if end > to { set(years: from...end) } else { set(years: start...end) }
    }

    public func has(decade start: Int) -> Bool { form.years.map { $0.lowerBound <= start && $0.upperBound >= start + 9 } ?? false }

    /// "90s", "70s-90s" where they are whole decades, and the years themselves otherwise.
    public static func shown(_ years: ClosedRange<Int>) -> String {
        func decade(_ year: Int) -> String { String(format: "%02ds", year % 100) }
        let (from, to) = (years.lowerBound, years.upperBound)
        if from % 10 == 0, to % 10 == 9 { return to - from == 9 ? decade(from) : "\(decade(from))-\(decade(to - 9))" }
        return from == to ? "\(from)" : "\(from)-\(to)"
    }

    // MARK: Songs

    private static func isSame(_ a: MixForm.Seed, _ b: MixForm.Seed) -> Bool { SongWords.key(a.artist, a.title) == SongWords.key(b.artist, b.title) }
    /// The same song may be spelled a little differently in another list.
    public func has(_ seed: MixForm.Seed) -> Bool { form.seeds.contains { Self.isSame($0, seed) } }
    /// As many as a mix takes: one has to come out before another goes in.
    public var isFull: Bool { form.seeds.count >= MixForm.mostSeeds }
    public mutating func remove(_ seed: MixForm.Seed) { form.seeds.removeAll { Self.isSame($0, seed) } }
    public mutating func toggle(_ seed: MixForm.Seed) { if has(seed) { remove(seed) } else if !isFull { form.seeds.append(seed) } }

    // MARK: Say it

    /// What the old words asked for comes out, and what the new ones ask for goes in. What was picked with a tap stays.
    public mutating func say(_ text: String) {
        let read = SayIt.read(text)
        for chip in chips {
            switch chip {
            case .genre(let genre): form.genres.removeAll { $0 == genre }
            case .mood(let mood): form.moods.removeAll { $0 == mood }
            case .years(let from, let to): if form.firstYear == from, form.lastYear == to { set(years: nil) }
            case .artist: break
            }
        }
        for chip in read.chips {
            switch chip {
            case .genre(let genre): if !form.genres.contains(genre) { toggle(genre: genre) }
            case .mood(let mood): if !form.moods.contains(mood) { toggle(mood: mood) }
            case .years(let from, let to): (form.firstYear, form.lastYear) = (from, to)
            case .artist: break
            }
        }
        (said, unknown, chips) = (text, read.unknown, read.chips)
    }
}
