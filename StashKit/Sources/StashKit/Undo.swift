import Foundation

/// What "Undo last sync" would put back.
public struct UndoPoint: Equatable, Sendable {
    /// When that sync began.
    public let at: Date
    /// How many playlists it changed.
    public let changed: Int
}

/// Putting the playlists back as they were before the last sync (Android's SyncUndoDao). A sync hides playlists the account no longer has,
/// adds new ones and replaces songs; only that is undone. Which playlists are kept on this phone, and files, are the listener's own doing.
extension LibraryStore {
    static let undoSchema = [
        "CREATE TABLE undo_point (at REAL NOT NULL)",
        // No references: a playlist or song that is gone since is passed over when it is undone.
        "CREATE TABLE undo_playlists (playlist_id INTEGER PRIMARY KEY, is_gone INTEGER NOT NULL)",
        // Those that had been read.
        "CREATE TABLE undo_songs (playlist_id INTEGER NOT NULL, position INTEGER NOT NULL, song_id INTEGER NOT NULL, PRIMARY KEY (playlist_id, position)) WITHOUT ROWID",
        "CREATE TABLE undo_read (playlist_id INTEGER PRIMARY KEY)",
    ]

    /// Keeps the playlists as they are now, in place of what was kept before. Once for each sync, which is known by when it began.
    func keepForUndo(at date: Date) throws {
        guard try undoneAt() != date.timeIntervalSince1970 else { return }
        try db.transaction {
            try forgetUndo()
            try db.run("INSERT INTO undo_point (at) VALUES (?)", [.real(date.timeIntervalSince1970)])
            try db.run("INSERT INTO undo_playlists (playlist_id, is_gone) SELECT id, is_gone FROM playlists WHERE service NOT IN \(Self.ours)")
            try db.run("INSERT INTO undo_read (playlist_id) SELECT id FROM playlists WHERE service NOT IN \(Self.ours) AND synced_at IS NOT NULL")
            try db.run("INSERT INTO undo_songs (playlist_id, position, song_id, added_at) SELECT playlist_id, position, song_id, added_at FROM playlist_songs WHERE playlist_id IN (SELECT playlist_id FROM undo_read)")
        }
    }

    func forgetUndo() throws { for table in ["undo_point", "undo_playlists", "undo_read", "undo_songs"] { try db.run("DELETE FROM \(table)") } }

    private func undoneAt() throws -> Double? { try db.query("SELECT at FROM undo_point") { $0.real(0) ?? 0 }.first }

    /// New to that sync, and not picked by the listener since.
    private static let added = "p.service NOT IN \(ours) AND p.is_gone = 0 AND p.is_on = 0 AND p.added_at >= ? AND p.id NOT IN (SELECT playlist_id FROM undo_playlists)"

    /// Nil when there is nothing to undo.
    public func undoPoint() throws -> UndoPoint? {
        guard let at = try undoneAt() else { return nil }
        let changed = try db.query("""
            SELECT COUNT(*) FROM playlists p WHERE (\(Self.added))
                OR EXISTS (SELECT 1 FROM undo_playlists u WHERE u.playlist_id = p.id AND u.is_gone <> p.is_gone)
                OR (p.id IN (SELECT playlist_id FROM undo_read) AND (
                    EXISTS (SELECT song_id FROM playlist_songs WHERE playlist_id = p.id EXCEPT SELECT song_id FROM undo_songs WHERE playlist_id = p.id)
                    OR EXISTS (SELECT song_id FROM undo_songs WHERE playlist_id = p.id EXCEPT SELECT song_id FROM playlist_songs WHERE playlist_id = p.id)))
            """, [.real(at)]) { Int($0.int(0)) }.first ?? 0
        return changed > 0 ? UndoPoint(at: Date(timeIntervalSince1970: at), changed: changed) : nil
    }

    /// Puts the last sync's changes back, and returns how many playlists that was.
    func undo() throws -> Int {
        guard let point = try undoPoint() else { return 0 }
        let at = Database.Value.real(point.at.timeIntervalSince1970)
        try db.transaction {
            try db.run("UPDATE playlists AS p SET is_gone = 1 WHERE \(Self.added)", [at])
            try db.run("UPDATE playlists SET is_gone = (SELECT is_gone FROM undo_playlists u WHERE u.playlist_id = playlists.id) WHERE id IN (SELECT playlist_id FROM undo_playlists)")
            // Read again by the next sync, unless this one left it alone.
            try db.run("UPDATE playlists SET revision = NULL WHERE synced_at >= ? AND id IN (SELECT playlist_id FROM undo_read)", [at])
            try db.run("DELETE FROM playlist_songs WHERE playlist_id IN (SELECT playlist_id FROM undo_read)")
            try db.run("""
                INSERT INTO playlist_songs (playlist_id, position, song_id, added_at) SELECT playlist_id, position, song_id, added_at FROM undo_songs
                WHERE playlist_id IN (SELECT id FROM playlists) AND song_id IN (SELECT id FROM songs)
                """)
            // Once only: undoing it again would undo what the listener does from here.
            try forgetUndo()
        }
        return point.changed
    }
}

extension Syncer {
    public func undoPoint() throws -> UndoPoint? { try store.undoPoint() }
    @discardableResult
    public func undo() throws -> Int { try store.undo() }
}
