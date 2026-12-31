import Foundation

/// What a mix is asked for (Android's MixRecipeForm): any of a genre, a feeling, years and songs it should sound like, and how much of it is
/// new to the listener.
public struct MixForm: Codable, Hashable, Sendable {
    /// One of the listener's songs a mix should sound like.
    public struct Seed: Codable, Hashable, Sendable {
        public var artist, title: String
        public init(artist: String, title: String) { self.artist = artist; self.title = title }
    }

    /// As the listener typed it; empty takes a name from the picks.
    public var name = ""
    public var genres: [String] = []
    public var moods: [Mood] = []
    public var firstYear, lastYear: Int?
    /// Two genres: true takes turns between them, false wants songs that are both.
    public var isBlend = false
    public var seeds: [Seed] = []
    /// How much of it is songs the listener doesn't have, 0 to 1.
    public var new = 0.85
    public var length = 40

    public init() {}

    public static let mostSeeds = 5

    /// Whether there is enough to make a mix from.
    public var isValid: Bool { !genres.isEmpty || !moods.isEmpty || !seeds.isEmpty }

    public var years: ClosedRange<Int>? {
        guard let from = firstYear ?? lastYear else { return nil }
        return from...max(from, lastYear ?? from)
    }

    public var shownName: String {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        let parts = (genres + moods.map(\.rawValue)).prefix(2).map { $0.prefix(1).uppercased() + $0.dropFirst() }
        if parts.isEmpty, let first = seeds.first { return "Like \(first.title)" + (seeds.count > 1 ? " + \(seeds.count - 1) more" : "") }
        return parts.isEmpty ? "New Mix" : parts.joined(separator: " · ") + " Mix"
    }

    /// How its places are shared out: the new songs', and the listener's own. Together they are always the whole length.
    var places: (new: Int, own: Int) {
        let length = max(0, length), new = min(length, Int((Double(length) * min(max(self.new, 0), 1)).rounded()))
        return (new, length - new)
    }

    var words: [Word] { genres.map { Word(says: Self.spellings($0)) } + moods.map { Word(says: $0.tags, isMood: true) } }

    /// The tags to ask for a genre's songs by: its name, and the short one people mostly write.
    private static func spellings(_ genre: String) -> [String] {
        [genre] + MixFit.short.filter { MixFit.spoken(genre) == $0.value }.keys.sorted()
    }

    /// Names what was picked, in any order, for the chance of the day.
    var key: String {
        // Step by step: in one line this takes the compiler twenty seconds.
        var parts: [String] = genres.sorted()
        let felt: [String] = moods.map { "~" + $0.rawValue }
        parts += felt.sorted()
        if let years { parts.append("\(years.lowerBound)-\(years.upperBound)") }
        let like: [String] = seeds.map { "=" + SongWords.key($0.artist, $0.title) }
        parts += like.sorted()
        return parts.joined(separator: "+") + (isBlend ? "/blend" : "")
    }

    func only(_ genre: String) -> MixForm {
        var one = self
        (one.genres, one.isBlend) = ([genre], false)
        return one
    }
}

/// One thing a mix is asked for, and the tags that say it.
struct Word: Sendable {
    let says: [String]
    var isMood = false
}

/// Whether a song is what a mix asks for, read from the song's own tags (Android's MixFit). Every pick has to be carried by the song itself: one
/// that is strong in a pick and lacks another fits nothing.
enum MixFit {
    /// Only a song's leading tags count: the stray ones are further down.
    static let leading = 12
    /// A song with fewer tags of its own is also read by its artist's, which say less about one song.
    static let ownTags = 3
    static let short = ["rnb": "r and b", "dnb": "drum and bass"]

    /// The same few thousand tags are read over and over, so what they come to is kept.
    private final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String: String] = [:]
        func get(_ tag: String, _ make: () -> String) -> String {
            lock.lock()
            defer { lock.unlock() }
            if let known = all[tag] { return known }
            if all.count > 20_000 { all = [:] }
            let made = make()
            all[tag] = made
            return made
        }
    }
    private static let kept = Kept()

    /// Lower case, "&" as "and", and everything but letters and digits as a space.
    static func spoken(_ tag: String) -> String {
        kept.get(tag) {
            String(tag.lowercased().replacingOccurrences(of: "&", with: " and ").map { $0.isLetter || $0.isNumber ? $0 : " " })
                .split(separator: " ").map { $0 == "n" ? "and" : short[String($0)] ?? String($0) }.joined(separator: " ")
        }
    }

    /// Whether [tag] says [word]: the same words however they are spelled, or [word] whole inside it. "indie rock" says "rock", and "dubstep"
    /// doesn't say "dub".
    static func says(_ tag: String, _ word: String) -> Bool {
        let t = spoken(tag), w = spoken(word)
        if w.isEmpty || t.isEmpty { return false }
        return t == w || t.replacingOccurrences(of: " ", with: "") == w.replacingOccurrences(of: " ", with: "") || " \(t) ".contains(" \(w) ")
    }

    /// The tags a song is read by.
    static func tags(own: [SongTag], artist: [SongTag]) -> [SongTag] {
        let mine = lead(own)
        return mine.count >= ownTags ? mine : mine + lead(artist).map { SongTag($0.name, $0.weight * 0.6) }
    }
    static func lead(_ tags: [SongTag]) -> [SongTag] { Array(tags.sorted { $0.weight > $1.weight }.prefix(leading)) }

    /// How strongly [tags] carry [word], 0 to 1. People tag the genre first and the mood hardly ever, so a mood counts from far less use.
    static func carry(_ tags: [SongTag], _ word: Word, least: Double? = nil) -> Double {
        let least = least ?? (word.isMood ? 0.02 : 0.1)
        return tags.filter { t in t.weight >= least && word.says.contains { says(t.name, $0) } }.map(\.weight).max() ?? 0
    }

    /// How well [tags] fit every word at once. A mood that is carried at all counts for half at least: how much it is used says little.
    static func fit(_ tags: [SongTag], _ words: [Word]) -> Double {
        if words.isEmpty { return 0 }
        var product = 1.0
        for word in words {
            let c = carry(tags, word)
            if c <= 0 { return 0 }
            product *= word.isMood ? 0.5 + 0.5 * c : c
        }
        return pow(product, 1 / Double(words.count))
    }

    // MARK: Years

    private static func isDate(_ tag: String) -> Bool { tag.firstMatch(#"^((?:19|20)[0-9]{2}|(?:19|20)?[0-9]0'?s)$"#) != nil }

    /// Whether [tag] names a year in [span], or a decade that lies whole in it. "30s" to "90s" are the 1900s', "00s" to "20s" the 2000s'.
    static func says(_ tag: String, in span: ClosedRange<Int>) -> Bool {
        let t = tag.trimmingCharacters(in: .whitespaces).lowercased()
        guard isDate(t), let digits = t.firstMatch("^([0-9]+)"), let n = Int(digits) else { return false }
        if !t.hasSuffix("s") { return span.contains(n) }
        let start = digits.count == 4 ? n : n >= 30 ? 1900 + n : 2000 + n
        return start >= span.lowerBound && start + 9 <= span.upperBound
    }

    /// The date a song's tags name most: a song of the 70s that was played all through the 80s is tagged with both. Nil when they name none.
    static func isDated(_ tags: [SongTag], in span: ClosedRange<Int>) -> Bool? {
        tags.filter { isDate($0.name.trimmingCharacters(in: .whitespaces).lowercased()) }.max { $0.weight < $1.weight }.map { says($0.name, in: span) }
    }

    /// "90s" for 1990 to 1999: the tags for the decades that lie whole in [span].
    static func decades(in span: ClosedRange<Int>) -> [String] {
        stride(from: (span.lowerBound + 9) / 10 * 10, through: span.upperBound - 9, by: 10).map { String(format: "%02ds", $0 % 100) }
    }

    /// The tags for the decades [span] touches, as a library's songs are dated.
    static func touched(by span: ClosedRange<Int>) -> [String] {
        stride(from: span.lowerBound / 10 * 10, through: span.upperBound, by: 10).map { $0 < 2000 ? "\($0 % 100 / 10)0s" : "\($0)s" }
    }

    // MARK: The order

    /// The order a mix plays in: best first, at most [most] songs an artist, and never one artist again within [gap] songs. One that can't have a place
    /// yet waits for a later one.
    static func spread<T>(_ ranked: [T], by artist: (T) -> String, _ limit: Int, most: Int = 2, gap: Int = 5) -> [T] {
        var left = ranked.map { (artist($0), $0) }, out: [(String, T)] = [], count: [String: Int] = [:]
        while out.count < limit, !left.isEmpty {
            let recent = Set(out.suffix(gap).map(\.0))
            guard let i = left.firstIndex(where: { !recent.contains($0.0) && count[$0.0, default: 0] < most }) else { break }
            let next = left.remove(at: i)
            count[next.0, default: 0] += 1
            out.append(next)
        }
        return out.map(\.1)
    }

    /// The first of each list, then the second of each, and so on.
    static func turns<T>(_ lists: [[T]]) -> [T] {
        (0..<(lists.map(\.count).max() ?? 0)).flatMap { n in lists.compactMap { $0.indices.contains(n) ? $0[n] : nil } }
    }
}
