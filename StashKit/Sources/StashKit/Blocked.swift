import Foundation

/// A song the listener wants to see no more (Android's TrackBlocklistEntity).
public struct BlockedSong: Identifiable, Equatable, Sendable {
    /// Its words as `SongWords` has them, so it goes by the same name whichever service brings it. Loose on purpose: "Song (Live)" is blocked with "Song".
    public let id: String
    public let title, artist: String
    public let at: Date
}

/// Says of any song whether it is blocked.
struct Blocks {
    private let keys: Set<String>, titles: Set<String>
    init(_ songs: [BlockedSong]) { keys = Set(songs.map(\.id)); titles = Set(songs.map { SongWords.title($0.title) }) }

    var isEmpty: Bool { keys.isEmpty }
    /// The title first: most songs are through with that.
    func has(_ artist: String, _ title: String) -> Bool { !keys.isEmpty && titles.contains(SongWords.title(title)) && keys.contains(SongWords.key(artist, title)) }
    func has(_ song: RemoteTrack) -> Bool { has(song.artists.joined(separator: ", "), song.title) }
    func without(_ songs: [Track]) -> [Track] { isEmpty ? songs : songs.filter { !has($0.artist, $0.title) } }
}

/// Blocked songs (Android's BlocklistGuard). A sync leaves them out, mixes and Home's rows don't bring them, and the lists hide another version that the listener holds on to, with its
/// file, until the block goes. Playing one from Search still works.
extension LibraryStore {
    static let blockedSchema = ["CREATE TABLE blocked (key TEXT PRIMARY KEY, title TEXT NOT NULL, artist TEXT NOT NULL, at REAL NOT NULL) WITHOUT ROWID"]

    /// The latest first.
    public func blocked() throws -> [BlockedSong] {
        try db.query("SELECT key, title, artist, at FROM blocked ORDER BY at DESC, key") { BlockedSong(id: $0.text(0) ?? "", title: $0.text(1) ?? "", artist: $0.text(2) ?? "", at: Date(timeIntervalSince1970: $0.real(3) ?? 0)) }
    }
    func blocks() throws -> Blocks { Blocks(try blocked()) }

    /// Takes these songs out of the library, off this phone and out of every list, and keeps them out. The file itself is the caller's to delete.
    public func block(_ songs: [Track], at date: Date) throws {
        try db.transaction {
            for song in songs {
                let key = SongWords.key(song.artist, song.title)
                // A name that is only brackets says nothing: it would block every such song.
                if !SongWords.isBlank(key) {
                    try db.run("INSERT OR REPLACE INTO blocked (key, title, artist, at) VALUES (?, ?, ?, ?)", [.text(key), .text(song.title), .text(song.artist), .real(date.timeIntervalSince1970)])
                    try db.run("DELETE FROM finds WHERE words = ?", [.text(key)])
                }
                let rows = song.id > 0 ? try db.query("SELECT id FROM songs WHERE track_id = ?", [.int(song.id)]) { $0.int(0) } : [-song.id]
                if song.id > 0 { try drop(song.id) }
                for row in rows {
                    for table in ["playlist_songs", "playlist_order", "undo_songs", "mix_songs", "finds"] { try db.run("DELETE FROM \(table) WHERE song_id = ?", [.int(row)]) }
                    try db.run("UPDATE songs SET liked_at = NULL WHERE id = ?", [.int(row)])
                }
            }
            // The same songs from another service, and other versions of them: out of the services' lists, and not downloaded for one of the listener's own.
            let blocks = try blocks()
            for id in try rows(of: blocks, "s.track_id IS NULL") {
                try db.run("DELETE FROM playlist_songs WHERE song_id = ? AND playlist_id IN (SELECT id FROM playlists WHERE service <> ?)", [.int(id), .text(Playlist.ownService)])
                try leaveOut(id, because: nil, at: date)
            }
            try readAllAgain()
        }
    }

    /// A service's playlist that has it gets it back with the next sync.
    public func unblock(_ song: BlockedSong) throws {
        try db.transaction {
            try db.run("DELETE FROM blocked WHERE key = ?", [.text(song.id)])
            for id in try rows(of: Blocks([song]), "s.id IN (SELECT song_id FROM left_out WHERE detail IS NULL)") { try db.run("DELETE FROM left_out WHERE song_id = ?", [.int(id)]) }
            try readAllAgain()
        }
    }

    private func rows(of blocks: Blocks, _ which: String) throws -> [Int64] {
        guard !blocks.isEmpty else { return [] }
        return try db.query("SELECT s.id, s.artists, s.title FROM songs s WHERE \(which)") { r in
            blocks.has((r.text(1) ?? "").replacingOccurrences(of: Self.artistMark, with: ", "), r.text(2) ?? "") ? r.int(0) : nil
        }.compactMap { $0 }
    }
    func isBlocked(_ song: Int64, _ blocks: Blocks) throws -> Bool { try !rows(of: blocks, "s.id = \(song)").isEmpty }

    /// A playlist that hasn't changed at its service would otherwise be passed over.
    private func readAllAgain() throws {
        try db.run("UPDATE playlists SET revision = NULL WHERE service NOT IN \(Self.ours)")
        try db.run("UPDATE shared_mixes SET version = 0, checked_at = NULL WHERE is_mine = 0")
    }
}

extension Syncer {
    public func blocked() throws -> [BlockedSong] { try store.blocked() }
    public func block(_ songs: [Track]) throws { try store.block(songs, at: now()) }
    public func unblock(_ song: BlockedSong) throws { try store.unblock(song) }
}
