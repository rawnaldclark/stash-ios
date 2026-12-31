import Foundation

/// How far a station goes from what it starts from: Android's "How far from it".
public enum RadioReach: String, CaseIterable, Sendable {
    case close, mixed, far

    /// The places in Last.fm's list of like artists it draws on, once the start's own family is taken out of it.
    var ranks: ClosedRange<Int> {
        switch self {
        case .close: 1...12
        case .mixed: 4...40
        case .far: 15...100
        }
    }

    /// How many of an artist's best known songs a pick may be one of.
    var songs: Int {
        switch self {
        case .close: 10
        case .mixed: 25
        case .far: 50
        }
    }

    /// How much the artist at [rank] counts. [widened]: how many places past its band the station has had to go.
    func weight(rank: Int, widened: Int = 0) -> Double {
        if rank < ranks.lowerBound || rank > ranks.upperBound + widened { return 0 }
        if rank > ranks.upperBound { return 0.5 }
        return self == .mixed && !(6...25).contains(rank) ? 0.6 : 1
    }

    /// The chance of an artist's song at [place], where 0 is the best known.
    func weight(song place: Int) -> Double {
        switch self {
        case .close: 1 / (1 + Double(place) / 4)
        case .mixed: 1 / (1 + Double(place) / 10)
        case .far: Double(place + 5) / 50
        }
    }
}

/// Which artists a station draws on, and whose turn it is (Android's StationPlan). It asks nobody.
enum StationPlan {
    /// Somebody like one of the artists a station starts from; how near, 0 to 1.
    struct Like: Equatable, Sendable {
        var name: String, match: Double
    }

    /// One artist it starts from, how much they count, and who is like them, the nearest first.
    struct Start: Sendable {
        var name: String, weight: Double, like: [Like]
    }

    struct Artist: Equatable, Sendable {
        let name, key: String
        let score: Double
        /// Which of the artists it started from they are like.
        let near: [String]
    }

    /// Below this many, all who are like an artist count, however far the station goes: a short list has no famous end to go past.
    static let shortList = 40
    /// An artist comes back after this many songs at the earliest, and somebody of the same family after this many.
    static let artistGap = 8, familyGap = 4

    /// The artists, first to last. The start's own family (its other names, its side projects) is taken out before places are counted. Who is like several of the starts leads, so
    /// a station from five songs sounds like the five together. The order is another one each day: that is [seed].
    static func rank(_ starts: [Start], reach: RadioReach, seed: UInt64, widened: Int = 0, isOut: (String) -> Bool = { _ in false }, isFamily: (String) -> Bool) -> [Artist] {
        var sum: [String: Double] = [:], near: [String: [String]] = [:], names: [String: String] = [:], order: [String] = []
        for start in starts {
            var rank = 0
            for like in start.like where !isFamily(like.name) {
                rank += 1
                let band = start.like.count < shortList ? 1 : reach.weight(rank: rank, widened: widened), key = SongWords.name(like.name)
                if band == 0 || key.isEmpty { continue }
                if names[key] == nil { names[key] = like.name; order.append(key) }
                sum[key, default: 0] += start.weight * max(like.match, 0.01).squareRoot() * band
                if near[key]?.contains(start.name) != true { near[key, default: []].append(start.name) }
            }
        }
        let all = order.filter { !isOut($0) }.map { key in
            let near = near[key] ?? [], score = (sum[key] ?? 0) * (1 + 0.5 * Double(near.count - 1)) * (0.7 + 0.6 * SameChance.of(key, seed))
            return Artist(name: names[key] ?? key, key: key, score: score, near: near)
        }
        return all.enumerated().sorted { ($0.element.score, $1.offset) > ($1.element.score, $0.offset) }.map(\.element)
    }

    /// Whether the song at [place] is one of the start's own: the first is, then one in six of the first twelve, then one in ten.
    static func isStartsTurn(_ place: Int) -> Bool { place < 12 ? place % 6 == 0 : (place - 12) % 10 == 4 }

    /// One of [weights]' places, by their weight; nil when all are zero.
    static func pick(_ weights: [Double], _ chance: Double) -> Int? {
        let total = weights.reduce(0, +)
        guard total > 0 else { return nil }
        var left = chance * total
        for (place, weight) in weights.enumerated() {
            left -= weight
            if left < 0 { return place }
        }
        return weights.lastIndex { $0 > 0 }
    }
}

/// An artist, their other names, their bands, and what else the people in those make. Last.fm's nearest to an artist are often the same people (MF DOOM's first four are all his), so
/// for a station they count as the artist it started from.
struct ArtistFamily: Equatable, Sendable {
    var keys: Set<String>

    /// What the name alone tells.
    init(_ name: String, with others: [String] = []) { keys = Set(([name] + others).flatMap(Self.credits)) }

    func has(_ name: String) -> Bool { Self.credits(name).contains(where: keys.contains) }

    /// The names inside a credit: "MF DOOM feat. Ghostface Killah", "Bicep, Lauren Duffus & Soarr", "✝✝✝ (Crosses)". "&" parts only a credit that also has a comma or a "feat.":
    /// by itself it is as often a band's name.
    static func credits(_ credit: String) -> [String] {
        let bare = credit.replacing(#"[(\[][^)\]]+[)\]]"#, " ").trimmingCharacters(in: .whitespaces)
        var out = [credit]
        if bare != credit.trimmingCharacters(in: .whitespaces) {
            out.append(bare)
            var rest = credit[...]
            while let open = rest.firstIndex(where: { "([".contains($0) }), let close = rest[open...].firstIndex(where: { ")]".contains($0) }) {
                out.append(String(rest[rest.index(after: open)..<close]))
                rest = rest[rest.index(after: close)...]
            }
        }
        let cut = bare.replacing(#"(?i)\s+(?:feat\.?|ft\.?|featuring|with|x|vs\.?)\s+"#, "\u{1F}").replacingOccurrences(of: ",", with: "\u{1F}")
        if cut.contains("\u{1F}") { out += cut.replacing(#"(?i)\s+(?:&|and)\s+"#, "\u{1F}").components(separatedBy: "\u{1F}") }
        return out.map(SongWords.name).filter { !$0.isEmpty }.unique { $0 }
    }
}
