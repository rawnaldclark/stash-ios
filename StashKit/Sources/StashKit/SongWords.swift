import Foundation

/// One song's words, for comparing what comes from different places: Android's TrackCanonical. Loose on purpose: brackets and featuring
/// credits make no difference, so "Song (Live)" and "Song" are the same here. Whether a song may be played for another is `SongMatch`'s to say.
enum SongWords {
    /// "artist|title".
    static func key(_ artist: String, _ title: String) -> String { self.artist(artist) + "|" + self.title(title) }

    static func title(_ title: String) -> String {
        var s = title
        // Most titles have neither, and looking for them is what takes time in a big library.
        if s.contains(where: { $0 == "(" || $0 == "[" }) { s = s.replacing(#"\s*[(\[][^)\]]*[)\]]"#, "") }
        if s.range(of: "ft", options: .caseInsensitive) != nil || s.range(of: "feat", options: .caseInsensitive) != nil {
            s = s.replacing(#"(?i)\s*(feat\.?|ft\.?|featuring)\s+.*"#, "")
        }
        return s.lowercased().trimmingCharacters(in: .whitespaces)
    }

    /// The names of a credit, sorted: "B & A" is "a, b".
    static func artist(_ artist: String) -> String {
        guard artist.contains(where: { ",;&/".contains($0) }) || artist.range(of: " and ", options: .caseInsensitive) != nil else {
            return artist.lowercased().trimmingCharacters(in: .whitespaces)
        }
        return artist.replacing(#"(?i)\s*[,;&/]\s*|\s+(?:and|&)\s+"#, "\u{1F}").components(separatedBy: "\u{1F}")
            .map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.sorted().joined(separator: ", ")
    }

    /// Whether the words say nothing: a title that is only brackets, or no artist.
    static func isBlank(_ key: String) -> Bool { key.hasPrefix("|") || key.hasSuffix("|") }

    /// One spelling of an artist's name: "bsd.u", "[bsd.u]" and "BSD.U" are one artist. Letters, digits and symbols count, in any script; a
    /// name made only of punctuation keeps it.
    static func name(_ artist: String) -> String {
        var n = artist.precomposedStringWithCompatibilityMapping.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "&", with: " and ")
        if n.hasPrefix("the ") { n = String(n.dropFirst(4)) }
        let kept = n.unicodeScalars.filter { s in
            if CharacterSet.alphanumerics.contains(s) { return true }
            switch s.properties.generalCategory {
            case .mathSymbol, .currencySymbol, .otherSymbol, .modifierSymbol: return true
            default: return false
            }
        }
        return kept.isEmpty ? n.filter { !$0.isWhitespace } : String(String.UnicodeScalarView(kept))
    }
}

/// Chance that comes out the same each time for the same seed (SplitMix64): a mix keeps its order all day, on every phone.
struct SameChance: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed }
    init(_ words: String) { self.init(words.utf8.reduce(0xcbf2_9ce4_8422_2325) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }) }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// 0 to 1, for these words.
    static func of(_ words: String, _ seed: UInt64) -> Double {
        var chance = SameChance(SameChance(words).state ^ seed)
        return Double.random(in: 0..<1, using: &chance)
    }
}

extension String {
    func replacing(_ pattern: String, _ with: String) -> String { replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
}
