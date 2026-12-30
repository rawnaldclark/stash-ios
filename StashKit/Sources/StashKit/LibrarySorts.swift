import Foundation

/// A list of the Library with a sort of its own (Android's SortList). Each offers only what its rows have.
public enum LibraryList: String, CaseIterable, Sendable {
    case songs, liked, playlists, artists, albums, artistPage

    public var sorts: [SongSort] {
        switch self {
        case .songs: [.recentlyAdded, .title, .artist, .album, .mostPlayed, .recentlyPlayed, .duration, .fileSize, .genre]
        case .liked: [.recentlyAdded, .title, .artist, .album, .mostPlayed, .recentlyPlayed, .duration, .fileSize]
        case .playlists: [.recentlyAdded, .title, .mostSongs]
        case .artists: [.mostSongs, .title, .recentlyAdded, .mostPlayed, .recentlyPlayed, .duration]
        case .albums: [.recentlyAdded, .title, .artist, .mostSongs]
        case .artistPage: [.album, .title, .mostPlayed, .recentlyAdded]
        }
    }

    /// What it opens with.
    public var standard: SongSort { sorts[0] }

    /// The name [sort] has in this list.
    public func name(of sort: SongSort) -> String {
        switch sort {
        case .recentlyAdded: self == .liked ? "Recently liked" : "Recently added"
        case .title: [.playlists, .artists, .albums].contains(self) ? "A – Z" : "Title"
        case .artist: "Artist"
        case .album: "Album"
        case .mostPlayed: "Most played"
        case .recentlyPlayed: "Recently played"
        case .duration: self == .artists ? "Total length" : "Duration"
        case .fileSize: "File size"
        case .mostSongs: "Most songs"
        case .genre: "Genre"
        }
    }

    /// Where the sort is kept. The songs' is the one that all lists had before.
    public var key: String { self == .songs ? "library.sort" : "library.sort." + rawValue }
}

/// What a sort or a filter needs to know that isn't in the song itself. Read only when one of them asks.
public struct SongFacts: Equatable, Sendable {
    /// By `Track` id.
    public var lastPlayed: [Int64: Date] = [:]
    /// By `Track` id: the services that have it.
    public var services: [Int64: Set<String>] = [:]
    /// By artist, folded; `asked` also has those that Last.fm knows no genre of.
    public var genres: [String: [SongTag]] = [:], asked = Set<String>()
    /// By file name: how many bytes it has, and for a lossless one its samples a second.
    public var sizes: [String: Int] = [:], rates: [String: Int] = [:]
    public init() {}
}

extension ListeningReader {
    /// What the library itself knows of this.
    public func facts(plays: Bool, services: Bool, genres: Bool) throws -> SongFacts { try store.facts(plays: plays, services: services, genres: genres) }
}

extension LibraryStore {
    func facts(plays: Bool, services: Bool, genres: Bool) throws -> SongFacts {
        var facts = SongFacts()
        if plays {
            for (id, at) in try db.query("SELECT COALESCE(p.track_id, s.track_id, -s.id) AS track, MAX(p.started_at) FROM plays p LEFT JOIN songs s ON s.id = p.song_id GROUP BY 1 HAVING track IS NOT NULL",
                                         [], { ($0.int(0), $0.real(1) ?? 0) }) { facts.lastPlayed[id] = Date(timeIntervalSince1970: at) }
        }
        if services {
            for (id, service) in try db.query("SELECT DISTINCT COALESCE(track_id, -id), service FROM songs WHERE service <> ?", [.text(Self.fileService)], { ($0.int(0), $0.text(1) ?? "") }) {
                facts.services[id, default: []].insert(service)
            }
        }
        if genres {
            facts.genres = try self.genres()
            facts.asked = Set(try db.query("SELECT artist FROM artist_genres") { $0.text(0) ?? "" })
        }
        return facts
    }

    /// The artists of the whole library whose genres aren't known, those with the most songs first.
    func libraryActsWithoutGenres(at now: Date) throws -> [String] {
        let known = Set(try db.query("SELECT artist FROM artist_genres WHERE again_at > ?", [.real(now.timeIntervalSince1970)]) { $0.text(0) ?? "" })
        var counts: [String: (act: String, songs: Int)] = [:]
        for song in try tracks() + streams() {
            let act = Genres.act(song.artist), key = fold(act)
            if !act.isEmpty, !known.contains(key) { counts[key, default: (act, 0)].songs += 1 }
        }
        return counts.sorted { ($1.value.songs, $0.key) < ($0.value.songs, $1.key) }.map(\.value.act)
    }
}

// MARK: Only some of the songs

/// Which of the Library's songs are listed (Android's SourceFilter).
public enum SongFilter: String, CaseIterable, Sendable {
    case all, youTube, spotify, flac, nonFlac, downloaded, notDownloaded

    public var name: String {
        switch self {
        case .all: "All"
        case .youTube: "YouTube"
        case .spotify: "Spotify"
        case .flac: "FLAC"
        case .nonFlac: "Non-FLAC"
        case .downloaded: "Downloaded"
        case .notDownloaded: "Not downloaded"
        }
    }

    /// What can be picked. Offline every song has its file.
    public static func offered(isOnline: Bool) -> [Self] { allCases.filter { isOnline || ($0 != .downloaded && $0 != .notDownloaded) } }

    /// Its name with the sample rate it is narrowed to: "96 kHz FLAC".
    private func name(_ rate: Int?) -> String { self == .flac ? rate.map { $0 == Self.unknownRate ? "unknown-rate FLAC" : Self.rateName($0) + " FLAC" } ?? name : name }

    /// Said on the Library's page while it narrows the songs, since it is kept; nil for all of them.
    public func said(rate: Int?) -> String? {
        switch self {
        case .all: nil
        case .notDownloaded: "Showing songs that aren't downloaded"
        case .flac where rate == Self.unknownRate: "Showing FLAC with no known sample rate"
        default: "Showing \(name(rate)) only"
        }
    }

    /// Said in place of the songs when it has none, also with a search; nil when it isn't what leaves them out.
    public func nothing(rate: Int?, matching query: String) -> String? {
        let words = query.trimmingCharacters(in: .whitespaces)
        switch self {
        case .all: return nil
        case .notDownloaded: return words.isEmpty ? "No songs in your library that aren't downloaded" : "No songs that aren't downloaded match “\(words)”"
        default: return words.isEmpty ? "No \(name(rate)) songs in your library" : "No \(name(rate)) songs match “\(words)”"
        }
    }

    /// A file whose rate can't be read has this one, so that the rates together have every FLAC.
    public static let unknownRate = 0
    /// "44.1 kHz".
    public static func rateName(_ rate: Int) -> String {
        guard rate > 0 else { return "Unknown" }
        let hundreds = (rate + 5) / 10
        return hundreds % 100 == 0 ? "\(hundreds / 100) kHz" : hundreds % 10 == 0 ? "\(hundreds / 100).\(hundreds / 10 % 10) kHz" : "\(hundreds / 100)." + String(format: "%02d", hundreds % 100) + " kHz"
    }
}

extension Sequence where Element == Track {
    /// [rate]: with FLAC, only those of one sample rate.
    public func only(_ filter: SongFilter, _ facts: SongFacts, rate: Int? = nil) -> [Track] {
        switch filter {
        case .all: Array(self)
        case .spotify: self.filter { facts.services[$0.id]?.contains("spotify") == true }
        // Songs from Search and those that were found for a mix come from YouTube too.
        case .youTube: self.filter { t in facts.services[t.id].map { !$0.contains("spotify") && !$0.isDisjoint(with: [LibraryStore.pickedFrom, LibraryStore.found]) } ?? false }
        case .flac: self.filter { $0.isHere && $0.isLossless && (rate == nil || rate == facts.rates[$0.fileName] ?? SongFilter.unknownRate) }
        case .nonFlac: self.filter { $0.isHere && !$0.isLossless }
        case .downloaded: self.filter(\.isHere)
        case .notDownloaded: self.filter { !$0.isHere }
        }
    }

    /// The sample rates that the lossless songs come in, the lowest first and what isn't known last.
    public func rates(_ facts: SongFacts) -> [Int] {
        Set(only(.flac, facts).map { facts.rates[$0.fileName] ?? SongFilter.unknownRate }).sorted { $1 == SongFilter.unknownRate ? $0 != $1 : $0 != SongFilter.unknownRate && $0 < $1 }
    }
}

/// The samples a second of a FLAC file, from its first bytes.
public enum SoundRate {
    /// How much of the file it takes.
    public static let bytes = 42
    public static func flac(_ head: Data) -> Int? {
        let b = [UInt8](head)
        guard b.count >= bytes, b.starts(with: Array("fLaC".utf8)), b[4] & 0x7F == 0 else { return nil }
        return FlacFacts(Array(b[8..<bytes]))?.sampleRate
    }
}

// MARK: Artists, albums and playlists

extension Sequence where Element == SongGroup {
    public func sorted(by sort: SongSort, _ facts: SongFacts = SongFacts()) -> [SongGroup] {
        let named = map { (key: [fold($0.name), $0.id], group: $0) }.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.group)
        func most(_ number: (SongGroup) -> Double) -> [SongGroup] { named.map { (number($0), $0) }.sorted { $0.0 > $1.0 }.map(\.1) }
        return switch sort {
        case .recentlyAdded: most { $0.tracks.map(\.addedAt).max()?.timeIntervalSince1970 ?? 0 }
        case .artist: named.map { (fold($0.artist ?? ""), $0) }.sorted { ($0.0.isEmpty ? 1 : 0, $0.0) < ($1.0.isEmpty ? 1 : 0, $1.0) }.map(\.1)
        case .mostPlayed: most { Double($0.tracks.reduce(0) { $0 + $1.playCount }) }
        case .recentlyPlayed: most { $0.tracks.compactMap { facts.lastPlayed[$0.id] }.max()?.timeIntervalSince1970 ?? 0 }
        case .duration: most { Double($0.tracks.reduce(0) { $0 + $1.durationMs }) }
        case .mostSongs: most { Double($0.tracks.count) }
        case .title, .album, .fileSize, .genre: named
        }
    }
}

extension Sequence where Element == Playlist {
    /// The pinned ones lead, in the same order among themselves.
    public func sorted(by sort: SongSort) -> [Playlist] {
        let all = inOrder(sort)
        return all.filter(\.isPinned) + all.filter { !$0.isPinned }
    }

    private func inOrder(_ sort: SongSort) -> [Playlist] {
        let named = map { (fold($0.name), $0) }.sorted { ($0.0, $0.1.id) < ($1.0, $1.1.id) }.map(\.1)
        return switch sort {
        case .title: named
        case .mostSongs: named.sorted { $0.count > $1.count }
        default: named.sorted { ($0.addedAt ?? .distantPast) > ($1.addedAt ?? .distantPast) }
        }
    }
}

// MARK: By genre

/// One genre's songs (Android's GenreSection).
public struct GenreSection: Identifiable, Equatable, Sendable {
    /// "hip-hop"; empty for the songs whose artist has no genre, or none yet.
    public let id: String
    public let tracks: [Track]
    /// In that last one: how many artists Last.fm hasn't been asked about, and whether it had none for some of the others.
    public var lookingUp = 0, hasNone = false

    public var name: String { id.isEmpty ? "No genre yet" : GenreNames.shown(id) }
    /// What stands under the last one's name.
    public var notes: [String] {
        guard id.isEmpty else { return [] }
        return (lookingUp == 0 ? [] : [lookingUp == 1 ? "Still looking up the genre of 1 artist. It moves into place when it arrives."
                                       : "Still looking up genres for \(lookingUp) artists. They move into place as they arrive."])
            + (hasNone ? ["Last.fm has no genre for these artists. Most are channels that upload other people's songs, not artists."] : [])
    }

    /// A song is under its artist's strongest genre. The genres are in the order of their names, their songs by artist and title.
    public static func of(_ songs: [Track], _ facts: SongFacts) -> [GenreSection] {
        var acts: [String: String] = [:], genres: [String: String] = [:]
        func act(_ song: Track) -> String {
            if let known = acts[song.artist] { return known }
            let act = fold(Genres.act(song.artist))
            acts[song.artist] = act
            return act
        }
        func genre(_ act: String) -> String {
            if let known = genres[act] { return known }
            var best: SongTag?
            for tag in facts.genres[act] ?? [] where !tag.name.isEmpty && tag.weight > (best?.weight ?? 0) { best = tag }
            genres[act] = best?.name ?? ""
            return best?.name ?? ""
        }
        let byGenre: [String: [Track]] = Dictionary(grouping: songs) { genre(act($0)) }
        let sections: [GenreSection] = byGenre.map { (id: String, songs: [Track]) -> GenreSection in
            let keyed: [(key: [String], song: Track)] = songs.map { (key: [act($0), fold($0.title)], song: $0) }
            let sorted: [Track] = keyed.sorted { (a: (key: [String], song: Track), b: (key: [String], song: Track)) -> Bool in
                if a.key == b.key { return a.song.id < b.song.id }
                return a.key.lexicographicallyPrecedes(b.key)
            }.map(\.song)
            var section = GenreSection(id: id, tracks: sorted)
            if id.isEmpty {
                let theirs = Set(sorted.map(act)).subtracting([""])
                section.lookingUp = theirs.subtracting(facts.asked).count
                section.hasNone = !theirs.isDisjoint(with: facts.asked)
            }
            return section
        }
        return sections.sorted { (a: GenreSection, b: GenreSection) -> Bool in
            if a.id.isEmpty != b.id.isEmpty { return b.id.isEmpty }
            return (fold(a.name), a.id) < (fold(b.name), b.id)
        }
    }
}
