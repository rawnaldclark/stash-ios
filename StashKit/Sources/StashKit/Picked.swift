import Foundation

/// Where a song the listener picked stands.
public enum Standing: Equatable, Sendable {
    /// Its file is here: a `Track`'s id.
    case here(Int64)
    case waiting
    case failed(String)
}

/// Songs picked one by one (from Search), outside any service's playlist. They are kept in a list of their own that no page shows:
/// to the downloads it is one more playlist that is switched on, so a picked song waits, fails and is retried like any other.
extension LibraryStore {
    static let pickedService = "stash"
    /// The service a picked song is from: YouTube Music, whose id for it is its video.
    static let pickedFrom = "youtubeMusic"

    /// Wants [songs] on this phone, after those picked before. One that failed or was taken off is wanted again.
    /// A blocked one isn't: returns how many of those there were.
    @discardableResult
    func pick(_ songs: [RemoteTrack], at date: Date) throws -> Int {
        let blocks = try blocks(), wanted = songs.filter { !blocks.has($0) }
        try db.transaction { try want(try wanted.map { try file($0, of: Self.pickedFrom) }, at: date) }
        return songs.count - wanted.count
    }

    /// Puts songs of any service in the list, inside the caller's transaction.
    func want(_ songs: [Int64], at date: Date) throws {
        try db.run("""
            INSERT INTO playlists (service, ref, name, kind, is_on, added_at, synced_at) VALUES (?, 'picked', 'Search', 'playlist', 1, ?, ?)
            ON CONFLICT (service, ref) DO UPDATE SET is_on = 1, is_gone = 0
            """, [.text(Self.pickedService), .real(date.timeIntervalSince1970), .real(date.timeIntervalSince1970)])
        guard let list = try db.query("SELECT id FROM playlists WHERE service = ? AND ref = 'picked'", [.text(Self.pickedService)], { $0.int(0) }).first else { return }
        var place = try db.query("SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_songs WHERE playlist_id = ?", [.int(list)]) { $0.int(0) }.first ?? 0
        for id in songs {
            try db.run("DELETE FROM left_out WHERE song_id = ?", [.int(id)])
            guard try db.query("SELECT 1 FROM playlist_songs WHERE playlist_id = ? AND song_id = ?", [.int(list), .int(id)], { $0.int(0) }).isEmpty else { continue }
            try db.run("INSERT INTO playlist_songs (playlist_id, position, song_id) VALUES (?, ?, ?)", [.int(list), .int(place), .int(id)])
            place += 1
        }
    }

    /// Where each of these YouTube Music songs stands, by its video. One that isn't wanted (never picked, or taken off) is left out.
    func standing(of videos: [String]) throws -> [String: Standing] {
        var all: [String: Standing] = [:]
        // SQLite takes a limited number of values in one statement.
        for start in stride(from: 0, to: videos.count, by: 400) {
            let part = Array(videos[start..<min(start + 400, videos.count)])
            let rows = try db.query("""
                SELECT s.ref, s.track_id, o.song_id, o.detail,
                    EXISTS (SELECT 1 FROM playlist_songs l JOIN playlists p ON p.id = l.playlist_id WHERE l.song_id = s.id AND p.is_on = 1 AND p.is_gone = 0)
                FROM songs s LEFT JOIN left_out o ON o.song_id = s.id
                WHERE s.service = ? AND s.ref IN (\(part.map { _ in "?" }.joined(separator: ",")))
                """, [.text(Self.pickedFrom)] + part.map { .text($0) }) { r -> (String, Standing?) in
                let standing: Standing? = if let track = r.real(1) { .here(Int64(track)) } else if let why = r.text(3) { .failed(why) }
                    else if r.real(2) == nil, r.int(4) == 1 { .waiting } else { nil }
                return (r.text(0) ?? "", standing)
            }
            for (video, standing) in rows { all[video] = standing }
        }
        return all
    }
}

extension DownloadQueue {
    /// Wants these YouTube Music songs on this phone (see `LibraryStore.pick`).
    @discardableResult
    public func pick(_ songs: [RemoteTrack]) throws -> Int { try store.pick(songs, at: now()) }
    public func standing(of videos: [String]) throws -> [String: Standing] { try store.standing(of: videos) }
}
