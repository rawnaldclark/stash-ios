import Foundation

/// The library's database. Opening it brings an older one up to date; one from a newer app is refused, never changed.
public final class LibraryStore {
    static let schema: [[String]] = [
        [
            """
            CREATE TABLE tracks (
                id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, artist TEXT NOT NULL, album TEXT NOT NULL,
                duration_ms INTEGER NOT NULL, file_name TEXT NOT NULL UNIQUE, art_name TEXT, format TEXT NOT NULL,
                added_at REAL NOT NULL, liked_at REAL, play_count INTEGER NOT NULL DEFAULT 0)
            """,
        ],
        [
            """
            CREATE TABLE playlists (
                id INTEGER PRIMARY KEY AUTOINCREMENT, service TEXT NOT NULL, ref TEXT NOT NULL, name TEXT NOT NULL, kind TEXT NOT NULL,
                art_url TEXT, listed_count INTEGER NOT NULL DEFAULT 0, revision TEXT, is_on INTEGER NOT NULL DEFAULT 0,
                is_gone INTEGER NOT NULL DEFAULT 0, added_at REAL NOT NULL, synced_at REAL, UNIQUE (service, ref))
            """,
            // A service's song. track_id is its file on this phone, once there is one.
            """
            CREATE TABLE songs (
                id INTEGER PRIMARY KEY AUTOINCREMENT, service TEXT NOT NULL, ref TEXT NOT NULL, title TEXT NOT NULL, artists TEXT NOT NULL,
                album TEXT NOT NULL, art_url TEXT, duration_ms INTEGER NOT NULL, explicit INTEGER, added_at REAL,
                track_id INTEGER REFERENCES tracks(id) ON DELETE SET NULL, UNIQUE (service, ref))
            """,
            "CREATE INDEX songs_by_track ON songs (track_id)",
            """
            CREATE TABLE playlist_songs (
                playlist_id INTEGER NOT NULL REFERENCES playlists(id) ON DELETE CASCADE, position INTEGER NOT NULL,
                song_id INTEGER NOT NULL REFERENCES songs(id) ON DELETE CASCADE, PRIMARY KEY (playlist_id, position)) WITHOUT ROWID
            """,
            "CREATE INDEX playlist_songs_by_song ON playlist_songs (song_id)",
        ],
        [
            """
            CREATE TABLE sync_runs (
                id INTEGER PRIMARY KEY AUTOINCREMENT, started_at REAL NOT NULL, finished_at REAL NOT NULL, outcome TEXT NOT NULL,
                new_songs INTEGER NOT NULL, playlists INTEGER NOT NULL, detail TEXT)
            """,
        ],
        downloadsSchema,
        lostSchema,
        accountsSchema + stackingSchema + undoSchema + halfReadSchema,
        streamsSchema,
        playsSchema,
        mixesSchema,
        lyricsSchema,
        scrobblesSchema,
        playedFromSchema,
        genresSchema,
        loudnessSchema,
        orderSchema,
        blockedSchema,
        tuningSchema,
        reviewSchema,
        pinsSchema,
        sharesSchema,
        copiesSchema,
        communitySchema,
        stationsSchema,
        picturesSchema,
        likesElsewhereSchema,
        editsSchema,
    ]

    let db: Database

    public init(path: String) throws {
        db = try Database(path: path)
        let version = Int(try db.query("PRAGMA user_version") { $0.int(0) }.first ?? 0)
        guard version <= Self.schema.count else {
            throw DatabaseError(description: "This library is from a newer version of Stash.")
        }
        for step in version..<Self.schema.count {
            try db.transaction {
                for sql in Self.schema[step] { try db.run(sql) }
                try db.run("PRAGMA user_version = \(step + 1)")
            }
        }
    }

    /// The songs on this phone, the newest first. A version of a blocked song isn't among them, though its file stays.
    public func tracks() throws -> [Track] { try worn(blocks().without(try everyTrack())) }

    /// With the names they came with.
    func everyTrack() throws -> [Track] {
        try db.query("""
            SELECT id, title, artist, album, duration_ms, file_name, art_name, format, added_at, liked_at, play_count
            FROM tracks ORDER BY added_at DESC, id DESC
            """) { r in
            Track(id: r.int(0), title: r.text(1) ?? "", artist: r.text(2) ?? "", album: r.text(3) ?? "", durationMs: Int(r.int(4)),
                  fileName: r.text(5) ?? "", artName: r.text(6), format: r.text(7) ?? "",
                  addedAt: Date(timeIntervalSince1970: r.real(8) ?? 0),
                  likedAt: r.real(9).map(Date.init(timeIntervalSince1970:)), playCount: Int(r.int(10)))
        }
    }

    /// Whether a song on this phone has this cover.
    public func hasCover(_ name: String) throws -> Bool { try !db.query("SELECT 1 FROM tracks WHERE art_name = ?1 UNION ALL SELECT 1 FROM song_edits WHERE art_name = ?1 LIMIT 1", [.text(name)]) { $0.int(0) }.isEmpty }

    /// Adds [track] and returns it with its id.
    public func add(_ track: Track) throws -> Track {
        try db.run("""
            INSERT INTO tracks (title, artist, album, duration_ms, file_name, art_name, format, added_at, liked_at, play_count)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [.text(track.title), .text(track.artist), .text(track.album), .int(Int64(track.durationMs)), .text(track.fileName),
                  track.artName.map { .text($0) } ?? .null, .text(track.format), .real(track.addedAt.timeIntervalSince1970),
                  track.likedAt.map { .real($0.timeIntervalSince1970) } ?? .null, .int(Int64(track.playCount))])
        var added = track
        added.id = db.lastInsertedID
        // A file that the listener brings in themselves is wanted.
        if try blocks().has(track.artist, track.title) { try db.run("DELETE FROM blocked WHERE key = ?", [.text(SongWords.key(track.artist, track.title))]) }
        return added
    }

    /// Adds many at once, or none of them when one can't be added.
    @discardableResult
    public func addAll(_ tracks: [Track]) throws -> [Track] { try db.transaction { try tracks.map(add) } }

    public func setLiked(_ id: Int64, at date: Date?) throws {
        try db.run("UPDATE tracks SET liked_at = ? WHERE id = ?", [date.map { .real($0.timeIntervalSince1970) } ?? .null, .int(id)])
    }

    public func countPlay(_ id: Int64) throws { try db.run("UPDATE tracks SET play_count = play_count + 1 WHERE id = ?", [.int(id)]) }

    /// A synced song whose file this was stays off the phone until it is asked for again: its playlist doesn't download it back.
    public func remove(_ id: Int64) throws {
        try db.transaction { try drop(id) }
    }

    /// Inside the caller's transaction.
    func drop(_ id: Int64) throws {
        try dropFileSong(of: id)
        for song in try db.query("SELECT id FROM songs WHERE track_id = ?", [.int(id)], { $0.int(0) }) { try leaveOut(song, because: nil, at: Date()) }
        try takeBack(from: id)
        try db.run("DELETE FROM tracks WHERE id = ?", [.int(id)])
    }
}
