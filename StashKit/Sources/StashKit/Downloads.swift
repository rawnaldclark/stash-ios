import Foundation

/// A song the Downloads page shows.
public struct Download: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable { case waiting, done(Date), failed(String) }
    public let song: SyncedSong
    /// The first playlist it is kept for.
    public let playlist: String?
    public let state: State
    public var id: Int64 { song.id }
}

/// The queue isn't a list of its own: it is every song in a playlist that's kept on this phone and has no file here, except those that
/// failed or that the listener took off, and those of an account that isn't connected any more. So it can't fall out of step with the
/// library, whatever interrupts it.
extension LibraryStore {
    static let downloadsSchema = [
        // Why a song that should be here isn't: it failed, or the listener didn't want it. `detail` is in words, for the failed.
        "CREATE TABLE left_out (song_id INTEGER PRIMARY KEY REFERENCES songs(id) ON DELETE CASCADE, detail TEXT, at REAL NOT NULL)",
        "ALTER TABLE songs ADD COLUMN downloaded_at REAL",
    ]
    static let lostSchema = [
        // Downloaded songs whose file is gone (see `wantAgain`), with what goes back to them when it has come in again.
        "CREATE TABLE lost (song_id INTEGER PRIMARY KEY REFERENCES songs(id) ON DELETE CASCADE, added_at REAL NOT NULL, liked_at REAL, play_count INTEGER NOT NULL)",
    ]

    private static let wanted = """
        FROM songs s JOIN playlist_songs l ON l.song_id = s.id JOIN playlists p ON p.id = l.playlist_id
        WHERE p.is_on = 1 AND p.is_gone = 0 AND s.track_id IS NULL AND NOT EXISTS (SELECT 1 FROM left_out o WHERE o.song_id = s.id)
            AND NOT EXISTS (SELECT 1 FROM accounts a WHERE a.service = p.service AND a.is_in = 0)
        """
    static let songColumns = "s.id, s.service, s.ref, s.title, s.artists, s.album, s.art_url, s.duration_ms, s.explicit, s.added_at, s.track_id"

    /// The songs waiting, playlist by playlist in their own order. SQLite gives the columns beside MIN from its row: the first place.
    func waiting(limit: Int) throws -> [Download] {
        try db.query("SELECT \(Self.songColumns), p.name, MIN(p.id * 1000000 + l.position) AS place \(Self.wanted) GROUP BY s.id ORDER BY place LIMIT ?", [.int(Int64(limit))]) {
            Download(song: Self.syncedSong($0), playlist: $0.text(11), state: .waiting)
        }
    }

    func waitingCount() throws -> Int { Int(try db.query("SELECT COUNT(DISTINCT s.id) \(Self.wanted)") { $0.int(0) }.first ?? 0) }

    func failedCount() throws -> Int { Int(try db.query("SELECT COUNT(*) FROM left_out WHERE detail IS NOT NULL") { $0.int(0) }.first ?? 0) }

    /// Those of [songs] that aren't waited for any more.
    func unwanted(_ songs: [Int64]) throws -> [Int64] {
        guard !songs.isEmpty else { return [] }
        let wanted = Set(try db.query("SELECT DISTINCT s.id \(Self.wanted) AND s.id IN (\(songs.map(String.init).joined(separator: ",")))") { $0.int(0) })
        return songs.filter { !wanted.contains($0) }
    }

    /// What was downloaded and what failed, the newest first.
    func ended(limit: Int) throws -> [Download] {
        try db.query("""
            SELECT \(Self.songColumns), o.detail, COALESCE(o.at, s.downloaded_at) AS ended FROM songs s LEFT JOIN left_out o ON o.song_id = s.id
            WHERE o.detail IS NOT NULL OR (s.downloaded_at IS NOT NULL AND s.track_id IS NOT NULL) ORDER BY ended DESC, s.id DESC LIMIT ?
            """, [.int(Int64(limit))]) { r in
            Download(song: Self.syncedSong(r), playlist: nil, state: r.text(11).map { .failed($0) } ?? .done(Date(timeIntervalSince1970: r.real(12) ?? 0)))
        }
    }

    static func syncedSong(_ r: Database.Row) -> SyncedSong {
        let artists = (r.text(4) ?? "").components(separatedBy: artistMark).filter { !$0.isEmpty }
        let song = RemoteTrack(id: r.text(2) ?? "", title: r.text(3) ?? "", artists: artists, album: r.text(5) ?? "", artURL: r.text(6),
                               durationMs: Int(r.int(7)), explicit: r.real(8).map { $0 == 1 }, addedAt: r.real(9).map(Date.init(timeIntervalSince1970:)))
        return SyncedSong(id: r.int(0), service: r.text(1) ?? "", song: song, trackID: r.real(10).map { Int64($0) })
    }

    /// Says that [song] is the file [track], which was here already: that one wasn't downloaded for it.
    func link(_ song: Int64, to track: Int64) throws {
        try handOver(song, to: track)
        try db.run("UPDATE songs SET track_id = ?, downloaded_at = NULL WHERE id = ?", [.int(track), .int(song)])
    }

    /// The files that downloads brought in, not the listener's own: these can come in again, so the iPhone's backup leaves them out.
    public func downloadedFiles() throws -> Set<String> {
        Set(try db.query("SELECT t.file_name FROM tracks t JOIN songs s ON s.track_id = t.id WHERE s.downloaded_at IS NOT NULL") { $0.text(0) ?? "" })
    }

    /// Downloaded [files] that aren't here any more, as on a phone restored from its backup: their songs wait for their download again.
    /// What the listener made of them (liked, played) is kept for then.
    public func wantAgain(_ files: Set<String>) throws {
        guard !files.isEmpty else { return }
        try db.transaction {
            for file in files {
                let songs = try db.query("SELECT s.id FROM songs s JOIN tracks t ON t.id = s.track_id WHERE t.file_name = ?", [.text(file)]) { $0.int(0) }
                try db.run("""
                    INSERT OR REPLACE INTO lost (song_id, added_at, liked_at, play_count)
                    SELECT s.id, t.added_at, t.liked_at, t.play_count FROM songs s JOIN tracks t ON t.id = s.track_id WHERE t.file_name = ?
                    """, [.text(file)])
                try db.run("DELETE FROM tracks WHERE file_name = ?", [.text(file)])
                // Its playlist may have changed since, or isn't kept any more: the song is wanted by itself then.
                let isKept = try songs.contains { song in
                    try !db.query("SELECT 1 FROM playlist_songs l JOIN playlists p ON p.id = l.playlist_id WHERE l.song_id = ? AND p.is_on = 1 AND p.is_gone = 0", [.int(song)]) { $0.int(0) }.isEmpty
                }
                if !isKept, let song = songs.first { try want([song], at: Date()) }
            }
        }
    }

    /// Adds the file downloaded for [song]. Nil when the song has left the library meanwhile, or has its file already.
    func finish(_ song: Int64, with track: Track, from video: String? = nil, at date: Date) throws -> Track? {
        try db.transaction {
            // Nor when it was blocked while it came in.
            guard try db.query("SELECT 1 FROM songs WHERE id = ? AND track_id IS NULL", [.int(song)], { $0.int(0) }).first != nil, try !isBlocked(song, blocks()) else { return nil }
            var track = track
            _ = try db.query("SELECT added_at, liked_at, play_count FROM lost WHERE song_id = ?", [.int(song)]) { r in
                track.addedAt = Date(timeIntervalSince1970: r.real(0) ?? 0)
                track.likedAt = r.real(1).map(Date.init(timeIntervalSince1970:))
                track.playCount = Int(r.int(2))
            }
            try db.run("DELETE FROM lost WHERE song_id = ?", [.int(song)])
            var added = try add(track)
            if let (liked, plays) = try db.query("SELECT liked_at, play_count FROM songs WHERE id = ?", [.int(song)], { ($0.real(0), Int($0.int(1))) }).first {
                added.likedAt = added.likedAt ?? liked.map(Date.init(timeIntervalSince1970:))
                added.playCount += plays
            }
            try handOver(song, to: added.id)
            try db.run("UPDATE songs SET track_id = ?, downloaded_at = ?, video = ? WHERE id = ?", [.int(added.id), .real(date.timeIntervalSince1970), video.map { .text($0) } ?? .null, .int(song)])
            // By now the file wears what the listener had made of the song.
            return try worn([added]).first
        }
    }

    /// Keeps [song] out of the queue: it failed, for the reason given, or the listener took it off (no reason).
    func leaveOut(_ song: Int64, because detail: String?, at date: Date) throws {
        try db.run("INSERT OR REPLACE INTO left_out (song_id, detail, at) VALUES (?, ?, ?)",
                   [.int(song), detail.map { .text($0) } ?? .null, .real(date.timeIntervalSince1970)])
    }

    func leaveOutWaiting(at date: Date) throws {
        try db.run("INSERT OR REPLACE INTO left_out (song_id, detail, at) SELECT DISTINCT s.id, NULL, ? \(Self.wanted)", [.real(date.timeIntervalSince1970)])
    }

    /// Puts a failed song back in the queue, or all of them.
    func retry(_ song: Int64?) throws {
        if let song { try db.run("DELETE FROM left_out WHERE song_id = ?", [.int(song)]) } else { try db.run("DELETE FROM left_out WHERE detail IS NOT NULL") }
    }
}

/// The downloads' own connection to the library, off the main thread.
public actor DownloadQueue {
    let store: LibraryStore
    let now: @Sendable () -> Date
    private var here: SongsHere?
    /// Handed out by `next`, and neither finished nor given back.
    private var busy = Set<Int64>()
    /// Given back until the next `lookAgain`.
    private var aside = Set<Int64>()
    /// How often YouTube has refused a song. Such songs go behind the others, the least refused first.
    private var refused: [Int64: Int] = [:]

    public init(path: String, now: @escaping @Sendable () -> Date = { Date() }) throws {
        store = try LibraryStore(path: path)
        self.now = now
    }

    /// The songs waiting, without those being downloaded.
    public func waiting(limit: Int = 100) throws -> [Download] { Array(try line(limit).prefix(limit)) }

    /// The queue without the songs being downloaded: its first [count], or more.
    private func line(_ count: Int) throws -> [Download] {
        let found = try store.waiting(limit: count + busy.count + refused.count).filter { !busy.contains($0.id) }
        return found.filter { refused[$0.id] == nil } + found.filter { refused[$0.id] != nil }.sorted { refused[$0.id, default: 0] < refused[$1.id, default: 0] }
    }

    public func ended(limit: Int = 100) throws -> [Download] { try store.ended(limit: limit) }
    public func unwanted(_ songs: [Int64]) throws -> [Int64] { try store.unwanted(songs) }
    /// `waiting` counts those being downloaded too.
    public func counts() throws -> (waiting: Int, failed: Int) { (try store.waitingCount(), try store.failedCount()) }

    /// Forgets which songs are here: call it before a run, as songs come and go outside the downloads. [all]: the songs set aside are
    /// handed out again too.
    public func lookAgain(all: Bool = true) {
        here = nil
        if all { aside = [] }
    }

    /// The next song to download: each is handed out once, until it is finished or given back. Those found on this phone already are
    /// linked on the way, not downloaded.
    public func next() throws -> Download? {
        while let found = try line(aside.count + 1).first(where: { !aside.contains($0.id) }) {
            if here == nil { here = SongsHere(try store.tracks().map(\.came)) }
            guard let track = here?.find(found.song.song) else {
                busy.insert(found.id)
                return found
            }
            do { try store.link(found.id, to: track) } catch { here = nil; throw error }
        }
        return nil
    }

    /// Gives a song back unfinished: it waits again.
    public func release(_ song: Int64) { busy.remove(song) }

    /// Gives a song back that YouTube has no answer for now: it isn't handed out again before the next `lookAgain`. Returns how often
    /// YouTube has [refused] it.
    @discardableResult
    public func setAside(_ song: Int64, refused isRefused: Bool = false) -> Int {
        busy.remove(song)
        aside.insert(song)
        if isRefused { refused[song, default: 0] += 1 }
        return refused[song] ?? 0
    }

    /// Sets all of these aside: they would only hear the same.
    public func passOver(_ songs: some Collection<Int64> & Sendable) { aside.formUnion(songs) }

    public var hasAside: Bool { !aside.isEmpty }

    private func forget(_ song: Int64) {
        aside.remove(song)
        refused[song] = nil
    }

    public func finish(_ song: Int64, with track: Track, from video: String? = nil) throws -> Track? {
        defer { busy.remove(song); forget(song) }
        let added = try store.finish(song, with: track, from: video, at: now())
        if let added { here?.add(added.came) }
        return added
    }

    public func fail(_ song: Int64, because reason: String) throws {
        busy.remove(song)
        forget(song)
        try store.leaveOut(song, because: reason, at: now())
    }
    public func cancel(_ song: Int64) throws {
        forget(song)
        try store.leaveOut(song, because: nil, at: now())
    }
    public func cancelAll() throws {
        (aside, refused) = ([], [:])
        try store.leaveOutWaiting(at: now())
    }
    public func retry(_ song: Int64? = nil) throws { try store.retry(song) }
}
