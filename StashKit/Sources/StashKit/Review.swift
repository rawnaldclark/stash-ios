import Foundation

/// Songs that need the listener's eye (Android's Failed Matches): those that weren't found, and those that came in as another song.
extension LibraryStore {
    static let reviewSchema = [
        // The video that the listener chose for a song: it is taken, and nothing else is looked for.
        "ALTER TABLE songs ADD COLUMN picked TEXT",
        // The video that its file came from, so that a wrong one isn't offered again.
        "ALTER TABLE songs ADD COLUMN video TEXT",
        "ALTER TABLE tracks ADD COLUMN flagged_at REAL",
    ]

    /// How the reason of a download begins that found nothing.
    public static let notFound = "Not found on YouTube Music"

    /// The songs whose download found nothing, the newest first.
    public func unmatched() throws -> [SyncedSong] {
        try db.query("SELECT \(Self.songColumns) FROM songs s JOIN left_out o ON o.song_id = s.id WHERE s.track_id IS NULL AND o.detail LIKE ? || '%' ORDER BY o.at DESC, s.id DESC", [.text(Self.notFound)]) {
            Self.syncedSong($0)
        }
    }

    /// The downloads that the listener called wrong, the newest first.
    public func flagged() throws -> [Track] {
        let order = try db.query("SELECT id FROM tracks WHERE flagged_at IS NOT NULL ORDER BY flagged_at DESC, id DESC") { $0.int(0) }
        let all = Dictionary(try tracks().map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return order.compactMap { all[$0] }
    }

    /// nil: it is right after all.
    public func flag(_ track: Int64, at date: Date?) throws {
        try db.run("UPDATE tracks SET flagged_at = ? WHERE id = ?", [date.map { .real($0.timeIntervalSince1970) } ?? .null, .int(track)])
    }

    /// Whether a download brought this file in. The listener's own files are what they are.
    public func isDownload(_ track: Int64) throws -> Bool { try download(of: track) != nil }

    func download(of track: Int64) throws -> SyncedSong? {
        try db.query("SELECT \(Self.songColumns) FROM songs s WHERE s.track_id = ? AND s.downloaded_at IS NOT NULL ORDER BY s.downloaded_at DESC, s.id LIMIT 1", [.int(track)]) { Self.syncedSong($0) }.first
    }

    public func picked(for song: Int64) throws -> String? { try db.query("SELECT picked FROM songs WHERE id = ?", [.int(song)]) { $0.text(0) }.first ?? nil }

    /// The video that a download came from; nil when it isn't known, or was no video.
    public func video(of track: Int64) throws -> String? {
        try db.query("SELECT COALESCE(video, CASE WHEN service = 'youtubeMusic' THEN ref END) FROM songs WHERE track_id = ? AND downloaded_at IS NOT NULL ORDER BY downloaded_at DESC, id LIMIT 1", [.int(track)]) { $0.text(0) }.first ?? nil
    }

    /// The listener's own match for a song that wasn't found: it goes back in the queue with it.
    func pick(_ video: String, for song: Int64) throws {
        try db.transaction {
            try db.run("UPDATE songs SET picked = ? WHERE id = ?", [.text(video), .int(song)])
            try db.run("DELETE FROM left_out WHERE song_id = ?", [.int(song)])
        }
    }

    /// Puts another file in the place of [track]'s, where the song stands: its hearts, plays, date and playlists stay. What was measured in the old one goes.
    /// Returns the song as it is now and the old file's name; nil when the song has gone meanwhile.
    /// [video]: which one the new file is; nil when it is none of YouTube's.
    func swap(_ track: Int64, for new: Track, picked video: String?, at date: Date) throws -> (track: Track, old: String)? {
        try db.transaction {
            guard let before = try tracks().first(where: { $0.id == track }) else { return nil }
            try db.run("""
                UPDATE tracks SET file_name = ?, format = ?, duration_ms = ?, art_name = COALESCE(?, art_name), flagged_at = NULL,
                    lufs = NULL, peak = NULL, measured_at = NULL, tuning = NULL, tuning_sure = NULL, tuned_at = NULL WHERE id = ?
                """, [.text(new.fileName), .text(new.format), .int(Int64(new.durationMs)), new.artName.map { .text($0) } ?? .null, .int(track)])
            try db.run("UPDATE songs SET picked = ?1, video = ?1, downloaded_at = ?2 WHERE track_id = ?3 AND downloaded_at IS NOT NULL", [video.map { .text($0) } ?? .null, .real(date.timeIntervalSince1970), .int(track)])
            guard let now = try tracks().first(where: { $0.id == track }) else { return nil }
            return (now, before.fileName)
        }
    }
}

extension DownloadQueue {
    public func picked(for song: Int64) throws -> String? { try store.picked(for: song) }
    public func pick(_ video: String, for song: Int64) throws { try store.pick(video, for: song) }
    public func download(of track: Int64) throws -> SyncedSong? { try store.download(of: track) }
    public func swap(_ track: Int64, for new: Track, picked video: String?) throws -> (track: Track, old: String)? { try store.swap(track, for: new, picked: video, at: now()) }
}

extension SyncedSong {
    /// The song with the video that the listener chose for it: its sound is that one, and its names stay.
    public func played(as video: String) -> SyncedSong {
        var song = song
        song.id = video
        return SyncedSong(id: id, service: "youtubeMusic", song: song, trackID: trackID)
    }
}

extension SongVersion {
    /// What Resync offers for a song: of its versions the one that is nearest in length, songs before videos; never the one that is [wrong].
    public static func best(_ found: [SongVersion], of title: String, by artist: String, length: Int, but wrong: String?) -> SongVersion? {
        let rows = only(found, of: title, by: artist).filter { $0.id != wrong }
        guard length > 0 else { return rows.first }
        func off(_ v: SongVersion) -> Int { v.song.durationMs > 0 ? abs(v.song.durationMs - length) : .max }
        // Another song of the same name is seldom as long: beyond half a minute it is no replacement.
        let near = rows.filter { off($0) <= 30_000 }
        return near.enumerated().min { (off($0.element) / 3000, $0.element.isSong ? 0 : 1, $0.offset) < (off($1.element) / 3000, $1.element.isSong ? 0 : 1, $1.offset) }?.element
    }
}
