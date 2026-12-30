import Foundation

/// Playlists the listener makes in Stash. To the library they are playlists like a service's, of a service of their own, so they play, stream and
/// are kept on this phone in the same way. No sync and no undo touches them.
extension Playlist {
    static let ownService = "own"
    /// The longest name, as on Android.
    public static let longestName = 100
    public var isOwn: Bool { service == Self.ownService }
    /// Somebody else's mix that is followed (`SharedMixes.swift`): it is as they have it.
    static let sharedService = "shared"
    public var isFollowed: Bool { service == Self.sharedService }
}

extension LibraryStore {
    /// What isn't a service's doing, for SQL: the listener's own playlists, and the songs picked one by one.
    static let ours = "('\(pickedService)', '\(Playlist.ownService)', '\(Playlist.sharedService)')"
    /// Where a song is filed that is only an audio file on this phone.
    static let fileService = "file"

    /// Makes a playlist with [tracks] in it and returns its id; nil without a name.
    func makePlaylist(_ name: String, with tracks: [Int64], at date: Date) throws -> Int64? {
        guard let name = Self.playlistName(name) else { return nil }
        return try db.transaction {
            let at = Database.Value.real(date.timeIntervalSince1970)
            try db.run("INSERT INTO playlists (service, ref, name, kind, added_at, synced_at) VALUES (?, ?, ?, 'playlist', ?, ?)",
                       [.text(Playlist.ownService), .text(UUID().uuidString), .text(name), at, at])
            let id = db.lastInsertedID
            try add(tracks, to: id, at: at)
            return id
        }
    }

    func rename(_ playlist: Int64, to name: String) throws {
        guard let name = Self.playlistName(name) else { return }
        // Where it is shared under its own name, the link goes by the new one too.
        try db.run("UPDATE shared_mixes SET name = ?1 WHERE is_mine = 1 AND name = (SELECT name FROM playlists WHERE id = ?2) AND playlist_id = ?2", [.text(name), .int(playlist)])
        try db.run("UPDATE playlists SET name = ? WHERE id = ? AND service = ?", [.text(name), .int(playlist), .text(Playlist.ownService)])
    }

    private static func playlistName(_ name: String) -> String? {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Playlist.longestName))
        return name.isEmpty ? nil : name
    }

    /// Puts songs (`Track` ids) at the end of one of the listener's playlists. One that is in it already moves there, as on Android. In a playlist
    /// that is kept on this phone they are wanted here, also when they were taken off before.
    func save(_ tracks: [Int64], to playlist: Int64, at date: Date) throws { try db.transaction { try add(tracks, to: playlist, at: .real(date.timeIntervalSince1970)) } }

    /// Inside the caller's transaction.
    func add(_ tracks: [Int64], to playlist: Int64, at date: Database.Value) throws {
        guard let isOn = try db.query("SELECT is_on FROM playlists WHERE id = ? AND service = ?", [.int(playlist), .text(Playlist.ownService)], { $0.int(0) == 1 }).first else { return }
        let blocks = try blocks()
        for track in tracks {
            guard let song = try song(of: track) else { continue }
            if try isBlocked(song, blocks) { continue }
            // New to the library: this is when it was added.
            try db.run("UPDATE songs SET added_at = ?1 WHERE id = ?2 AND added_at IS NULL AND NOT EXISTS (SELECT 1 FROM playlist_songs WHERE song_id = ?2)", [date, .int(song)])
            // Two services' songs can have one file: that is one song to the listener.
            for table in ["playlist_songs", "playlist_order"] {
                try db.run("DELETE FROM \(table) WHERE playlist_id = ?1 AND (song_id = ?2 OR song_id IN (SELECT o.id FROM songs o JOIN songs s ON s.track_id = o.track_id WHERE s.id = ?2))", [.int(playlist), .int(song)])
            }
            try db.run("INSERT INTO playlist_songs (playlist_id, position, song_id, added_at) SELECT ?1, COALESCE(MAX(position), -1) + 1, ?2, ?3 FROM playlist_songs WHERE playlist_id = ?1",
                       [.int(playlist), .int(song), date])
            if isOn { try db.run("DELETE FROM left_out WHERE song_id = ?", [.int(song)]) }
        }
    }

    /// The song behind a `Track` id. A service's is still there to stream when its file goes, so it comes before the file's own.
    func song(of track: Int64) throws -> Int64? {
        if track < 0 { return try db.query("SELECT id FROM songs WHERE id = ?", [.int(-track)]) { $0.int(0) }.first }
        if let song = try db.query("SELECT id FROM songs WHERE track_id = ? ORDER BY service = ?, id LIMIT 1", [.int(track), .text(Self.fileService)], { $0.int(0) }).first { return song }
        return try db.query("""
            INSERT INTO songs (service, ref, title, artists, album, duration_ms, track_id) SELECT ?, id, title, artist, album, duration_ms, id FROM tracks WHERE id = ? RETURNING id
            """, [.text(Self.fileService), .int(track)]) { $0.int(0) }.first
    }

    /// Takes a song out of one of the listener's playlists. It stays in the library, and its file on this phone.
    func take(_ song: Int64, from playlist: Int64) throws {
        try db.run("DELETE FROM playlist_songs WHERE song_id = ? AND playlist_id = (SELECT id FROM playlists WHERE id = ? AND service = ?)",
                   [.int(song), .int(playlist), .text(Playlist.ownService)])
    }

    /// Removes one of the listener's playlists. The songs that are on this phone stay.
    func removePlaylist(_ playlist: Int64) throws {
        try db.transaction {
            try db.run("DELETE FROM playlists WHERE id = ? AND service = ?", [.int(playlist), .text(Playlist.ownService)])
            try dropLooseFinds()
        }
    }

    /// The file [track] goes, inside the caller's transaction: a song that was only that file goes with it. Where a service has the song too, the
    /// playlists keep that one.
    func dropFileSong(of track: Int64) throws {
        for song in try db.query("SELECT id FROM songs WHERE track_id = ? AND service = ?", [.int(track), .text(Self.fileService)], { $0.int(0) }) {
            for table in ["playlist_songs", "playlist_order"] {
                try db.run("""
                    UPDATE OR IGNORE \(table) SET song_id = (SELECT id FROM songs WHERE track_id = ?1 AND id <> ?2 ORDER BY id LIMIT 1)
                    WHERE song_id = ?2 AND EXISTS (SELECT 1 FROM songs WHERE track_id = ?1 AND id <> ?2)
                    """, [.int(track), .int(song)])
            }
            try db.run("DELETE FROM songs WHERE id = ?", [.int(song)])
        }
    }
}

extension Syncer {
    public func makePlaylist(_ name: String, with tracks: [Int64]) throws -> Int64? { try store.makePlaylist(name, with: tracks, at: now()) }
    public func rename(_ playlist: Int64, to name: String) throws { try store.rename(playlist, to: name) }
    public func save(_ tracks: [Int64], to playlist: Int64) throws { try store.save(tracks, to: playlist, at: now()) }
    public func take(_ song: Int64, from playlist: Int64) throws { try store.take(song, from: playlist) }
    public func removePlaylist(_ playlist: Int64) throws { try store.removePlaylist(playlist) }
}
