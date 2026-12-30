import Foundation

/// What a song was played from, kept with its play (Android's PlayedFrom). Home shows an album, a playlist, a mix or Liked Songs once for every song heard from it, and
/// all other songs one by one.
public struct PlayedFrom: Codable, Hashable, Sendable {
    /// [alone]: a song by itself, or a list that is none of the others. [post]: one of Community's, which isn't kept with a play.
    public enum Kind: String, Codable, Sendable { case album, playlist, mix, liked, artist, radio, search, post, alone = "none" }
    public let kind: Kind
    /// Which one: a playlist's number here, "stash:" and the number of a mix that Stash made, or "youtube:" and the page of an album or a playlist that was looked up.
    public let id: String?
    public let name: String?
    /// An album's, or who made a playlist that was looked up.
    public let artist: String?

    init(_ kind: Kind, id: String? = nil, name: String? = nil, artist: String? = nil) { self.kind = kind; self.id = id; self.name = name; self.artist = artist }

    public static let alone = PlayedFrom(.alone), liked = PlayedFrom(.liked), search = PlayedFrom(.search)
    /// An album without a name can't be found again.
    public static func album(_ name: String, _ artist: String, page: String? = nil) -> PlayedFrom {
        name.isEmpty ? .alone : PlayedFrom(.album, id: page.map { "youtube:\($0)" }, name: name, artist: artist)
    }
    public static func playlist(_ playlist: Playlist) -> PlayedFrom { PlayedFrom(playlist.kind == .mix ? .mix : .playlist, id: String(playlist.id), name: playlist.name) }
    /// One of YouTube Music's own playlists, by its page.
    public static func playlist(_ name: String, by maker: String, page: String) -> PlayedFrom { PlayedFrom(.playlist, id: "youtube:\(page)", name: name, artist: maker) }
    public static func mix(_ mix: Mix) -> PlayedFrom { PlayedFrom(.mix, id: "stash:\(mix.id)", name: mix.name) }
    public static func artist(_ name: String) -> PlayedFrom { PlayedFrom(.artist, name: name) }
    public static func radio(_ name: String) -> PlayedFrom { PlayedFrom(.radio, name: name) }
    public static func post(_ post: CommunityPost) -> PlayedFrom { PlayedFrom(.post, id: post.id, name: post.title) }

    /// The page of an album or a playlist that was looked up.
    public var page: String? { id.flatMap { $0.hasPrefix("youtube:") ? String($0.dropFirst(8)) : nil } }

    /// The same for all songs of one card; nil for songs that have a card each. The library's copy of an album and its page are one.
    public var key: String? {
        switch kind {
        case .album: "album\u{1}" + fold(name ?? "") + "\u{1}" + fold((artist ?? "").firstArtist)
        case .playlist, .mix: id.map { "list\u{1}" + $0 }
        case .liked: "liked"
        default: nil
        }
    }
}

/// One of the things heard last.
public struct Recent: Identifiable, Equatable, Sendable {
    public let id: String
    public let from: PlayedFrom
    /// The song of its latest play.
    public let track: Int64

    /// What [plays], the latest first, were played from, each once. A list that isn't there any more no longer holds its songs: they count one by one.
    public static func cards(_ plays: [Play], most: Int, isThere: (PlayedFrom) -> Bool = { _ in true }) -> [Recent] {
        var seen = Set<String>(), cards: [Recent] = []
        for play in plays where cards.count < most {
            guard let track = play.track else { continue }
            let key = isThere(play.from) ? play.from.key : nil, id = key ?? song(play.title, play.artist)
            if seen.insert(id).inserted { cards.append(Recent(id: id, from: key == nil ? .alone : play.from, track: track)) }
        }
        return cards
    }

    /// A song's card: one that is in the library twice, as two services have it, has one.
    public static func song(_ title: String, _ artist: String) -> String { "song\u{1}" + fold(title.trimmingCharacters(in: .whitespaces)) + "\u{1}" + fold(artist.trimmingCharacters(in: .whitespaces)) }

    /// Which of [cards] plays now: the list that the song came with, or else the song's own.
    public static func playing(_ cards: [Recent], _ now: PlayQueue.Entry?) -> String? {
        guard let now else { return nil }
        if let key = now.from.key, cards.contains(where: { $0.id == key }) { return key }
        let song = song(now.track.title, now.track.artist)
        return cards.first { $0.from.key == nil && ($0.id == song || $0.track == now.track.id) }?.id
    }
}

extension LibraryStore {
    static let playedFromSchema = ["from_kind", "from_id", "from_name", "from_artist"].map { "ALTER TABLE plays ADD COLUMN \($0) TEXT" }

    /// The songs whose covers a playlist wears: its first ones with a cover each of their own.
    func coverSongs(of playlist: Int64, most: Int = 4) throws -> [Int64] {
        try db.query("""
            SELECT COALESCE(s.track_id, -s.id), COALESCE(t.art_name, s.art_url) AS art, MIN(COALESCE(o.rank, 1000000000 + l.position)) AS place
            FROM playlist_songs l JOIN songs s ON s.id = l.song_id LEFT JOIN tracks t ON t.id = s.track_id \(Self.ranked)
            WHERE l.playlist_id = ? AND art IS NOT NULL AND art != '' GROUP BY art ORDER BY place LIMIT ?
            """, [.int(playlist), .int(Int64(most))]) { $0.int(0) }
    }
}
