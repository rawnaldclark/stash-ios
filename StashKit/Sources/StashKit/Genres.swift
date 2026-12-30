import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The genres of what was listened to, by its artists: Android's GenreNormalizer and TopGenresCalculator. Last.fm's listeners tag artists with whatever they like; only
/// what is a genre counts, each spelled one way.
public enum Genres {
    /// How much of the listening one genre has.
    public struct Share: Equatable, Identifiable, Sendable {
        /// "hip-hop".
        public let id: String
        /// Of all the listening, 0 to 1, also of that whose genre isn't known.
        public let share: Double
        /// The artists that give it the most time.
        public let artists: [String]
        public var name: String { GenreNames.shown(id) }
    }

    public struct Top: Equatable, Sendable {
        public var all: [Share] = []
        /// How much of the listening has a known genre, 0 to 1.
        public var known = 0.0
        public init(all: [Share] = [], known: Double = 0) { self.all = all; self.known = known }
        /// Less than half: a first place would be a guess.
        public var isShown: Bool { !all.isEmpty && known >= 0.5 }

        /// "Share of your listening time · Genres from Last.fm".
        public var credit: String { (known >= 0.95 ? "Share of your listening time" : "Genre known for \(Int(known * 100))% of your listening") + " · Genres from Last.fm" }

        /// Said in place of the list while too little is known. [any]: some artists have genres already.
        public func thin(any: Bool) -> String {
            let percent = Int(known * 100)
            if percent > 0 { return "We know the genre of \(percent)% of your listening in this period so far. Genres show up here once that's half or more." }
            return any ? "Not enough to rank genres for this period yet." : "Genres for your artists are still on their way from Last.fm. They show up here once they've arrived."
        }
    }

    /// "34%", and "<1%" for one that is hardly there.
    public static func percent(_ share: Double) -> String {
        let percent = Int((share * 100).rounded())
        return percent < 1 ? "<1%" : "\(percent)%"
    }

    // MARK: From tags

    /// "rap" as a bar next to "Hip-Hop" would say the same thing twice, and a piano isn't a genre.
    private static let synonyms = GenreNames.synonyms.merging(["rap": "hip-hop"]) { a, _ in a }
    private static let all = GenreNames.more.union(GenreNames.menu.flatMap(\.genres)).subtracting(["piano", "rap"])
    private static let squashed = Dictionary(all.map { (squash($0), $0) }, uniquingKeysWith: { a, _ in a })
    private static func squash(_ s: String) -> String { s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "") }

    /// The genre that a tag stands for; nil for "seen live", "british" or "80s".
    static func genre(_ tag: String) -> String? {
        var tag = tag.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: " & ", with: " and ")
        tag = tag.replacing(#"\s+"#, " ").replacing(#"\bhip[\s-]?hop\b"#, "hip-hop")
        func look(_ words: String) -> String? { words.isEmpty ? nil : synonyms[words] ?? (all.contains(words) ? words : squashed[squash(words)]) }
        return look(tag) ?? (tag.hasSuffix(" music") ? look(String(tag.dropLast(6))) : nil)
    }

    /// An artist's genres, three at most, the strongest first and counted as 1. A wide one goes where a narrower one of its kind is there: "rock" next to "indie rock".
    static func of(_ tags: [SongTag]) -> [SongTag] {
        var found: [String: Double] = [:]
        // Two spellings are the same listeners twice.
        for tag in tags where tag.weight > 0 { if let genre = genre(tag.name) { found[genre] = max(found[genre] ?? 0, tag.weight) } }
        guard let most = found.values.max(), most >= 0.05 else { return [] }
        let strong = found.filter { $0.value >= 0.05 && $0.value >= most * 0.25 }
        let narrow = strong.filter { one in !strong.keys.contains { covers(one.key, $0) } }
        let top = ranked(narrow).prefix(3), best = top.first?.value ?? 1
        return top.map { SongTag($0.key, min(1, $0.value / best)) }
    }

    /// The strongest first, and those that are as strong by their names.
    private static func ranked(_ found: [String: Double]) -> [(key: String, value: Double)] { found.sorted { a, b in a.value == b.value ? a.key < b.key : a.value > b.value } }

    /// Whether [wide]'s words are inside [narrow]'s: "soul" in "neo-soul". Rap is hip-hop.
    static func covers(_ wide: String, _ narrow: String) -> Bool {
        guard wide != narrow else { return false }
        func words(_ s: String) -> [Substring] { s.split { $0 == " " || $0 == "-" } }
        let inside = words(narrow)
        func isIn(_ form: [Substring]) -> Bool {
            guard form.count < inside.count else { return false }
            return (0...inside.count - form.count).contains { (at: Int) -> Bool in Array(inside[at..<at + form.count]) == form }
        }
        return isIn(words(wide)) || (wide == "hip-hop" && isIn(["rap"]))
    }

    // MARK: Whose they are

    /// Names with a comma that are one act.
    private static let withComma = ["Earth, Wind & Fire", "Tyler, The Creator", "Blood, Sweat & Tears"]

    /// The act that a credit's genres are looked up under: the first one, without who is featured. "Drake, 21 Savage" and "Drake feat. Rihanna" are Drake's.
    static func act(_ credit: String) -> String {
        let credit = LastFm.plain(artist: credit.trimmingCharacters(in: .whitespaces))
        let whole = withComma.first { credit.lowercased().hasPrefix($0.lowercased()) }
        let first = whole.map { String(credit.prefix($0.count)) } ?? String(credit.prefix { $0 != "," }).trimmingCharacters(in: .whitespaces)
        let act = first.replacing(#"(?i)\s*[(\[]\s*(?:feat\.?|ft\.?|featuring)\s.*$|\s+(?:feat\.?|ft\.?|featuring)\s.*$"#, "").trimmingCharacters(in: .whitespaces)
        return act.isEmpty ? first : act
    }

    /// Each artist's time is split over their genres by how strong those are. [known]: genres by act, folded.
    static func top(_ artists: [(credit: String, ms: Int)], _ known: [String: [SongTag]], limit: Int = 100) -> Top {
        var total = 0.0, covered = 0.0, times: [String: Double] = [:], from: [String: [String: (name: String, ms: Double, most: Int)]] = [:]
        for (credit, ms) in artists where ms > 0 {
            total += Double(ms)
            let act = act(credit), key = fold(act), genres = known[key] ?? [], sum = genres.reduce(0) { $0 + $1.weight }
            guard sum > 0 else { continue }
            covered += Double(ms)
            for genre in genres {
                let part = Double(ms) * genre.weight / sum
                times[genre.name, default: 0] += part
                let had = from[genre.name]?[key]
                // An act is called as its most heard credit spells it.
                from[genre.name, default: [:]][key] = (ms > had?.most ?? 0 ? act : had?.name ?? act, (had?.ms ?? 0) + part, max(ms, had?.most ?? 0))
            }
        }
        guard total > 0 else { return Top() }
        let all = ranked(times).prefix(limit).map { genre, ms -> Share in
            let givers = (from[genre] ?? [:]).values.sorted { a, b in a.ms == b.ms ? a.name < b.name : a.ms > b.ms }
            return Share(id: genre, share: min(1, ms / total), artists: givers.prefix(3).map(\.name))
        }
        return Top(all: all, known: min(1, covered / total))
    }
}

extension LibraryStore {
    /// By act, folded: its genres, or none when Last.fm has none, and when to ask again.
    static let genresSchema = ["CREATE TABLE artist_genres (artist TEXT PRIMARY KEY, genres TEXT NOT NULL, again_at REAL NOT NULL) WITHOUT ROWID"]

    func genres() throws -> [String: [SongTag]] {
        Dictionary(try db.query("SELECT artist, genres FROM artist_genres WHERE genres <> ''") { r in
            (r.text(0) ?? "", (r.text(1) ?? "").split(separator: "\n").compactMap { line -> SongTag? in
                let parts = line.split(separator: "\t")
                return parts.count == 2 ? Double(parts[1]).map { SongTag(String(parts[0]), $0) } : nil
            })
        }) { a, _ in a }
    }

    /// The acts to ask about, the most heard first.
    func actsWithoutGenres(at now: Date) throws -> [String] {
        let known = Set(try db.query("SELECT artist FROM artist_genres WHERE again_at > ?", [.real(now.timeIntervalSince1970)]) { $0.text(0) ?? "" })
        var seen = Set<String>()
        return try db.query("SELECT artist FROM plays WHERE artist <> '' GROUP BY LOWER(artist) ORDER BY COUNT(*) DESC, MAX(started_at) DESC") { Genres.act($0.text(0) ?? "") }
            .filter { !$0.isEmpty && !known.contains(fold($0)) && seen.insert(fold($0)).inserted }
    }

    /// [genres]: nil when the question failed. One that had some keeps them.
    func setGenres(_ genres: [SongTag]?, of act: String, at now: Date) throws {
        let words = (genres ?? []).map { "\($0.name)\t\($0.weight)" }.joined(separator: "\n"), days = genres == nil ? 1.0 : words.isEmpty ? 90 : 180
        try db.run("INSERT INTO artist_genres (artist, genres, again_at) VALUES (?, ?, ?) ON CONFLICT (artist) DO UPDATE SET genres = CASE WHEN excluded.genres = '' THEN genres ELSE excluded.genres END, again_at = excluded.again_at",
                   [.text(fold(act)), .text(words), .real(now.timeIntervalSince1970 + days * 86_400)])
    }
}

/// Asks Last.fm for the genres of the artists that were heard (Android's ArtistGenreWorker).
public actor GenreFinder {
    private let store: LibraryStore
    private let lastFm: LastFm
    private let now: @Sendable () -> Date
    private var isLooking = false

    public init(path: String, lastFm: LastFm, now: @escaping @Sendable () -> Date = { Date() }) throws { store = try LibraryStore(path: path); self.lastFm = lastFm; self.now = now }

    /// With what the app has: the library at [path], and what Last.fm said kept next to it.
    public init(path: String, keys: LastFmKeys, send: @escaping Send) throws {
        try self.init(path: path, lastFm: LastFm(keys, path: URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("lastfm.db").path, send: send))
    }

    /// Looks until every artist has been asked about, or Last.fm won't answer. [found] is told now and then when there is something new. True when there was.
    @discardableResult
    /// [library]: the artists of the library too, for its songs by genre.
    public func look(library: Bool = false, _ found: @escaping @Sendable () async -> Void = {}) async -> Bool {
        guard !isLooking, var acts = try? store.actsWithoutGenres(at: now()) else { return false }
        if library, let more = try? store.libraryActsWithoutGenres(at: now()) { acts = (acts + more).unique { fold($0) } }
        guard !acts.isEmpty else { return false }
        isLooking = true
        defer { isLooking = false }
        var failures = 0, new = 0, all = 0
        for act in acts {
            if Task.isCancelled { break }
            do {
                let genres = Genres.of(try await lastFm.tags(ofArtist: act, .patient))
                try? store.setGenres(genres, of: act, at: now())
                failures = 0
                if !genres.isEmpty { new += 1; all += 1 }
            } catch let problem as LastFmProblem where problem.isNothing { try? store.setGenres([], of: act, at: now()) } catch {
                // No network and "slow down" say nothing about the artist: they are asked about next time.
                switch error {
                case LastFmProblem.slowDown, is URLError, is CancellationError: break
                default: try? store.setGenres(nil, of: act, at: now())
                }
                failures += 1
                if failures == 5 || (error as? URLError)?.code == .notConnectedToInternet { break }
            }
            if new == 20 { new = 0; await found() }
        }
        if new > 0 { await found() }
        return all > 0
    }
}
