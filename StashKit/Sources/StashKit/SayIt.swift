import Foundation

/// The mix builder's "Say it" line (Android's SayIt): typed words are read against what Stash knows, the genres, the feelings, years and the
/// listener's own artists. It is plain matching on the phone, and nothing is sent anywhere. A word it can't place is handed back, never guessed at.
public enum SayIt {
    public enum Chip: Hashable, Sendable {
        case genre(String), mood(Mood), years(Int, Int), artist(String)
    }

    public struct Read: Equatable, Sendable {
        public var chips: [Chip] = []
        public var unknown: [String] = []
    }

    /// Words that ask for nothing by themselves.
    private static let filler: Set<String> = [
        "a", "an", "and", "the", "of", "in", "from", "with", "some", "music", "songs", "song", "mix", "playlist", "like", "but", "please", "me", "play", "i", "want", "make", "give", "to",
        "for", "stuff", "tracks", "or", "plus", "era", "years", "year", "early", "late", "mid", "vibes", "vibe", "feel", "mood", "that", "is", "s",
    ]
    private static let decades = ["fifties": 1950, "sixties": 1960, "seventies": 1970, "eighties": 1980, "nineties": 1990, "noughties": 2000, "aughts": 2000]

    private static func squash(_ s: String) -> String { MixFit.spoken(s).replacingOccurrences(of: " ", with: "") }

    private static let menu: [String: String] = Dictionary(GenreNames.menu.flatMap(\.genres).map { (squash($0), $0) }) { a, _ in a }

    /// A feeling's name, and the words that say it where they aren't a genre on the menu too.
    private static let moods: [String: Mood] = {
        var all: [String: Mood] = [:]
        for mood in Mood.allCases { for tag in mood.tags where menu[squash(tag)] == nil && all[squash(tag)] == nil { all[squash(tag)] = mood } }
        for mood in Mood.allCases { all[mood.rawValue] = mood }
        return all.merging(["melancholic": .melancholy, "chilled": .chill, "relaxed": .chill, "relaxing": .chill]) { a, _ in a }
    }()

    private static let genres: [String: String] = {
        var named = Dictionary(GenreNames.more.map { (squash($0), $0) }) { a, _ in a }.filter { moods[$0.key] == nil }
        named.merge(menu) { $1 }
        // Another spelling is only needed where its words aren't genres already: "lofi hip hop" stays two picks.
        func isRead(_ words: ArraySlice<String>) -> Bool {
            guard let first = words.first else { return true }
            if filler.contains(first) { return isRead(words.dropFirst()) }
            return (1...words.count).contains { n in named[words.prefix(n).joined()] != nil && isRead(words.dropFirst(n)) }
        }
        let spelled = GenreNames.synonyms.filter { !isRead(MixFit.spoken($0.key).split(separator: " ").map(String.init)[...]) }
            .map { (squash($0.key), $0.value) }.filter { !$0.0.isEmpty && moods[$0.0] == nil }
        return named.merging(spelled) { a, _ in a }
    }()

    public static func read(_ text: String, artists: [String] = []) -> Read {
        var found = Read(), spans: [(Int, Int)] = [], rest = " \(text.lowercased()) "
        /// Takes out what [pattern] matches, and gives each match's groups.
        func take(_ pattern: String, _ use: ([String]) -> Void) {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            let all = NSRange(rest.startIndex..., in: rest)
            for m in regex.matches(in: rest, range: all) { use((1..<m.numberOfRanges).map { Range(m.range(at: $0), in: rest).map { String(rest[$0]) } ?? "" }) }
            rest = regex.stringByReplacingMatches(in: rest, range: all, withTemplate: " ")
        }
        // Years first: their digits and dashes say nothing to what follows.
        take(#"\b((?:19|20)\d{2})\s*(?:-|–|—|to|until|through)\s*((?:19|20)\d{2})\b"#) { groups in
            let a: Int = Int(groups[0]) ?? 0, b: Int = Int(groups[1]) ?? 0
            spans.append((min(a, b), max(a, b)))
        }
        take(#"(?<!\d)(?:((?:19|20)\d)0|'?(\d)0)'?s\b"#) { groups in
            var start = (Int(groups[0]) ?? 0) * 10
            // "80s" is the 1980s, "20s" the 2020s.
            if let decade = Int(groups[1]) { start = (decade <= 2 ? 2000 : 1900) + decade * 10 }
            spans.append((start, start + 9))
        }
        take(#"\b((?:19|20)\d{2})\b"#) { groups in
            let year: Int = Int(groups[0]) ?? 0
            spans.append((year, year))
        }

        let known = Dictionary(artists.map { (SongWords.name($0), $0) }) { a, _ in a }.filter { $0.key.count >= 2 }
        let words = MixFit.spoken(rest).split(separator: " ").map(String.init)
        var i = 0
        while i < words.count {
            var took = 0
            for n in stride(from: min(5, words.count - i), to: 0, by: -1) {
                let run = words[i..<i + n], key = run.joined()
                if let genre = genres[key] { found.chips.append(.genre(genre)) } else if let mood = moods[key] { found.chips.append(.mood(mood)) } else if let start = decades[key] {
                    spans.append((start, start + 9))
                } else if let artist = known[SongWords.name(run.joined(separator: " "))] { found.chips.append(.artist(artist)) } else { continue }
                took = n
                break
            }
            if took == 0, !filler.contains(words[i]) { found.unknown.append(words[i]) }
            i += max(took, 1)
        }
        // Several spans of years make one: a mix has one.
        if let from = spans.map(\.0).min(), let to = spans.map(\.1).max() { found.chips.append(.years(from, to)) }
        var seen = Set<Chip>(), told = Set<String>()
        return Read(chips: found.chips.filter { seen.insert($0).inserted }, unknown: found.unknown.filter { told.insert($0).inserted })
    }
}
