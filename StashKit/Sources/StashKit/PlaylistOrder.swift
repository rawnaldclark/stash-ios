import Foundation

/// The order a playlist's page shows, and plays (Android's PLAYLIST_PAGE sorts). Each playlist keeps one of its own.
public enum PlaylistSort: String, CaseIterable, Sendable {
    /// The playlist's: the listener's own, or else the service's.
    case listed, recentlyAdded, title, artist, album, mostPlayed, recentlyPlayed, duration, fileSize
}

/// The listener's own order for a playlist (Android's Edit order). Which songs are in it, and the service's order, stay in `playlist_songs`: a sync goes on as before, and this only says
/// where each song stands. Songs that came since stand last, in the service's order.
extension LibraryStore {
    static let orderSchema = [
        """
        CREATE TABLE playlist_order (
            playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE, song_id INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE,
            rank INTEGER NOT NULL, PRIMARY KEY (playlist_id, song_id)) WITHOUT ROWID
        """,
        "CREATE INDEX playlist_order_by_song ON playlist_order (song_id)",
        // When a song came into the playlist.
        "ALTER TABLE playlist_songs ADD COLUMN added_at REAL",
        "ALTER TABLE undo_songs ADD COLUMN added_at REAL",
    ]

    /// For SQL that reads a playlist's songs as `l`.
    static let ranked = "LEFT JOIN playlist_order o ON o.playlist_id = l.playlist_id AND o.song_id = l.song_id"
    static let inOrder = "o.rank IS NULL, o.rank, l.position"

    /// Puts [song] just before [next], the song that is below it now, or else just after [last], the one above it. Both are its neighbours on the screen: songs that aren't shown keep
    /// their places among the rest. False, and nothing changes, when one of them has left the playlist meanwhile.
    func move(_ song: Int64, in playlist: Int64, before next: Int64?, after last: Int64?) throws -> Bool {
        try db.transaction {
            var listed = Set<Int64>()
            var order = try songs(in: playlist).map(\.id).filter { listed.insert($0).inserted }
            guard let from = order.firstIndex(of: song) else { return false }
            order.remove(at: from)
            guard let to = next.flatMap({ order.firstIndex(of: $0) }) ?? last.flatMap({ order.firstIndex(of: $0) }).map({ $0 + 1 }) else { return false }
            order.insert(song, at: to)
            // Written anew: songs that left the playlist drop their places, so one that is added back stands last.
            try forgetOrder(of: playlist)
            for (n, id) in order.enumerated() { try db.run("INSERT INTO playlist_order (playlist_id, song_id, rank) VALUES (?, ?, ?)", [.int(playlist), .int(id), .int(Int64(n))]) }
            return true
        }
    }

    /// Back to the order the playlist came in.
    func forgetOrder(of playlist: Int64) throws { try db.run("DELETE FROM playlist_order WHERE playlist_id = ?", [.int(playlist)]) }
}

extension Syncer {
    public func move(_ song: Int64, in playlist: Int64, before next: Int64?, after last: Int64?) throws -> Bool { try store.move(song, in: playlist, before: next, after: last) }
    public func forgetOrder(of playlist: Int64) throws { try store.forgetOrder(of: playlist) }
}

/// A song on a playlist's page, and the track that plays for it. That is nil for one that isn't on this phone while Stash is Offline.
public struct ListedSong: Identifiable, Equatable, Sendable {
    /// Its place in the list. A service's playlist can have a song twice.
    public let id: Int
    public let song: SyncedSong
    public let track: Track?
    /// What it says of itself, whether it can play or not.
    public var shown: Track { track ?? Track(streaming: song) }

    public init(id: Int, song: SyncedSong, track: Track?) { self.id = id; self.song = song; self.track = track }

    /// The rows of [songs], as far as they match [query]. [library]: everything there is to play.
    public static func of(_ songs: [SyncedSong], in library: [Track], isOnline: Bool, by sort: PlaylistSort = .listed, isLiked: Bool = false, matching query: String = "",
                          _ facts: SongFacts = SongFacts()) -> [Self] {
        let tracks = Dictionary(library.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let rows = songs.enumerated().map { n, song in
            Self(id: n, song: song, track: song.trackID.flatMap { tracks[$0] } ?? (isOnline ? tracks[-song.id] ?? Track(streaming: song) : nil))
        }
        // As tracks they are sorted and searched the way the Library's lists are. Each stands for its row by the row's place.
        var stand = rows.map { row in
            var track = row.shown
            track.id = Int64(row.id)
            return track
        }
        if !query.isEmpty { stand = stand.matching(query) }
        switch sort {
        case .listed: break
        // A service's liked songs stand there the latest first.
        case .recentlyAdded: if !isLiked { stand.sort { (rows[Int($0.id)].song.joinedAt ?? .distantPast, $0.id) > (rows[Int($1.id)].song.joinedAt ?? .distantPast, $1.id) } }
        case .title: stand = stand.sorted(by: SongSort.title)
        case .artist: stand = stand.sorted(by: SongSort.artist)
        case .album: stand = stand.sorted(by: SongSort.album)
        case .mostPlayed: stand = stand.sorted(by: SongSort.mostPlayed)
        case .recentlyPlayed: stand.sort { (facts.lastPlayed[rows[Int($0.id)].shown.id] ?? .distantPast) > (facts.lastPlayed[rows[Int($1.id)].shown.id] ?? .distantPast) }
        case .duration: stand = stand.sorted(by: SongSort.duration)
        case .fileSize: stand = stand.sorted(by: SongSort.fileSize, facts)
        }
        return stand.map { rows[Int($0.id)] }
    }
}
