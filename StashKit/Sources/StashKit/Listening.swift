import Foundation

/// How long a song has been playing, and whether that makes it a play: Android's ListeningRecorder. Only time in which it sounded counts:
/// not a pause, not a wait for the network, and jumping ahead adds nothing.
public struct Listen: Equatable, Sendable {
    /// When a song counts as played: half of it, but no less than 30 seconds and no more than 4 minutes, as on Last.fm.
    public struct Rule: Equatable, Sendable {
        public var least, most: Double
        public init(least: Double = 30, most: Double = 240) { self.least = least; self.most = most }

        func needed(for seconds: Double) -> Double { seconds <= 0 ? least : min(max(seconds / 2, least), most) }
    }

    public let track: Track
    /// What it was played from when it began: the queue may be another one by the time it counts.
    public let from: PlayedFrom
    public let startedAt: Date
    /// How long the song is, in seconds, as the player has it.
    public let length: Double
    /// Seconds in which it sounded.
    public private(set) var heard = 0.0
    public private(set) var isPlay = false
    private let needed: Double

    public init(_ track: Track, length: Double, at date: Date, rule: Rule = Rule(), from: PlayedFrom = .alone) {
        self.track = track; self.length = length; startedAt = date; needed = rule.needed(for: length); self.from = from
    }

    /// It sounded for [seconds] more. True the one time that makes it a play.
    public mutating func sounded(_ seconds: Double) -> Bool {
        heard += max(0, seconds)
        guard !isPlay, heard >= needed else { return false }
        isPlay = true
        return true
    }

    /// Whether leaving the song at [position] is a skip: not one that has counted, nor one that was as good as over.
    public func isSkip(at position: Double) -> Bool { !isPlay && !(length > 0 && position >= length - 15) }
}

/// A song that was played, and when.
public struct Play: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let title, artist, album: String
    public let durationMs: Int
    public let startedAt: Date
    /// How long it sounded; nil when Stash was ended before it could say.
    public let heardMs: Int?
    /// Its song in the library as it is now: a `Track`'s id, below zero for one that streams. Nil once the song is gone.
    public let track: Int64?
    /// The day and the minute of that day on the listener's own clock then.
    public var day: Day = 0, minute = 0
    public var from = PlayedFrom.alone
}

/// Every play with its date, from here on. It keeps the song's own words, so it outlives the song's file.
extension LibraryStore {
    static let playsSchema = [
        """
        CREATE TABLE plays (
            id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL, artist TEXT NOT NULL, album TEXT NOT NULL, duration_ms INTEGER NOT NULL,
            track_id INTEGER REFERENCES tracks(id) ON DELETE SET NULL, song_id INTEGER REFERENCES songs(id) ON DELETE SET NULL,
            started_at REAL NOT NULL, local_day INTEGER NOT NULL, local_minute INTEGER NOT NULL, heard_ms INTEGER, to_lastfm INTEGER NOT NULL DEFAULT 0)
        """,
        "CREATE INDEX plays_by_time ON plays (started_at)",
        "CREATE INDEX plays_by_track ON plays (track_id)",
        "CREATE INDEX plays_by_song ON plays (song_id)",
        """
        CREATE TABLE skips (
            id INTEGER PRIMARY KEY AUTOINCREMENT, track_id INTEGER REFERENCES tracks(id) ON DELETE CASCADE, song_id INTEGER REFERENCES songs(id) ON DELETE CASCADE,
            at REAL NOT NULL, position_ms INTEGER NOT NULL)
        """,
        "CREATE INDEX skips_by_track ON skips (track_id)",
        "CREATE INDEX skips_by_song ON skips (song_id)",
    ]

    /// Which song a play is of: its file here, and the service's song it is. A file that was downloaded is both.
    private func places(of track: Track) throws -> [Database.Value] {
        if let song = track.stream?.id { return [.null, .int(song)] }
        let song = try db.query("SELECT id FROM songs WHERE track_id = ? ORDER BY id LIMIT 1", [.int(track.id)]) { $0.int(0) }.first
        return [.int(track.id), song.map { .int($0) } ?? .null]
    }

    /// [listen] counts: it is kept with its date, and the song's plays go up. The day and the minute are those of the listener's own clock then.
    public func add(_ listen: Listen, in zone: TimeZone = .current) throws -> Int64 {
        try db.transaction {
            let t = listen.track, at = listen.startedAt.timeIntervalSince1970, local = at + Double(zone.secondsFromGMT(for: listen.startedAt))
            let day = (local / 86_400).rounded(.down), places = try places(of: t), from = listen.from.kind == .post ? .alone : listen.from
            try db.run("INSERT INTO plays (title, artist, album, duration_ms, track_id, song_id, started_at, local_day, local_minute, heard_ms, from_kind, from_id, from_name, from_artist) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                       [.text(t.title), .text(t.artist), .text(t.album), .int(Int64(listen.length > 0 ? Int(listen.length * 1000) : t.durationMs))] + places
                           + [.real(at), .int(Int64(day)), .int(Int64((local - day * 86_400) / 60)), .int(Int64(listen.heard * 1000))]
                           + [from.kind.rawValue, from.id, from.name, from.artist].map { $0.map { .text($0) } ?? .null })
            let play = db.lastInsertedID
            if let song = t.stream?.id { try countPlay(song: song) } else { try countPlay(t.id) }
            return play
        }
    }

    /// How long a play lasted in the end.
    public func setHeard(_ seconds: Double, of play: Int64) throws { try db.run("UPDATE plays SET heard_ms = ? WHERE id = ?", [.int(Int64(seconds * 1000)), .int(play)]) }

    /// The listener moved on from a song before it counted.
    public func addSkip(of track: Track, at position: Double, on date: Date) throws {
        try db.run("INSERT INTO skips (track_id, song_id, at, position_ms) VALUES (?, ?, ?, ?)",
                   try places(of: track) + [.real(date.timeIntervalSince1970), .int(Int64(max(0, position) * 1000))])
    }

    static let playColumns = "p.id, p.title, p.artist, p.album, p.duration_ms, p.started_at, p.heard_ms, COALESCE(s.track_id, p.track_id, -p.song_id), p.local_day, p.local_minute, p.from_kind, p.from_id, p.from_name, p.from_artist"
    static func play(_ r: Database.Row) -> Play {
        Play(id: r.int(0), title: r.text(1) ?? "", artist: r.text(2) ?? "", album: r.text(3) ?? "", durationMs: Int(r.int(4)), startedAt: Date(timeIntervalSince1970: r.real(5) ?? 0),
             heardMs: r.real(6).map { Int($0) }, track: r.real(7).map { Int64($0) }, day: Int(r.int(8)), minute: Int(r.int(9)),
             from: PlayedFrom(r.text(10).flatMap(PlayedFrom.Kind.init) ?? .alone, id: r.text(11), name: r.text(12), artist: r.text(13)))
    }

    /// The plays since [date], the latest first.
    public func plays(since date: Date = .distantPast, limit: Int = .max) throws -> [Play] {
        try db.query("SELECT \(Self.playColumns) FROM plays p LEFT JOIN songs s ON s.id = p.song_id WHERE p.started_at >= ? ORDER BY p.started_at DESC, p.id DESC LIMIT ?",
                     [.real(date.timeIntervalSince1970), .int(Int64(limit))]) { Self.play($0) }
    }
}
