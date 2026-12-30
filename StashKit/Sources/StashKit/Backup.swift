import Foundation

/// A backup: the library and the settings in one file (Android's DatabaseBackupManager). It has the list of songs, the playlists, the likes, the history, the mixes and the settings.
/// It never has the audio files, a sign-in, or whose accounts were connected.
///
/// The file is a library like the one it is made from, so any later Stash can read it: opening it brings it up to date first.
public enum Backup {
    /// What goes into one.
    public enum Part: String, CaseIterable, Sendable {
        case everything, library, settings, likes
        public var hasLibrary: Bool { self != .settings }
        public var hasSettings: Bool { self == .everything || self == .settings }
    }
    /// What comes out of one.
    public enum Way: CaseIterable, Sendable {
        case merge, library, settings, everything
        public var needsLibrary: Bool { self != .settings }
        public var needsSettings: Bool { self == .settings || self == .everything }
        /// The library that is here goes.
        public var replaces: Bool { self == .library || self == .everything }
    }

    public struct About: Equatable, Sendable {
        public let part: Part
        public let madeAt: Date
        public let songs, playlists: Int
        /// The likes alone can only be added.
        public func allows(_ way: Way) -> Bool { (!way.needsLibrary || part.hasLibrary) && (!way.needsSettings || part.hasSettings) && !(way.replaces && part == .likes) }
    }

    /// What came in.
    public struct Brought: Equatable, Sendable {
        public var songs = 0, playlists = 0, likes = 0, plays = 0, mixes = 0
        /// Files of the listener's own that aren't on this phone: they have to be imported again.
        public var ownFiles = 0
        public init() {}
    }

    public enum Trouble: Error, Equatable, Sendable {
        case isNone, isBroken, isNewer
        public var text: String {
            switch self {
            case .isNone: "That file isn't a Stash backup from an iPhone."
            case .isBroken: "This backup is damaged, so nothing was changed."
            case .isNewer: "This backup is from a newer Stash. Update Stash, then try again."
            }
        }
    }

    // MARK: Making one

    /// Kept elsewhere, looked up again by itself, or nobody else's business.
    private static let leftOut = ["accounts", "half_read", "undo_point", "undo_playlists", "undo_songs", "undo_read", "sync_runs", "loves", "service_likes", "lyrics", "song_tags", "artist_genres", "skips", "finds", "mix_songs", "lost"]

    /// Writes one to [file]. [settings]: a property list. The library stays open for everything else meanwhile.
    public static func write(_ part: Part, of library: String, settings: Data?, to file: URL, at date: Date) throws {
        let path = file.path
        try? FileManager.default.removeItem(at: file)
        if part.hasLibrary { try LibraryStore(path: library).db.run("VACUUM INTO ?", [.text(path)]) }
        let store = try LibraryStore(path: path), db = store.db
        try db.transaction {
            for table in leftOut { try db.run("DELETE FROM \(table)") }
            try db.run("DELETE FROM playlists WHERE is_gone <> 0")
            if part == .likes {
                for sql in ["DELETE FROM playlists WHERE kind <> 'liked'", "DELETE FROM mixes", "DELETE FROM plays", "DELETE FROM left_out", "DELETE FROM blocked",
                            """
                            DELETE FROM songs WHERE liked_at IS NULL AND id NOT IN (SELECT song_id FROM playlist_songs) AND (track_id IS NULL OR track_id NOT IN (SELECT id FROM tracks WHERE liked_at IS NOT NULL))
                            """,
                            "DELETE FROM tracks WHERE liked_at IS NULL AND id NOT IN (SELECT track_id FROM songs WHERE track_id IS NOT NULL)"] { try db.run(sql) }
            }
            // Links to take down are this phone's to do. Those of what is left out just now aren't even that: they stay up.
            try db.run("DELETE FROM unshares")
            try db.run("CREATE TABLE backup (key TEXT PRIMARY KEY, value TEXT NOT NULL) WITHOUT ROWID")
            var about = ["part": part.rawValue, "madeAt": String(date.timeIntervalSince1970)]
            if part.hasSettings { about["settings"] = settings.map { String(decoding: $0, as: UTF8.self) } }
            for (key, value) in about { try db.run("INSERT INTO backup (key, value) VALUES (?, ?)", [.text(key), .text(value)]) }
        }
        // What was deleted is gone from the file, and it stands alone: one file, nothing beside it.
        try db.run("VACUUM")
        try db.run("PRAGMA journal_mode = DELETE")
    }

    // MARK: Reading one

    /// One that was opened. What is read is a copy: the file itself is never changed. Used by one task at a time.
    public final class Opened: @unchecked Sendable {
        public let about: About
        /// The settings in it.
        public let settings: Data?
        let store: LibraryStore
        private let copy: URL

        /// [folder] is for the copy.
        public init(_ file: URL, in folder: URL) throws {
            let copy = folder.appendingPathComponent("backup-\(UUID().uuidString).db")
            var isOpen = false
            defer { if !isOpen { Self.forget(copy) } }
            guard let head = try? FileHandle(forReadingFrom: file).read(upToCount: 16), head == Data("SQLite format 3\0".utf8) else { throw Trouble.isNone }
            try FileManager.default.copyItem(at: file, to: copy)
            // Looked at before anything in it is changed.
            do {
                let db = try Database(path: copy.path)
                try db.run("PRAGMA trusted_schema = OFF")
                guard try db.query("PRAGMA quick_check", [], { $0.text(0) }) == ["ok"] else { throw Trouble.isBroken }
                guard try !db.query("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'backup'", [], { $0.int(0) }).isEmpty else { throw Trouble.isNone }
                guard Int(try db.query("PRAGMA user_version") { $0.int(0) }.first ?? 0) <= LibraryStore.schema.count else { throw Trouble.isNewer }
            } catch let trouble as Trouble { throw trouble } catch { throw Trouble.isBroken }
            do {
                let store = try LibraryStore(path: copy.path)
                self.store = store
                let said = Dictionary(try store.db.query("SELECT key, value FROM backup") { ($0.text(0) ?? "", $0.text(1) ?? "") }, uniquingKeysWith: { a, _ in a })
                func count(_ sql: String) throws -> Int { Int(try store.db.query("SELECT COUNT(*) FROM \(sql)") { $0.int(0) }.first ?? 0) }
                guard let part = said["part"].flatMap(Part.init) else { throw Trouble.isBroken }
                about = About(part: part, madeAt: Date(timeIntervalSince1970: said["madeAt"].flatMap(Double.init) ?? 0),
                              songs: try count("tracks") + count("songs WHERE track_id IS NULL AND (liked_at IS NOT NULL OR id IN (SELECT song_id FROM playlist_songs))"),
                              playlists: try count("playlists WHERE service <> '\(LibraryStore.pickedService)' AND (synced_at IS NOT NULL OR is_on)"))
                settings = said["settings"].map { Data($0.utf8) }
            } catch { throw Trouble.isBroken }
            self.copy = copy
            isOpen = true
        }

        deinit { Self.forget(copy) }
        private static func forget(_ copy: URL) { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: copy.path + end) } }

        /// Brings its library into the one at [library], all of it or nothing.
        public func bring(into library: String, replacing: Bool) throws -> Brought { try LibraryStore(path: library).bring(from: store, replacing: replacing) }
    }
}

extension LibraryStore {
    /// A song in the backup: a service's, or a file's.
    private struct Theirs {
        var liked: Double?, plays: Int64
        /// Where it is in this library: a `Track` id, or below zero a song's.
        var here: Int64
    }

    /// Adds what [other] has and this library lacks. Nothing here is taken away, but when [replacing] everything goes first except the audio files that are on this phone.
    /// Adding the same backup twice does nothing the second time.
    func bring(from other: LibraryStore, replacing: Bool) throws -> Backup.Brought {
        let tracks = try other.everyTrack()
        struct Row { let id: Int64, service, ref: String, track: Int64?, liked, downloaded: Double?, plays: Int64, isOff: Bool, isPicked: Bool }
        let rows = try other.db.query("""
            SELECT s.id, s.service, s.ref, s.track_id, s.liked_at, s.downloaded_at, s.play_count, EXISTS (SELECT 1 FROM left_out o WHERE o.song_id = s.id AND o.detail IS NULL),
                EXISTS (SELECT 1 FROM playlist_songs l WHERE l.song_id = s.id) FROM songs s ORDER BY s.id
            """) { r in Row(id: r.int(0), service: r.text(1) ?? "", ref: r.text(2) ?? "", track: r.real(3).map { Int64($0) }, liked: r.real(4), downloaded: r.real(5), plays: r.int(6), isOff: r.int(7) == 1, isPicked: r.int(8) == 1) }
        var remote = Dictionary(uniqueKeysWithValues: try other.db.query("SELECT id, service, ref, title, artists, album, art_url, duration_ms, explicit, added_at, track_id FROM songs") { r in
            let song = Self.syncedSong(r)
            return (song.id, song.song)
        })
        var brought = Backup.Brought()
        try db.transaction {
            if replacing {
                // Their links stay up: the backup may well have the same ones.
                try db.run("UPDATE shared_mixes SET is_mine = 0")
                for table in ["playlists", "mixes", "plays", "skips", "left_out", "lost", "half_read", "undo_point", "undo_playlists", "undo_songs", "undo_read", "loves", "service_likes", "songs", "blocked", "song_edits"] { try db.run("DELETE FROM \(table)") }
                try db.run("UPDATE tracks SET liked_at = NULL, play_count = 0")
            }

            // MARK: Files that are here, by their name or their words
            let mine = try everyTrack(), files = Dictionary(mine.map { ($0.fileName, $0) }, uniquingKeysWith: { a, _ in a }), known = SongsHere(mine)
            let streams = try streams().map(\.came), streaming = SongsHere(streams)
            var file: [Int64: Int64] = [:]
            for t in tracks {
                file[t.id] = files[t.fileName]?.id ?? known.find(RemoteTrack(id: "", title: t.title, artists: [t.artist], album: t.album, durationMs: t.durationMs))
            }

            // MARK: Blocked songs. What is blocked here stays out, and what was blocked there is here too unless this library has it
            let blocks = try blocks(), theirs = try other.blocked()
            let held = replacing || theirs.isEmpty ? [] : Set((mine + streams).map { SongWords.key($0.artist, $0.title) })
            for song in theirs where !held.contains(song.id) {
                try db.run("INSERT OR IGNORE INTO blocked (key, title, artist, at) VALUES (?, ?, ?, ?)", [.text(song.id), .text(song.title), .text(song.artist), .real(song.at.timeIntervalSince1970)])
            }

            // MARK: Songs
            let byID = Dictionary(tracks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var songs: [Int64: Theirs] = [:], theirFiles: [Int64: Theirs] = [:], new = Set<Int64>()
            for row in rows where row.service != Self.fileService || row.track == nil {
                let track = row.track.flatMap { byID[$0] }
                guard track != nil || row.isPicked || row.liked != nil || row.plays > 0, let song = remote[row.id], !blocks.has(song) else { continue }
                let before = try db.query("SELECT id, track_id FROM songs WHERE service = ? AND ref = ?", [.text(row.service), .text(row.ref)]) { ($0.int(0), $0.real(1).map { Int64($0) }) }.first
                let id = try before?.0 ?? self.file(song, of: row.service)
                var here = before?.1
                if here == nil, let track, let found = file[track.id] {
                    try link(id, to: found)
                    // The very file that was downloaded for it: it can be again, so the iPhone's own backup leaves it out.
                    if let at = row.downloaded, files[track.fileName] != nil { try db.run("UPDATE songs SET downloaded_at = ? WHERE id = ?", [.real(at), .int(id)]) }
                    here = found
                }
                if before == nil { brought.songs += 1; new.insert(id) }
                // Downloaded there and not here: it is wanted again, as after a phone was restored, and stands where it stood among the songs added last.
                if here == nil, let track, before == nil { try db.run("INSERT OR REPLACE INTO lost (song_id, added_at, liked_at, play_count) VALUES (?, ?, NULL, 0)", [.int(id), .real(track.addedAt.timeIntervalSince1970)]) }
                songs[row.id] = Theirs(liked: track.flatMap { $0.likedAt?.timeIntervalSince1970 } ?? row.liked, plays: max(row.plays, Int64(track?.playCount ?? 0)), here: here ?? -id)
                if let track { theirFiles[track.id] = songs[row.id] }
            }
            // Files of the listener's own. One that isn't here becomes a song to stream, where a list or a heart has it.
            let used = Set(rows.filter { $0.service == Self.fileService && $0.isPicked }.compactMap(\.track))
            for t in tracks where theirFiles[t.id] == nil && !blocks.has(t.artist, t.title) {
                let words = RemoteTrack(id: "", title: t.title, artists: [t.artist], album: t.album, durationMs: t.durationMs)
                var here = file[t.id] ?? streaming.find(words)
                if here == nil {
                    brought.ownFiles += 1
                    guard used.contains(t.id) || t.isLiked else { continue }
                    var song = words
                    song.id = UUID().uuidString
                    song.addedAt = t.addedAt
                    here = -(try self.file(song, of: Self.fileService))
                    brought.songs += 1
                }
                theirFiles[t.id] = here.map { Theirs(liked: t.likedAt?.timeIntervalSince1970, plays: Int64(t.playCount), here: $0) }
            }
            for row in rows where row.service == Self.fileService && row.track != nil { songs[row.id] = row.track.flatMap { theirFiles[$0] } }
            // What the listener called them there, where nothing else is said here. A picture of their own isn't in a backup.
            for (id, edit) in try other.edits() {
                guard let here = (id > 0 ? theirFiles[id] : songs[-id])?.here, let song = id > 0 ? byID[id].map(SongEdit.init) : remote[-id].map({ SongEdit(title: $0.title, artist: $0.artists.joined(separator: ", "), album: $0.album) }),
                      song.title != edit.title || song.artist != edit.artist || song.album != edit.album else { continue }
                try db.run("INSERT OR IGNORE INTO song_edits (song, title, artist, album) VALUES (?, ?, ?, ?)", [.int(here), .text(edit.title), .text(edit.artist), .text(edit.album)])
            }
            remote = [:]
            for row in rows where row.isOff { if let here = songs[row.id]?.here, here < 0, new.contains(-here) { try leaveOut(-here, because: nil, at: Date()) } }

            // MARK: Playlists
            let links = Dictionary(try other.shares().map { ($0.what, $0) }, uniquingKeysWith: { a, _ in a })
            for (id, service, ref, isOn) in try other.db.query("SELECT id, service, ref, is_on FROM playlists WHERE is_gone = 0 ORDER BY id", [], { ($0.int(0), $0.text(1) ?? "", $0.text(2) ?? "", $0.int(3) == 1) }) {
                let before = try db.query("SELECT id FROM playlists WHERE service = ? AND ref = ?", [.text(service), .text(ref)]) { $0.int(0) }.first
                // A service's own list is as the service has it: the next sync says.
                if before != nil, service != Playlist.ownService, service != Self.pickedService { continue }
                let list: Int64
                if let before { list = before } else {
                    let row = try other.db.query("SELECT name, kind, art_url, listed_count, added_at, synced_at, stacks, is_pinned, home_at, is_off_home FROM playlists WHERE id = ?", [.int(id)]) { r -> [Database.Value] in
                        [.text(r.text(0) ?? ""), .text(r.text(1) ?? ""), r.text(2).map { .text($0) } ?? .null, .int(r.int(3)), .real(r.real(4) ?? 0), r.real(5).map { .real($0) } ?? .null, .int(r.int(6)),
                         .int(r.int(7)), r.real(8).map { .real($0) } ?? .null, .int(r.int(9))]
                    }[0]
                    try db.run("""
                        INSERT INTO playlists (name, kind, art_url, listed_count, added_at, synced_at, stacks, is_pinned, home_at, is_off_home, service, ref, is_on)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                               row + [.text(service), .text(ref), .int(isOn ? 1 : 0)])
                    list = db.lastInsertedID
                    if service != Self.pickedService { brought.playlists += 1 }
                }
                if let link = links[.playlist(id)] { try bring(link, to: .playlist(list)) }
                for copy in try other.copies(of: .playlist(id)) { try keep(copy: copy, of: .playlist(list)) }
                var there = Set(try db.query("SELECT COALESCE(s.track_id, -s.id) FROM playlist_songs p JOIN songs s ON s.id = p.song_id WHERE p.playlist_id = ?", [.int(list)]) { $0.int(0) })
                var place = try db.query("SELECT COALESCE(MAX(position), -1) + 1 FROM playlist_songs WHERE playlist_id = ?", [.int(list)]) { $0.int(0) }.first ?? 0
                // A list that is new here keeps the listener's own order beside the service's. What one has more than the list here comes after that, as it stood there.
                for (song, rank, since) in try other.db.query("SELECT l.song_id, o.rank, l.added_at FROM playlist_songs l \(Self.ranked) WHERE l.playlist_id = ? ORDER BY \(before == nil ? "l.position" : Self.inOrder)",
                                                              [.int(id)], { ($0.int(0), $0.real(1), $0.real(2)) }) {
                    guard let here = songs[song]?.here, there.insert(here).inserted, let row = try self.song(of: here) else { continue }
                    try db.run("INSERT INTO playlist_songs (playlist_id, position, song_id, added_at) VALUES (?, ?, ?, ?)", [.int(list), .int(place), .int(row), since.map { .real($0) } ?? .null])
                    if before == nil, let rank { try db.run("INSERT OR IGNORE INTO playlist_order (playlist_id, song_id, rank) VALUES (?, ?, ?)", [.int(list), .int(row), .int(Int64(rank))]) }
                    place += 1
                }
            }
            // Downloaded there, and in no list that is kept on the phone: wanted by itself.
            for row in rows where row.track != nil && !row.isOff {
                guard let here = songs[row.id]?.here, here < 0, new.contains(-here), row.service != Self.fileService else { continue }
                let isKept = try !db.query("SELECT 1 FROM playlist_songs l JOIN playlists p ON p.id = l.playlist_id WHERE l.song_id = ? AND p.is_on = 1", [.int(-here)]) { $0.int(0) }.isEmpty
                if !isKept { try want([-here], at: Date()) }
            }

            // MARK: Plays. None of them is sent to Last.fm or ListenBrainz again
            var heard = Set(try db.query("SELECT started_at, title FROM plays") { "\($0.real(0) ?? 0)|\($0.text(1) ?? "")" }), added: [Int64: Int64] = [:]
            let columns = "title, artist, album, duration_ms, started_at, local_day, local_minute, heard_ms, from_kind, from_id, from_name, from_artist"
            let plays = try other.db.query("SELECT track_id, song_id, \(columns) FROM plays ORDER BY id") { r -> (Int64?, Int64?, String, [Database.Value]) in
                func text(_ i: Int32) -> Database.Value { r.text(i).map { .text($0) } ?? .null }
                return (r.real(0).map { Int64($0) }, r.real(1).map { Int64($0) }, "\(r.real(6) ?? 0)|\(r.text(2) ?? "")",
                        [text(2), text(3), text(4), .int(r.int(5)), .real(r.real(6) ?? 0), .int(r.int(7)), .int(r.int(8)), r.real(9).map { .int(Int64($0)) } ?? .null, text(10), text(11), text(12), text(13)])
            }
            for (track, song, key, values) in plays where heard.insert(key).inserted {
                let here = song.flatMap { songs[$0]?.here } ?? track.flatMap { theirFiles[$0]?.here }
                let row = try here.flatMap { $0 < 0 ? -$0 : try db.query("SELECT id FROM songs WHERE track_id = ? ORDER BY id LIMIT 1", [.int($0)]) { $0.int(0) }.first }
                try db.run("INSERT INTO plays (\(columns), track_id, song_id, to_lastfm, to_listenbrainz) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 1)",
                           values + [here.flatMap { $0 > 0 ? .int($0) : nil } ?? .null, row.map { .int($0) } ?? .null])
                if let here { added[here, default: 0] += 1 }
                brought.plays += 1
            }

            // MARK: Hearts, and how often each was played
            for song in Dictionary((Array(songs.values) + theirFiles.values).map { ($0.here, $0) }, uniquingKeysWith: { a, b in Theirs(liked: a.liked ?? b.liked, plays: max(a.plays, b.plays), here: a.here) }).values {
                let (table, id) = song.here > 0 ? ("tracks", song.here) : ("songs", -song.here)
                guard let (liked, count) = try db.query("SELECT liked_at, play_count FROM \(table) WHERE id = ?", [.int(id)], { ($0.real(0), $0.int(1)) }).first else { continue }
                if liked == nil, let theirs = song.liked { brought.likes += 1; try db.run("UPDATE \(table) SET liked_at = ? WHERE id = ?", [.real(theirs), .int(id)]) }
                let now = max(count + (added[song.here] ?? 0), song.plays)
                if now != count { try db.run("UPDATE \(table) SET play_count = ? WHERE id = ?", [.int(now), .int(id)]) }
            }

            // MARK: Mixes, by what they were asked to be. Their songs are picked anew
            let here = try mixes()
            var forms = Set(here.filter { !$0.isDaily }.map(\.form))
            for mix in try other.mixes() where mix.isDaily ? !here.contains(where: \.isDaily) : forms.insert(mix.form).inserted {
                let id = try addMix(mix.form, isDaily: mix.isDaily, at: Date())
                if let link = links[.mix(mix.id)] { try bring(link, to: .mix(id)) }
                for copy in try other.copies(of: .mix(mix.id)) { try keep(copy: copy, of: .mix(id)) }
                if mix.isHidden { try db.run("UPDATE mixes SET is_hidden = 1 WHERE id = ?", [.int(id)]) }
                if !mix.isDaily { brought.mixes += 1 }
            }
            // Whatever a sync would undo was another library's.
            try forgetUndo()
        }
        return brought
    }
}
