import Foundation

/// Where a playlist stands on Home.
public enum HomePlace: Sendable {
    /// Where it comes by itself.
    case itsOwn
    /// First in its row, by the listener's choice. Of a mix that is a favorite, which no turn takes away (Android's `pinned_to_home_at`).
    case first
    /// Taken off Home. The Library still lists it.
    case off
}

extension LibraryStore {
    static let pinsSchema = [
        "ALTER TABLE playlists ADD COLUMN is_pinned INTEGER NOT NULL DEFAULT 0", "ALTER TABLE playlists ADD COLUMN home_at REAL",
        "ALTER TABLE playlists ADD COLUMN is_off_home INTEGER NOT NULL DEFAULT 0",
    ]

    func setPinned(_ playlist: Int64, _ on: Bool) throws { try db.run("UPDATE playlists SET is_pinned = ? WHERE id = ?", [.int(on ? 1 : 0), .int(playlist)]) }

    func place(_ playlist: Int64, _ place: HomePlace, at now: Date) throws {
        try db.run("UPDATE playlists SET home_at = ?, is_off_home = ? WHERE id = ?",
                   [place == .first ? .real(now.timeIntervalSince1970) : .null, .int(place == .off ? 1 : 0), .int(playlist)])
    }
}

extension Syncer {
    /// At the top of the Library's playlists, or among the others again.
    public func setPinned(_ playlist: Int64, _ on: Bool) throws { try store.setPinned(playlist, on) }
    public func place(_ playlist: Int64, _ place: HomePlace, at now: Date = Date()) throws { try store.place(playlist, place, at: now) }
}

extension Sequence where Element == Playlist {
    /// As a row of Home has them: the listener's choice first, in the order that it was made, then what [order] says of the others.
    public func onHome(_ order: ([Playlist]) -> [Playlist] = { $0 }) -> [Playlist] {
        var first: [(at: Date, playlist: Playlist)] = [], rest: [Playlist] = []
        for playlist in self where !playlist.isOffHome {
            if let at = playlist.firstSince { first.append((at, playlist)) } else { rest.append(playlist) }
        }
        return first.sorted { ($0.at, $0.playlist.id) < ($1.at, $1.playlist.id) }.map(\.playlist) + order(rest)
    }
}

extension Array where Element == Playlist {
    /// What a row of Home shows before "See all": all of the listener's choice, and others up to [limit].
    public func cut(_ limit: Int) -> [Playlist] { Array(prefix(Swift.max(limit, filter { $0.firstSince != nil }.count))) }
}
