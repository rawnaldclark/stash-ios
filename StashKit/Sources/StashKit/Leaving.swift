import Foundation

/// What becomes of a song that one of the listener's own playlists, or Liked Songs, no longer has on its service (Android's SyncMode). Each service
/// has its own. A mix doesn't follow it: it has its Stack switch.
public enum SyncMode: String, CaseIterable, Sendable {
    /// It leaves here too.
    case refresh
    /// It stays.
    case accumulate
}

extension LibraryStore {
    /// What a service has, in its order, with the songs that stay although they left it. Each of those keeps its place behind the song it stood
    /// behind; those that stood in front of all the others stay right before the first that is still there, so new likes come above them.
    static func merged(_ read: [Int64], keeping before: [Int64]) -> [Int64] {
        let there = Set(read)
        guard before.contains(where: { !there.contains($0) }) else { return read }
        var front: [Int64] = [], behind: [Int64: [Int64]] = [:], last: Int64?, first: Int64?
        for song in before {
            if there.contains(song) {
                last = song
                if first == nil { first = song }
            } else if let last { behind[last, default: []].append(song) } else { front.append(song) }
        }
        guard let first else { return read + front }
        var all: [Int64] = []
        for song in read {
            if song == first {
                all += front
                front = []
            }
            all.append(song)
            all += behind.removeValue(forKey: song) ?? []
        }
        return all
    }

    /// The next sync reads [service]'s playlists again, also those that haven't changed: what was kept so far may leave with it.
    func readAgain(_ service: String) throws { try db.run("UPDATE playlists SET revision = NULL WHERE service = ? AND kind <> 'mix'", [.text(service)]) }

    /// Takes the downloads that nothing holds any more out of the library, and returns them for their files to be deleted (Android's orphan sweep).
    /// Held is what is in a playlist or a mix, also one that isn't kept on this phone, what was picked by hand, and what the listener likes. A file
    /// they added themselves is never taken: it may be nowhere else. Its song stays known, and is downloaded again if a playlist has it again.
    public func clearLeft(sparing: Set<Int64> = []) throws -> [Track] {
        try db.transaction {
            let ids = try db.query("""
                SELECT t.id FROM tracks t WHERE t.liked_at IS NULL AND EXISTS (SELECT 1 FROM songs s WHERE s.track_id = t.id AND s.downloaded_at IS NOT NULL)
                    AND NOT EXISTS (SELECT 1 FROM songs s JOIN playlist_songs l ON l.song_id = s.id WHERE s.track_id = t.id)
                    AND NOT EXISTS (SELECT 1 FROM mix_songs m WHERE m.track_id = t.id OR m.song_id IN (SELECT id FROM songs WHERE track_id = t.id))
                """) { $0.int(0) }.filter { !sparing.contains($0) }
            guard !ids.isEmpty else { return [] }
            let wanted = Set(ids), gone = try everyTrack().filter { wanted.contains($0.id) }
            for track in gone {
                try dropFileSong(of: track.id)
                try takeBack(from: track.id)
                try db.run("UPDATE songs SET track_id = NULL, downloaded_at = NULL WHERE track_id = ?", [.int(track.id)])
                try db.run("DELETE FROM tracks WHERE id = ?", [.int(track.id)])
            }
            return gone
        }
    }
}

extension Syncer {
    /// Say so when a service's `SyncMode` changes.
    public func readAgain(_ service: String) throws { try store.readAgain(service) }
}
