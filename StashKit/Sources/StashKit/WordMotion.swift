import Foundation

/// How a word looks while it is sung (Android's LyricsMotion, which is modelled on Spicy Lyrics): a light runs through it from its first letter to its last, and it grows and lifts
/// a little. A word that is held for a second or more does that letter by letter. Everything follows from the song's clock alone, so a jump in the song needs nothing put right.
public struct WordLook: Equatable, Sendable {
    /// How far the light has come through it: below zero before it is sung, 1 once it was.
    public var light = -0.2
    public var scale = 0.95
    /// How far it is lowered, in letter heights: below zero, raised.
    public var drop = 0.01
    public var glow = 0.0

    /// The light has a soft edge this wide.
    public static let edge = 0.2
    /// At rest, before it is sung and after.
    static let before = WordLook(), after = WordLook(light: 1, scale: 1, drop: 0, glow: 0)

    /// With motion turned off there are the two looks, and nothing between them.
    public static func still(_ s: Lyrics.Syllable, at ms: Int) -> WordLook { ms < s.from ? before : after }

    public static func of(_ s: Lyrics.Syllable, at ms: Int) -> WordLook {
        if ms < s.from { return before }
        if ms >= s.to { return after }
        // A short word has no time to swell.
        return look(Double(ms - s.from) / Double(s.to - s.from), growth: 0.0505, lift: 1 / 60, strength: min(1, Double(s.to - s.from) / 600))
    }

    private static func look(_ t: Double, growth: Double, lift: Double, strength: Double) -> WordLook {
        WordLook(light: -edge + (1 + edge) * t, scale: 1 + swell(t, from: -0.05, top: growth * strength, at: 0.7), drop: swell(t, from: 0.01, top: -lift * strength, at: 0.9), glow: min(t / 0.15, 1, (1 - t) / 0.4))
    }

    /// From one value to another at [at], and from there to nothing, without a corner.
    private static func swell(_ t: Double, from: Double, top: Double, at: Double) -> Double {
        func ease(_ x: Double) -> Double { x * x * (3 - 2 * x) }
        return t < at ? from + (top - from) * ease(t / at) : top * (1 - ease((t - at) / (1 - at)))
    }

    // MARK: Held words

    /// Whether it is held long enough to go letter by letter. Joined letters, as in Arabic, can't be taken apart.
    public static func isHeld(_ s: Lyrics.Syllable) -> Bool {
        s.to - s.from >= 1000 && s.text.count > 1 && !s.text.unicodeScalars.contains { (0x0590...0x08FF).contains($0.value) || (0x0900...0x0DFF).contains($0.value) || $0.value > 0xFFFF }
    }

    /// Each letter's look. The one that is sung stands highest, and its neighbours follow it, so a wave goes through the word.
    public static func letters(_ s: Lyrics.Syllable, at ms: Int) -> [WordLook] {
        let count = s.text.count
        if ms < s.from || ms >= s.to { return [WordLook](repeating: ms < s.from ? before : after, count: count) }
        // The last quarter of a second is the whole word's.
        let share = Double(max(s.to - s.from - 250, 1)) / Double(count), at = Double(ms - s.from) / share, active = Int(at)
        return (0..<count).map { n in
            if active >= count { return WordLook(light: 1, scale: 1, drop: 0, glow: max(0, 0.6 - (at - Double(count)))) }
            let far = Double(abs(n - active)), wave = 1 / (1 + pow(far, 2.8)), top = look(at - Double(active), growth: 0.175, lift: 1 / 56, strength: 1)
            var out = n < active ? after : before
            out.scale += (top.scale - 0.95) * wave * (n < active ? 0.6 : 1)
            out.drop += (top.drop - 0.01) * wave
            out.glow = top.glow / (1 + far * 0.9)
            if n == active { out.light = -edge + (1 + edge) * sin((at - Double(active)) * .pi / 2) }
            if n > active { (out.scale, out.drop, out.glow) = (before.scale, before.drop, 0) }
            return out
        }
    }

    // MARK: Rests

    /// The three dots of a rest without words come up one after another, and are all there half a second before the singing: 0 to 1 each.
    public static func dots(from: Int, to: Int, at ms: Int) -> [Double] {
        let length = Double(max(to - from - 550, 1)) / 3
        return (0..<3).map { min(max((Double(ms - from) - Double($0) * length) / length, 0), 1) }
    }
}

extension LyricsRow {
    /// A word of the line that stands large over the cover, and how bright it is: 1 once it was sung.
    public struct Lit: Equatable, Sendable {
        public let text: String
        public let isPart: Bool
        public let light: Double
        /// One that is still to be sung.
        public static let coming = 0.38
    }

    /// The row's words as they light up, each at its own time. Without a time for each word they share the line evenly, so that every song moves the same way.
    public func lit(at ms: Int) -> [Lit] {
        func light(_ part: Double) -> Double { Lit.coming + (1 - Lit.coming) * min(max(part, 0), 1) }
        switch content {
        case .rest: return []
        case .words(let line): return (line.lead.syllables.isEmpty ? line.backing.first ?? line.lead : line.lead).syllables.map { Lit(text: $0.text, isPart: $0.isPart, light: light(Double(ms - $0.from) / Double(max($0.to - $0.from, 1)))) }
        case .line(let text):
            let words = text.split(whereSeparator: \.isWhitespace), length = Double(min(max((to ?? from + 8000) - from, 1), 8000)) * 0.86
            let at = min(max(Double(ms - from) / length, 0), 1) * Double(words.count)
            return words.enumerated().map { Lit(text: String($1), isPart: false, light: light(at - Double($0))) }
        }
    }

    /// Whether it is written from right to left: its own first letter says so, not the phone's language.
    public var isRightToLeft: Bool {
        text.unicodeScalars.first { $0.properties.isAlphabetic }.map { (0x0590...0x08FF).contains($0.value) || (0xFB1D...0xFDFF).contains($0.value) || (0xFE70...0xFEFF).contains($0.value) } ?? false
    }
}

extension Lyrics.Voice {
    /// What a line may break between. Chinese and Japanese are written without spaces, so there it can break after every character: then the next one is joined on without a gap.
    public var words: [(syllables: [Lyrics.Syllable], isJoined: Bool)] {
        var out: [(syllables: [Lyrics.Syllable], isJoined: Bool)] = [], word: [Lyrics.Syllable] = []
        for s in syllables {
            word.append(s)
            let isAlone = s.text.unicodeScalars.last.map { (0x2E80...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) } ?? false
            if !s.isPart || isAlone { out.append((word, s.isPart)); word = [] }
        }
        if !word.isEmpty { out.append((word, false)) }
        return out
    }
}
