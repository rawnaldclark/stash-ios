import Foundation

/// A service's song that has no file on this phone: what it takes to find its sound and its picture.
public struct StreamSong: Hashable, Sendable {
    /// Its row in the library's list of services' songs.
    public let id: Int64
    public let service: String
    /// The service's own id for it.
    public let ref: String
    public let artURL: String?
    public let explicit: Bool?

    public init(id: Int64, service: String, ref: String, artURL: String? = nil, explicit: Bool? = nil) {
        self.id = id; self.service = service; self.ref = ref; self.artURL = artURL; self.explicit = explicit
    }
}

extension Track {
    /// Whether its file is on this phone.
    public var isHere: Bool { stream == nil }

    /// A service's song as the lists and the player take it. Its id is below zero, so it is never taken for a file's.
    public init(streaming song: SyncedSong, likedAt: Date? = nil, playCount: Int = 0) {
        let s = song.song
        self.init(id: -song.id, title: s.title, artist: s.artists.joined(separator: ", "), album: s.album, durationMs: s.durationMs, fileName: "",
                  addedAt: s.addedAt ?? .distantPast, likedAt: likedAt, playCount: playCount)
        stream = StreamSong(id: song.id, service: song.service, ref: song.song.id, artURL: s.artURL, explicit: s.explicit)
    }

    /// The song as a service lists it, to look its sound up.
    public var asked: SyncedSong? {
        guard let stream else { return nil }
        let (title, artist, album) = (came.title, came.artist, came.album)
        // Several artists' names were put together with commas: apart again, as far as that can be told.
        let song = RemoteTrack(id: stream.ref, title: title, artists: artist.components(separatedBy: ", ").filter { !$0.isEmpty }, album: album, artURL: stream.artURL,
                               durationMs: durationMs, explicit: stream.explicit)
        return SyncedSong(id: stream.id, service: stream.service, song: song, trackID: nil)
    }
}

/// Songs that aren't on this phone, for the lists while they can stream.
extension LibraryStore {
    static let streamsSchema = [
        // What the listener makes of a song without a file. It goes over to the file when there is one, and comes back when that goes.
        "ALTER TABLE songs ADD COLUMN liked_at REAL",
        "ALTER TABLE songs ADD COLUMN play_count INTEGER NOT NULL DEFAULT 0",
    ]
    private static let columns = "s.id, s.service, s.ref, s.title, s.artists, s.album, s.art_url, s.duration_ms, s.explicit, s.added_at, s.track_id, s.liked_at, s.play_count"

    private static func track(_ r: Database.Row) -> Track {
        Track(streaming: syncedSong(r), likedAt: r.real(11).map(Date.init(timeIntervalSince1970:)), playCount: Int(r.int(12)))
    }

    /// Every song without a file: those of the services' playlists, and those the listener likes.
    func streams() throws -> [Track] {
        try worn(blocks().without(try db.query("""
            SELECT \(Self.columns), COALESCE(MAX(CASE WHEN p.service <> '\(Playlist.ownService)' THEN p.added_at END), MAX(p.added_at)) FROM songs s
            LEFT JOIN playlist_songs l ON l.song_id = s.id LEFT JOIN playlists p ON p.id = l.playlist_id AND p.is_gone = 0 AND p.service <> 'stash'
            WHERE s.track_id IS NULL AND (p.id IS NOT NULL OR s.liked_at IS NOT NULL) GROUP BY s.id
            """) { r in
            var track = Self.track(r)
            // A service that doesn't say when a song was added: when its playlist came in, not when the listener made one with it.
            if track.addedAt == .distantPast, let at = r.real(13) { track.addedAt = Date(timeIntervalSince1970: at) }
            return track
        }))
    }

    /// These songs, as far as they are in the library and have no file, in any order.
    public func streams(_ songs: [Int64]) throws -> [Track] {
        var found: [Track] = []
        for start in stride(from: 0, to: songs.count, by: 500) {
            let part = songs[start..<min(start + 500, songs.count)].map(String.init).joined(separator: ",")
            found += try db.query("SELECT \(Self.columns) FROM songs s WHERE s.track_id IS NULL AND s.id IN (\(part))") { Self.track($0) }
        }
        return try worn(found)
    }

    /// Files [songs] of a service, so they can be played, liked and downloaded, and returns each one's row and its file on this phone.
    public func file(_ songs: [RemoteTrack], from service: String) throws -> [SyncedSong] {
        try db.transaction {
            try songs.map { song in
                let id = try file(song, of: service)
                let track = try db.query("SELECT track_id FROM songs WHERE id = ?", [.int(id)]) { $0.real(0).map { Int64($0) } }.first ?? nil
                return SyncedSong(id: id, service: service, song: song, trackID: track)
            }
        }
    }

    /// Which of these services' songs have a file here: the song, and its file's `Track`.
    public func files(of songs: [Int64]) throws -> [Int64: Int64] {
        var found: [Int64: Int64] = [:]
        for start in stride(from: 0, to: songs.count, by: 500) {
            let part = songs[start..<min(start + 500, songs.count)].map(String.init).joined(separator: ",")
            for (song, track) in try db.query("SELECT id, track_id FROM songs WHERE track_id IS NOT NULL AND id IN (\(part))", [], { ($0.int(0), $0.int(1)) }) { found[song] = track }
        }
        return found
    }

    public func setLiked(song: Int64, at date: Date?) throws {
        try db.run("UPDATE songs SET liked_at = ? WHERE id = ?", [date.map { .real($0.timeIntervalSince1970) } ?? .null, .int(song)])
    }

    public func countPlay(song: Int64) throws { try db.run("UPDATE songs SET play_count = play_count + 1 WHERE id = ?", [.int(song)]) }

    /// The liked songs of the services, in their order, whether or not they are on this phone.
    func likedOnServices() throws -> [Int64] {
        try db.query("""
            SELECT COALESCE(s.track_id, -s.id) FROM playlists p JOIN playlist_songs l ON l.playlist_id = p.id JOIN songs s ON s.id = l.song_id
            WHERE p.kind = 'liked' AND p.is_gone = 0 ORDER BY p.service, l.position
            """) { $0.int(0) }
    }

    /// [song] has [track] for its file from here on: a like, and the plays, are the file's now.
    func handOver(_ song: Int64, to track: Int64) throws {
        try db.run("""
            UPDATE tracks SET liked_at = COALESCE(liked_at, (SELECT liked_at FROM songs WHERE id = ?1)), play_count = play_count + (SELECT play_count FROM songs WHERE id = ?1)
            WHERE id = ?2
            """, [.int(song), .int(track)])
        try db.run("UPDATE songs SET liked_at = NULL, play_count = 0 WHERE id = ?", [.int(song)])
        try moveEdit(ofSong: song, to: track)
    }

    /// The file goes: what the listener made of it stays with the song.
    func takeBack(from track: Int64) throws {
        try db.run("""
            UPDATE songs SET liked_at = (SELECT liked_at FROM tracks WHERE id = ?1), play_count = (SELECT play_count FROM tracks WHERE id = ?1) WHERE track_id = ?1
            """, [.int(track)])
        try copyEdit(ofFile: track)
    }
}

extension Syncer {
    public func streams() throws -> [Track] { try store.streams() }
    public func likedOnServices() throws -> [Int64] { try store.likedOnServices() }
}

extension DownloadQueue {
    /// Wants songs of the library on this phone, one by one.
    public func want(_ songs: [Int64]) throws { try store.db.transaction { try store.want(songs, at: now()) } }
}
