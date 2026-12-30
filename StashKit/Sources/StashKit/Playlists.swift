import Foundation

/// A playlist synced from a service, or one the listener made (`OwnPlaylists.swift`).
public struct Playlist: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable { case playlist, mix, liked, album }
    public let id: Int64
    /// The service it is from, as the app names it, and the service's own id for it.
    public let service, ref: String
    public let name: String
    public let kind: Kind
    public let artURL: String?
    /// Its songs here once it has been read; before that, as many as the service says it has.
    public let count: Int
    /// How many of them have their file on this phone.
    public let onPhone: Int
    /// Switched on: its songs are kept up to date, and downloaded.
    public let isOn: Bool
    public let syncedAt: Date?
    /// A mix that keeps every song it brings (`Stacking.swift`).
    public var stacks = false
    /// One the listener made, or follows, wears the cover of its first song that has one: this file, or `artURL`.
    public var artName: String?
    /// The listener put its songs into an order of their own (`PlaylistOrder.swift`).
    public var isReordered = false
    /// When it came into the library.
    public var addedAt: Date?
    /// The listener's choices (`Pins.swift`): at the top of the Library, first on Home since then, and taken off Home.
    public var isPinned = false
    public var firstSince: Date?
    public var isOffHome = false
    /// Its cover is a picture of the listener's own (`OwnPictures.swift`).
    public internal(set) var hasPicture = false
    /// An album that is saved whole, on its service or in Stash (`SavedAlbums.swift`): it keeps the album's order.
    public var isAlbum: Bool { kind == .album || isOwn && ref.hasPrefix("album:") }

    public init(id: Int64, service: String, ref: String, name: String, kind: Kind, artURL: String? = nil, count: Int = 0, onPhone: Int = 0, isOn: Bool = false, syncedAt: Date? = nil,
                stacks: Bool = false, artName: String? = nil, isReordered: Bool = false, addedAt: Date? = nil,
                isPinned: Bool = false, firstSince: Date? = nil, isOffHome: Bool = false) {
        self.id = id; self.service = service; self.ref = ref; self.name = name; self.kind = kind; self.artURL = artURL; self.count = count; self.onPhone = onPhone
        self.isOn = isOn; self.syncedAt = syncedAt; self.stacks = stacks; self.artName = artName; self.isReordered = isReordered; self.addedAt = addedAt
        self.isPinned = isPinned; self.firstSince = firstSince; self.isOffHome = isOffHome
    }
}

/// A song in a synced playlist, whether or not it is on the phone yet.
public struct SyncedSong: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let service: String
    public let song: RemoteTrack
    /// Its file here: a `Track`'s id, nil until it is downloaded.
    public let trackID: Int64?
    /// When it came into the playlist it was read from; nil when that isn't known.
    public var joinedAt: Date?

    public init(id: Int64, service: String, song: RemoteTrack, trackID: Int64?, joinedAt: Date? = nil) {
        self.id = id; self.service = service; self.song = song; self.trackID = trackID; self.joinedAt = joinedAt
    }
}

extension LibraryStore {
    static let artistMark = "\u{1F}"

    /// The playlists to show. One the service no longer lists is left out, but keeps its switch and songs in case it comes back.
    /// The list of songs picked one by one isn't a playlist to show (`Picked.swift`).
    public func playlists() throws -> [Playlist] {
        try db.query("""
            SELECT id, service, ref, name, kind, CASE WHEN picture IS NULL THEN COALESCE(art_url, (SELECT s.art_url \(Self.cover))) END, is_on, synced_at,
                CASE WHEN synced_at IS NULL THEN listed_count ELSE (SELECT COUNT(*) FROM playlist_songs WHERE playlist_id = playlists.id) END,
                (SELECT COUNT(*) FROM playlist_songs p JOIN songs s ON s.id = p.song_id WHERE p.playlist_id = playlists.id AND s.track_id IS NOT NULL), stacks,
                COALESCE(picture, (SELECT t.art_name \(Self.cover))), EXISTS (SELECT 1 FROM playlist_order WHERE playlist_id = playlists.id), added_at,
                is_pinned, home_at, is_off_home, picture IS NOT NULL
            FROM playlists WHERE is_gone = 0 AND service <> 'stash'
            ORDER BY service, CASE kind WHEN 'liked' THEN 0 WHEN 'playlist' THEN 1 WHEN 'mix' THEN 2 ELSE 3 END, id
            """) { r in
            var playlist = Playlist(id: r.int(0), service: r.text(1) ?? "", ref: r.text(2) ?? "", name: r.text(3) ?? "", kind: r.text(4).flatMap(Playlist.Kind.init) ?? .playlist,
                     artURL: r.text(5), count: Int(r.int(8)), onPhone: Int(r.int(9)), isOn: r.int(6) == 1, syncedAt: r.real(7).map(Date.init(timeIntervalSince1970:)),
                     stacks: r.int(10) == 1, artName: r.text(11), isReordered: r.int(12) == 1, addedAt: r.real(13).map(Date.init(timeIntervalSince1970:)),
                     isPinned: r.int(14) == 1, firstSince: r.real(15).map(Date.init(timeIntervalSince1970:)), isOffHome: r.int(16) == 1)
            playlist.hasPicture = r.int(17) == 1
            return playlist
        }
    }

    /// The first song with a picture in a playlist the listener made.
    private static let cover = """
        FROM playlist_songs l JOIN songs s ON s.id = l.song_id LEFT JOIN tracks t ON t.id = s.track_id AND t.art_name IS NOT NULL \(ranked)
        WHERE l.playlist_id = playlists.id AND playlists.service IN ('\(Playlist.ownService)', '\(Playlist.sharedService)') AND (s.art_url IS NOT NULL OR t.id IS NOT NULL) ORDER BY \(inOrder) LIMIT 1
        """

    /// In the listener's own order where there is one. [asListed]: in the service's all the same.
    public func songs(in playlist: Int64, asListed: Bool = false) throws -> [SyncedSong] {
        let blocks = try blocks()
        let songs = try db.query("""
            SELECT s.id, s.service, s.ref, s.title, s.artists, s.album, s.art_url, s.duration_ms, s.explicit, s.added_at, s.track_id, l.added_at
            FROM playlist_songs l JOIN songs s ON s.id = l.song_id \(Self.ranked) WHERE l.playlist_id = ? ORDER BY \(asListed ? "l.position" : Self.inOrder)
            """, [.int(playlist)]) { r in
            var song = Self.syncedSong(r)
            song.joinedAt = r.real(11).map(Date.init(timeIntervalSince1970:))
            return song
        }
        return blocks.isEmpty ? songs : songs.filter { !blocks.has($0.song) }
    }

    /// The songs here from the liked songs kept of a service, in the service's order: `Track` ids.
    public func serviceLikes() throws -> [Int64] {
        try db.query("""
            SELECT s.track_id FROM playlists p JOIN playlist_songs l ON l.playlist_id = p.id JOIN songs s ON s.id = l.song_id
            WHERE p.kind = 'liked' AND p.is_on = 1 AND p.is_gone = 0 AND s.track_id IS NOT NULL ORDER BY p.service, l.position
            """) { $0.int(0) }
    }

    /// Switched on again, its songs that failed or were taken off the phone are wanted again.
    public func setOn(_ playlist: Int64, _ on: Bool) throws {
        try db.run("UPDATE playlists SET is_on = ? WHERE id = ?", [.int(on ? 1 : 0), .int(playlist)])
        if on { try db.run("DELETE FROM left_out WHERE song_id IN (SELECT song_id FROM playlist_songs WHERE playlist_id = ?)", [.int(playlist)]) }
    }

    // MARK: What a sync brings

    /// Files the playlists of [kind] a service listed, and returns how many are new. Those it didn't list are gone only when the
    /// list is whole. A mix that is switched on never is: a service shows some mixes one day and others the next. A mix stays one when it is
    /// listed among the playlists too, as one the listener has saved is. Another account's (2) stay aside until they are listed.
    @discardableResult
    func list(_ listed: Remote<RemotePlaylist>, kind: Playlist.Kind, of service: String, at date: Date) throws -> Int {
        try db.transaction {
            let known = Set(try db.query("SELECT ref FROM playlists WHERE service = ?", [.text(service)]) { $0.text(0) ?? "" })
            let doubles = service == "youtubeMusic" ? try copies() : [], listed = Remote(listed.items.filter { !doubles.contains(YouTubeMusicClient.plain($0.id)) }, isComplete: listed.isComplete)
            if listed.isComplete {
                try db.run("UPDATE playlists SET is_gone = NOT (kind = 'mix' AND is_on) WHERE service = ? AND kind = ? AND is_gone < 2", [.text(service), .text(kind.rawValue)])
            }
            for p in listed.items {
                // The picture stays when the service leaves it out this time.
                try db.run("""
                    INSERT INTO playlists (service, ref, name, kind, art_url, listed_count, added_at) VALUES (?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT (service, ref) DO UPDATE SET name = excluded.name, kind = CASE kind WHEN 'mix' THEN kind ELSE excluded.kind END, listed_count = excluded.listed_count,
                        art_url = COALESCE(excluded.art_url, art_url), is_gone = CASE is_gone WHEN \(Self.putAside) THEN is_gone ELSE 0 END
                    """, [.text(service), .text(p.id), .text(p.name), .text(kind.rawValue), p.artURL.map { .text($0) } ?? .null, .int(Int64(p.count)),
                          .real(date.timeIntervalSince1970)])
            }
            return Set(listed.items.map(\.id)).subtracting(known).count
        }
    }

    /// The revision a playlist had when it was last read whole.
    func revision(of playlist: Int64) throws -> String? {
        try db.query("SELECT revision FROM playlists WHERE id = ?", [.int(playlist)]) { $0.text(0) }.first ?? nil
    }

    /// Makes [playlist] what was read, and returns how many of its songs are new to it. A read that isn't whole only adds: what it
    /// doesn't have may still be there. [keeping]: what left it on its service stays, see `SyncMode`.
    @discardableResult
    func fill(_ playlist: Playlist, with read: Remote<RemoteTrack>, keeping: Bool = false, at date: Date) throws -> Int {
        try db.transaction {
            let before = try db.query("SELECT song_id FROM playlist_songs WHERE playlist_id = ? ORDER BY position", [.int(playlist.id)]) { $0.int(0) }
            let had = Set(before), at = date.timeIntervalSince1970
            var since: [Int64: Double?] = [:]
            for (song, at) in try db.query("SELECT song_id, added_at FROM playlist_songs WHERE playlist_id = ?", [.int(playlist.id)], { ($0.int(0), $0.real(1)) }) { since[song] = .some(at) }
            var ids: [Int64] = []
            let blocks = try blocks()
            for s in read.items where !blocks.has(s) { ids.append(try file(s, of: playlist.service)) }
            let new = Set(ids).subtracting(had).count
            if !read.isComplete || playlist.stacks {
                var listed = had
                ids = before + ids.filter { listed.insert($0).inserted }
            } else if keeping, playlist.kind != .mix { ids = Self.merged(ids, keeping: before) }
            if ids != before {
                try db.run("DELETE FROM playlist_songs WHERE playlist_id = ?", [.int(playlist.id)])
                for (n, id) in ids.enumerated() {
                    try db.run("INSERT INTO playlist_songs (playlist_id, position, song_id, added_at) VALUES (?, ?, ?, ?)",
                               [.int(playlist.id), .int(Int64(n)), .int(id), (since[id] ?? .some(at)).map { .real($0) } ?? .null])
                }
            }
            let revision = read.isComplete ? read.revision : nil
            try forgetPlace(in: playlist.id)
            try db.run("UPDATE playlists SET synced_at = ?1, revision = ?2, whole_at = CASE WHEN ?4 THEN ?1 ELSE whole_at END WHERE id = ?3",
                       [.real(date.timeIntervalSince1970), revision.map { .text($0) } ?? .null, .int(playlist.id), .int(read.isComplete ? 1 : 0)])
            return new
        }
    }

    /// Adds or updates a service's song, and returns its id.
    func file(_ s: RemoteTrack, of service: String) throws -> Int64 {
        try db.query("""
            INSERT INTO songs (service, ref, title, artists, album, art_url, duration_ms, explicit, added_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT (service, ref) DO UPDATE SET title = excluded.title, artists = excluded.artists, album = excluded.album,
                art_url = COALESCE(excluded.art_url, art_url), duration_ms = CASE WHEN excluded.duration_ms > 0 THEN excluded.duration_ms ELSE duration_ms END,
                explicit = COALESCE(excluded.explicit, explicit), added_at = COALESCE(excluded.added_at, added_at)
            RETURNING id
            """, [.text(service), .text(s.id), .text(s.title), .text(s.artists.joined(separator: Self.artistMark)), .text(s.album),
                  s.artURL.map { .text($0) } ?? .null, .int(Int64(s.durationMs)), s.explicit.map { .int($0 ? 1 : 0) } ?? .null,
                  s.addedAt.map { .real($0.timeIntervalSince1970) } ?? .null]) { $0.int(0) }.first ?? 0
    }
}
