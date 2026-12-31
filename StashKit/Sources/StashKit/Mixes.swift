import Foundation

/// A mix Stash makes on this phone: Daily Discover, or one the listener put together.
public struct Mix: Identifiable, Hashable, Sendable {
    public let id: Int64
    public let isDaily: Bool
    public let form: MixForm
    /// `Track` ids, below zero for songs that stream.
    public let songs: [Int64]
    /// When it was last made to the end; nil while that hasn't happened yet.
    public let refreshedAt: Date?
    /// Taken off Home. The Library still lists it.
    public let isHidden: Bool

    public var name: String { isDaily ? "Daily Discover" : form.shownName }
    public enum State: Sendable { case building, ready, empty }
    /// Empty: everything was looked for, and nothing fits.
    public var state: State { !songs.isEmpty ? .ready : refreshedAt == nil ? .building : .empty }
}

/// A song the listener has, as the mixes read it.
struct Owned: Sendable {
    let id: Int64
    let artist: String
    let key: String
}

/// The mixes, what they hold, and the new songs found for them. A new song is filed among the services' songs under a service of its own: it has no
/// id on one, and is looked up by its words when it plays.
extension LibraryStore {
    static let found = "lastfm"

    static let mixesSchema = [
        "CREATE TABLE mixes (id INTEGER PRIMARY KEY AUTOINCREMENT, is_daily INTEGER NOT NULL, form TEXT NOT NULL, made_at REAL NOT NULL, refreshed_at REAL, is_hidden INTEGER NOT NULL DEFAULT 0)",
        """
        CREATE TABLE mix_songs (
            mix_id INTEGER NOT NULL REFERENCES mixes(id) ON DELETE CASCADE, position INTEGER NOT NULL, track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE,
            song_id INTEGER REFERENCES songs(id) ON DELETE CASCADE, PRIMARY KEY (mix_id, position)) WITHOUT ROWID
        """,
        // Songs found for a mix. One without a [song_id] waits for its day: a mix takes in so many a day, so that there is something new tomorrow.
        """
        CREATE TABLE finds (
            id INTEGER PRIMARY KEY AUTOINCREMENT, mix_id INTEGER NOT NULL REFERENCES mixes(id) ON DELETE CASCADE, words TEXT NOT NULL, artist TEXT NOT NULL, title TEXT NOT NULL,
            found_at REAL NOT NULL, song_id INTEGER REFERENCES songs(id) ON DELETE CASCADE, taken_at REAL)
        """,
        "CREATE INDEX finds_by_mix ON finds (mix_id, taken_at)",
        "CREATE INDEX finds_by_song ON finds (song_id)",
        // What Last.fm's listeners call a song, by its words. An empty tag: it was asked, and has none.
        "CREATE TABLE song_tags (words TEXT NOT NULL, tag TEXT NOT NULL, weight REAL NOT NULL, is_artists INTEGER NOT NULL, PRIMARY KEY (words, tag, is_artists)) WITHOUT ROWID",
        // Whether a cover and a length were looked for.
        "ALTER TABLE songs ADD COLUMN looked_up_at REAL",
    ]

    // MARK: The mixes

    func mixes() throws -> [Mix] {
        var songs: [Int64: [Int64]] = [:]
        for (mix, song) in try db.query("SELECT m.mix_id, COALESCE(m.track_id, s.track_id, -m.song_id) FROM mix_songs m LEFT JOIN songs s ON s.id = m.song_id ORDER BY m.mix_id, m.position",
                                        [], { ($0.int(0), $0.int(1)) }) { songs[mix, default: []].append(song) }
        return try db.query("SELECT id, is_daily, form, refreshed_at, is_hidden FROM mixes ORDER BY is_daily DESC, id") { r in
            Mix(id: r.int(0), isDaily: r.int(1) == 1, form: r.text(2).flatMap { try? JSONDecoder().decode(MixForm.self, from: Data($0.utf8)) } ?? MixForm(),
                songs: (songs[r.int(0)] ?? []).unique { $0 }, refreshedAt: r.real(3).map(Date.init(timeIntervalSince1970:)), isHidden: r.int(4) == 1)
        }
    }

    func addMix(_ form: MixForm, isDaily: Bool = false, at date: Date) throws -> Int64 {
        try db.run("INSERT INTO mixes (is_daily, form, made_at) VALUES (?, ?, ?)", [.int(isDaily ? 1 : 0), .text(try Self.written(form)), .real(date.timeIntervalSince1970)])
        return db.lastInsertedID
    }

    /// Other picks make it another mix: what was found for the ones before isn't what it asks for any more.
    func changeMix(_ mix: Int64, to form: MixForm) throws {
        try db.transaction {
            let before = try mixes().first { $0.id == mix }?.form
            try db.run("UPDATE mixes SET form = ? WHERE id = ?", [.text(try Self.written(form)), .int(mix)])
            guard let before, before.key != form.key else { return }
            try db.run("DELETE FROM finds WHERE mix_id = ?", [.int(mix)])
            try db.run("DELETE FROM mix_songs WHERE mix_id = ?", [.int(mix)])
            try db.run("UPDATE mixes SET refreshed_at = NULL WHERE id = ?", [.int(mix)])
        }
    }
    private static func written(_ form: MixForm) throws -> String { String(decoding: try JSONEncoder().encode(form), as: UTF8.self) }

    func setHidden(_ mix: Int64, _ isHidden: Bool) throws { try db.run("UPDATE mixes SET is_hidden = ? WHERE id = ?", [.int(isHidden ? 1 : 0), .int(mix)]) }

    /// Its new songs go too, unless the listener has made something of them or another mix has them.
    func deleteMix(_ mix: Int64) throws {
        try db.transaction {
            try db.run("DELETE FROM mixes WHERE id = ?", [.int(mix)])
            try dropLooseFinds()
        }
    }

    func setRefreshed(_ mix: Int64, at date: Date) throws { try db.run("UPDATE mixes SET refreshed_at = ? WHERE id = ?", [.real(date.timeIntervalSince1970), .int(mix)]) }

    /// Makes [mix] these songs, in this order. False when it had them already.
    @discardableResult
    func fill(mix: Int64, with songs: [Int64]) throws -> Bool {
        try db.transaction {
            let before = try db.query("SELECT COALESCE(track_id, -song_id) FROM mix_songs WHERE mix_id = ? ORDER BY position", [.int(mix)]) { $0.int(0) }
            if before == songs { return false }
            try db.run("DELETE FROM mix_songs WHERE mix_id = ?", [.int(mix)])
            for (n, id) in songs.enumerated() {
                try db.run("INSERT INTO mix_songs (mix_id, position, track_id, song_id) VALUES (?, ?, ?, ?)", [.int(mix), .int(Int64(n)), id > 0 ? .int(id) : .null, id < 0 ? .int(-id) : .null])
            }
            return true
        }
    }

    // MARK: New songs

    struct Find { let artist, title: String }

    /// Files what was found for a mix, best first, and takes in as many as a day may bring. Returns how many that was. A song that was found for it in the last month isn't
    /// found again, and one that waited longer than that is let go.
    func add(_ finds: [Find], to mix: Int64, aDay: Int, at date: Date) throws -> Int {
        try db.transaction {
            let now = date.timeIntervalSince1970, month = now - 30 * 86_400
            try db.run("DELETE FROM finds WHERE song_id IS NULL AND found_at < ?", [.real(month)])
            var known = Set(try db.query("SELECT words FROM finds WHERE mix_id = ? AND found_at >= ?", [.int(mix), .real(month)]) { $0.text(0) ?? "" })
            let blocks = try blocks()
            for f in finds where !blocks.has(f.artist, f.title) {
                let words = SongWords.key(f.artist, f.title)
                guard !SongWords.isBlank(words), known.insert(words).inserted else { continue }
                try db.run("INSERT INTO finds (mix_id, words, artist, title, found_at) VALUES (?, ?, ?, ?, ?)", [.int(mix), .text(words), .text(f.artist), .text(f.title), .real(now)])
            }
            let had = Int(try db.query("SELECT COUNT(*) FROM finds WHERE mix_id = ? AND taken_at >= ?", [.int(mix), .real(now - 86_400)]) { $0.int(0) }.first ?? 0)
            guard had < aDay else { return 0 }
            let waiting = try db.query("SELECT id, words, artist, title FROM finds WHERE mix_id = ? AND song_id IS NULL ORDER BY found_at DESC, id LIMIT ?", [.int(mix), .int(Int64(aDay - had))]) {
                (id: $0.int(0), words: $0.text(1) ?? "", artist: $0.text(2) ?? "", title: $0.text(3) ?? "")
            }
            if waiting.isEmpty { return 0 }
            // One a service's playlist has too is that song, with its cover.
            var listed: [String: Int64] = [:]
            for (id, artists, title) in try db.query("SELECT id, artists, title FROM songs WHERE service <> ? AND service <> 'stash'", [.text(Self.found)], { ($0.int(0), $0.text(1) ?? "", $0.text(2) ?? "") }) {
                let words = SongWords.key(artists.replacingOccurrences(of: Self.artistMark, with: ", "), title)
                if listed[words] == nil { listed[words] = id }
            }
            for f in waiting {
                let song = try listed[f.words] ?? file(RemoteTrack(id: f.words, title: f.title, artists: [f.artist], album: "", durationMs: 0), of: Self.found)
                try db.run("UPDATE finds SET song_id = ?, taken_at = ? WHERE id = ?", [.int(song), .real(now), .int(f.id)])
            }
            return waiting.count
        }
    }

    /// What was taken in for a mix, the newest first: `Track` ids.
    func finds(of mix: Int64) throws -> [Int64] {
        try db.query("SELECT COALESCE(s.track_id, -s.id) FROM finds f JOIN songs s ON s.id = f.song_id WHERE f.mix_id = ? ORDER BY f.taken_at DESC, f.id LIMIT 500", [.int(mix)]) { $0.int(0) }.unique { $0 }
    }

    /// Lets go of new songs nobody has any use for: in no mix's finds, with no file, never liked and never played.
    func dropLooseFinds() throws {
        try db.run("""
            DELETE FROM songs WHERE service = ? AND track_id IS NULL AND liked_at IS NULL AND play_count = 0
                AND NOT EXISTS (SELECT 1 FROM finds WHERE song_id = songs.id) AND NOT EXISTS (SELECT 1 FROM mix_songs WHERE song_id = songs.id)
                AND NOT EXISTS (SELECT 1 FROM playlist_songs WHERE song_id = songs.id)
            """, [.text(Self.found)])
    }

    /// The mixes' new songs without a cover or a length, that haven't been looked up in the last two weeks.
    func findsWithoutCover(at date: Date) throws -> [(id: Int64, artist: String, title: String)] {
        try db.query("""
            SELECT DISTINCT s.id, s.artists, s.title FROM mix_songs m JOIN songs s ON s.id = m.song_id
            WHERE s.service = ? AND (s.art_url IS NULL OR s.duration_ms = 0) AND (s.looked_up_at IS NULL OR s.looked_up_at < ?) ORDER BY m.mix_id, m.position
            """, [.text(Self.found), .real(date.timeIntervalSince1970 - 14 * 86_400)]) { ($0.int(0), $0.text(1) ?? "", $0.text(2) ?? "") }
    }

    /// The songs in the listener's playlists that have no cover, no more than [limit]: a followed mix says what its songs are called, not
    /// what they look like. None that was looked up in the last two weeks, and none whose file is on this phone.
    func playlistSongsWithoutCover(at date: Date, _ limit: Int = 500) throws -> [(id: Int64, artist: String, title: String)] {
        try db.query("""
            SELECT s.id, s.artists, s.title FROM playlist_songs l JOIN playlists p ON p.id = l.playlist_id JOIN songs s ON s.id = l.song_id
            WHERE p.service IN \(Self.ours) AND s.track_id IS NULL AND s.art_url IS NULL AND s.artists <> '' AND s.title <> ''
                AND (s.looked_up_at IS NULL OR s.looked_up_at < ?) GROUP BY s.id ORDER BY MIN(l.position), s.id LIMIT ?
            """, [.real(date.timeIntervalSince1970 - 14 * 86_400), .int(Int64(limit))]) {
            // Last.fm knows a song by who made it, not by everyone who is on it.
            ($0.int(0), ($0.text(1) ?? "").replacingOccurrences(of: Self.artistMark, with: ", ").firstArtist, $0.text(2) ?? "")
        }
    }

    func setAbout(_ song: Int64, art: String?, durationMs: Int?, at date: Date) throws {
        try db.run("UPDATE songs SET art_url = COALESCE(art_url, ?), duration_ms = CASE WHEN duration_ms > 0 THEN duration_ms ELSE ? END, looked_up_at = ? WHERE id = ?",
                   [art.map { .text($0) } ?? .null, .int(Int64(durationMs ?? 0)), .real(date.timeIntervalSince1970), .int(song)])
    }

    // MARK: What the listener has, and what they make of it

    /// The songs on this phone, and with [streaming] those of the services' playlists too.
    func owned(streaming: Bool) throws -> [Owned] {
        func owned(_ t: Track) -> Owned { Owned(id: t.id, artist: t.artist, key: SongWords.key(t.artist, t.title)) }
        return (try tracks() + (streaming ? try streams() : [])).map(owned)
    }

    struct Played { var plays = 0, latest = 0.0 }

    /// How often each song was played since [date], and when last, by its words.
    func played(since date: Date) throws -> [String: Played] {
        var all: [String: Played] = [:]
        for (artist, title, plays, latest) in try db.query("SELECT artist, title, COUNT(*), MAX(started_at) FROM plays WHERE started_at >= ? GROUP BY artist, title", [.real(date.timeIntervalSince1970)],
                                                           { ($0.text(0) ?? "", $0.text(1) ?? "", Int($0.int(2)), $0.real(3) ?? 0) }) {
            let key = SongWords.key(artist, title), had = all[key] ?? Played()
            all[key] = Played(plays: had.plays + plays, latest: max(had.latest, latest))
        }
        return all
    }

    /// The artists played most since [date].
    func artistsPlayed(since date: Date, _ limit: Int) throws -> [String] {
        try db.query("SELECT artist FROM plays WHERE started_at >= ? AND artist <> '' GROUP BY LOWER(artist) ORDER BY COUNT(*) DESC, MAX(started_at) DESC LIMIT ?",
                     [.real(date.timeIntervalSince1970), .int(Int64(limit))]) { $0.text(0) ?? "" }
    }

    /// How often each song was skipped since [date], by its words; with [early], only within its first half minute.
    func skipped(since date: Date, early: Bool) throws -> [String: Int] {
        var all: [String: Int] = [:]
        for (artist, title, count) in try db.query("""
            SELECT COALESCE(t.artist, s.artists), COALESCE(t.title, s.title), COUNT(*) FROM skips k LEFT JOIN tracks t ON t.id = k.track_id LEFT JOIN songs s ON s.id = k.song_id
            WHERE k.at >= ? AND (k.position_ms <= 30000 OR NOT ?) GROUP BY 1, 2
            """, [.real(date.timeIntervalSince1970), .int(early ? 1 : 0)], { ($0.text(0) ?? "", $0.text(1) ?? "", Int($0.int(2))) }) {
            all[SongWords.key(artist.replacingOccurrences(of: Self.artistMark, with: ", "), title), default: 0] += count
        }
        return all
    }

    // MARK: Tags

    struct Tags { var own: [SongTag] = [], artist: [SongTag] = [] }

    /// What the listener's songs are called, by their words.
    func tags() throws -> [String: Tags] {
        var all: [String: Tags] = [:]
        for (words, tag, weight, isArtists) in try db.query("SELECT words, tag, weight, is_artists FROM song_tags WHERE tag <> ''", [], { ($0.text(0) ?? "", $0.text(1) ?? "", $0.real(2) ?? 0, $0.int(3) == 1) }) {
            if isArtists { all[words, default: Tags()].artist.append(SongTag(tag, weight)) } else { all[words, default: Tags()].own.append(SongTag(tag, weight)) }
        }
        return all
    }

    func tagged() throws -> Set<String> { Set(try db.query("SELECT DISTINCT words FROM song_tags") { $0.text(0) ?? "" }) }

    /// Five tags say what a song is. None is kept as such, so that it isn't asked about each day.
    func setTags(_ tags: [SongTag], areArtists: Bool, of words: String) throws {
        try db.transaction {
            try db.run("DELETE FROM song_tags WHERE words = ?", [.text(words)])
            for t in tags.isEmpty ? [SongTag("", 0)] : Array(tags.prefix(5)) {
                try db.run("INSERT OR REPLACE INTO song_tags (words, tag, weight, is_artists) VALUES (?, ?, ?, ?)", [.text(words), .text(t.name), .real(t.weight), .int(areArtists ? 1 : 0)])
            }
        }
    }
}
