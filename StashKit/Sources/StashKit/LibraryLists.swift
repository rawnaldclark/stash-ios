import Foundation

/// The orders Android's Sort sheet offers for songs.
public enum SongSort: String, CaseIterable, Sendable { case recentlyAdded, title, artist, album, mostPlayed, duration }

public struct SongGroup: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// An album's artist; nil for an artist.
    public let artist: String?
    public let tracks: [Track]
}

public extension Sequence where Element == Track {
    func matching(_ query: String) -> [Track] {
        let words = fold(query).split(separator: " ")
        guard !words.isEmpty else { return Array(self) }
        return filter { t in
            let text = fold("\(t.title) \(t.artist) \(t.album)")
            return words.allSatisfy { text.contains($0) }
        }
    }

    func sorted(by sort: SongSort) -> [Track] {
        switch sort {
        case .recentlyAdded: sorted { ($0.addedAt, $0.id) > ($1.addedAt, $1.id) }
        case .title: byKey { [fold($0.title), fold($0.artist)] }
        case .artist: byKey { [fold($0.artist), fold($0.album), fold($0.title)] }
        case .album: byKey { [fold($0.album), fold($0.title)] }
        case .mostPlayed: sorted { ($0.playCount, $0.addedAt, $0.id) > ($1.playCount, $1.addedAt, $1.id) }
        case .duration: sorted { ($0.durationMs, $0.id) > ($1.durationMs, $1.id) }
        }
    }

    /// The songs liked in Stash, the latest first, then those liked on a service (`serviceLikes`): each once, as on Android's Liked tab.
    func liked(and serviceLikes: [Int64]) -> [Track] {
        let own = filter(\.isLiked).sorted { ($0.likedAt ?? .distantPast) > ($1.likedAt ?? .distantPast) }
        let all = Dictionary(map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var listed = Set(own.map(\.id))
        return own + serviceLikes.filter { listed.insert($0).inserted }.compactMap { all[$0] }
    }

    /// By main act, as Android's Library (buildArtistCards): "Drake, Future" is under Drake, and on Future's page too where Future has one. Who is only
    /// ever a guest has none.
    func byArtist() -> [SongGroup] {
        var pages: [String: [Track]] = [:], names: [String: String] = [:], known: [String: [String]] = [:]
        for track in self {
            let acts = known[track.artist] ?? track.artist.artistCredits
            known[track.artist] = acts
            guard let main = acts.first else { continue }
            names[fold(main)] = names[fold(main)] ?? main
            for act in Set(acts.map(fold)) { pages[act, default: []].append(track) }
        }
        return names.sorted { $0.key < $1.key }.map { SongGroup(id: $0.key, name: $0.value, artist: nil, tracks: pages[$0.key] ?? []) }
    }

    /// One artist's page, by whatever a song credits: every song that names their main act. Nil when there is none.
    func songs(of credit: String) -> SongGroup? {
        let act = fold(credit.firstArtist), theirs = filter { $0.artist.artistCredits.contains { fold($0) == act } }
        guard !act.isEmpty, let first = theirs.first(where: { fold($0.artist.firstArtist) == act }) ?? theirs.first else { return nil }
        return SongGroup(id: act, name: first.artist.artistCredits.first { fold($0) == act } ?? credit.firstArtist, artist: nil, tracks: theirs)
    }

    /// Two artists' albums of one name are two albums.
    func byAlbum() -> [SongGroup] {
        filter { !$0.album.isEmpty }.groups(key: { fold($0.album) + "\u{1}" + fold($0.artist.firstArtist) })
            .map { SongGroup(id: $0.0, name: $0.1[0].album, artist: $0.1[0].artist.firstArtist, tracks: $0.1) }
    }

    private func groups(key: (Track) -> String) -> [(String, [Track])] {
        Dictionary(grouping: self, by: key).sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
    }

    /// Sorted by keys worked out once per song: folding inside the comparison is slow on a big library.
    private func byKey(_ key: (Track) -> [String]) -> [Track] {
        map { (key($0), $0) }.sorted { a, b in
            a.0 == b.0 ? a.1.id < b.1.id : a.0.lexicographicallyPrecedes(b.0)
        }.map(\.1)
    }
}

/// Case and accents don't count: "Beyoncé" is "beyonce".
func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
